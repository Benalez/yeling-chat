"""FastAPI HTTP + WebSocket API exposed to the Yeling mobile app."""

from __future__ import annotations

import asyncio
import logging
import secrets
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any

from fastapi import (
    Depends,
    FastAPI,
    File,
    Header,
    HTTPException,
    Query,
    Request,
    UploadFile,
    WebSocket,
    WebSocketDisconnect,
)
from fastapi.responses import FileResponse, HTMLResponse
from pydantic import BaseModel, Field

from .config import GatewayConfig, build_pairing_payload
from .onebot_bridge import OneBotBridge
from .push_service import OfflinePushService, format_notification_body
from .storage import GatewayStorage, StoredMessage

logger = logging.getLogger("yeling_gateway.api")

MAX_UPLOAD_BYTES = 25 * 1024 * 1024
STATIC_DIR = Path(__file__).resolve().parent / "static"


class SendMessageRequest(BaseModel):
    segments: list[dict[str, Any]] = Field(default_factory=list)
    text: str | None = None
    reply_to_msg_id: int | None = None
    client_msg_id: str | None = None


class MarkReadRequest(BaseModel):
    seq_id: int = Field(..., ge=0)


class MobileConnectionManager:
    """Tracks connected mobile app WebSockets and broadcasts live frames."""

    def __init__(self) -> None:
        self._clients: set[WebSocket] = set()
        self._lock = asyncio.Lock()

    async def connect(self, ws: WebSocket) -> None:
        await ws.accept()
        async with self._lock:
            self._clients.add(ws)

    async def disconnect(self, ws: WebSocket) -> None:
        async with self._lock:
            self._clients.discard(ws)

    def active_count(self) -> int:
        return len(self._clients)

    async def broadcast(self, payload: dict[str, Any]) -> None:
        async with self._lock:
            targets = list(self._clients)
        stale: list[WebSocket] = []
        for ws in targets:
            try:
                await ws.send_json(payload)
            except Exception:  # noqa: BLE001
                stale.append(ws)
        if stale:
            async with self._lock:
                for ws in stale:
                    self._clients.discard(ws)


def _token_matches(expected: str, given: str | None) -> bool:
    if not expected or not given:
        return False
    return secrets.compare_digest(expected.encode("utf-8"), given.strip().encode("utf-8"))


def _extract_bearer(authorization: str | None) -> str | None:
    if not authorization:
        return None
    parts = authorization.strip().split(" ", 1)
    if len(parts) == 2 and parts[0].lower() == "bearer":
        return parts[1].strip()
    return None


def _build_segments_from_request(req: SendMessageRequest) -> list[dict[str, Any]]:
    segments = list(req.segments)
    if not segments and req.text is not None and req.text.strip():
        segments = [{"type": "text", "text": req.text}]
    return segments


def _looks_like_image(raw: bytes, content_type: str) -> bool:
    if content_type.strip().lower().startswith("image/"):
        return True
    return (
        raw.startswith(b"\x89PNG\r\n\x1a\n")
        or raw.startswith(b"\xff\xd8\xff")
        or raw.startswith((b"GIF87a", b"GIF89a"))
        or (raw.startswith(b"RIFF") and b"WEBP" in raw[:16])
        or raw.startswith(b"BM")
    )


def create_app(
    config: GatewayConfig,
    *,
    storage: GatewayStorage | None = None,
    bridge: OneBotBridge | None = None,
    push_service: OfflinePushService | None = None,
    tls_sha256: str = "",
    public_host: str = "",
    public_port: int = 0,
) -> FastAPI:
    """Create the FastAPI gateway application."""
    owns_storage = storage is None
    store = storage or GatewayStorage(config.gateway.data_dir)
    pusher = push_service or OfflinePushService(config.push)
    ws_manager = MobileConnectionManager()

    async def handle_bot_message(msg: StoredMessage) -> None:
        await ws_manager.broadcast({"type": "message", "data": msg.to_app_dict()})
        if ws_manager.active_count() == 0 and pusher.is_configured():
            grace = max(0.0, float(config.push.offline_grace_seconds))
            if grace > 0:
                await asyncio.sleep(grace)
            if ws_manager.active_count() == 0:
                body = format_notification_body(
                    msg.plain_text,
                    msg.segments,
                    show_preview=config.push.notify_preview,
                )
                asyncio.create_task(
                    pusher.notify(title=config.onebot.bot_nickname, body=body)
                )

    async def handle_poke(event_data: dict[str, Any]) -> None:
        await ws_manager.broadcast({"type": "poke", "data": event_data})
        if ws_manager.active_count() == 0 and pusher.is_configured():
            asyncio.create_task(
                pusher.notify(
                    title=config.onebot.bot_nickname,
                    body=f"{config.onebot.bot_nickname} 戳了戳你",
                )
            )

    async def handle_status(connected: bool) -> None:
        await ws_manager.broadcast(
            {"type": "status", "data": {"onebot_connected": connected}}
        )

    async def handle_typing(event_data: dict[str, Any]) -> None:
        await ws_manager.broadcast({"type": "typing", "data": event_data})

    ob_bridge = bridge or OneBotBridge(
        config.onebot,
        store,
        on_bot_message=handle_bot_message,
        on_poke=handle_poke,
        on_status=handle_status,
        on_typing=handle_typing,
    )

    @asynccontextmanager
    async def lifespan(_app: FastAPI):
        await ob_bridge.start()
        try:
            yield
        finally:
            await ob_bridge.stop()
            if owns_storage:
                store.close()

    app = FastAPI(title="Yeling Chat Gateway", version="0.1.0", lifespan=lifespan)
    app.state.config = config
    app.state.storage = store
    app.state.bridge = ob_bridge
    app.state.ws_manager = ws_manager
    app.state.push_service = pusher
    app.state.tls_sha256 = tls_sha256

    def require_token(
        authorization: str | None = Header(default=None),
        token: str | None = Query(default=None),
    ) -> str:
        candidate = _extract_bearer(authorization) or token
        if not _token_matches(config.auth.access_token, candidate):
            raise HTTPException(status_code=401, detail="Unauthorized")
        return candidate or ""

    def _avatar_url_for(role: str) -> str:
        stored = store.get_avatar_media(role)
        if stored is None:
            return ""
        return f"/api/v1/profile/avatar?role={role}&v={stored.media_id[:12]}"

    def _build_profile_payload() -> dict[str, Any]:
        return {
            "bot_name": config.onebot.bot_nickname,
            "bot_uin": str(config.onebot.bot_uin),
            "user_name": config.onebot.user_nickname,
            "user_uin": str(config.onebot.user_uin),
            "bot_avatar_url": _avatar_url_for("bot"),
            "user_avatar_url": _avatar_url_for("user"),
            "onebot_connected": ob_bridge.connected,
            "latest_seq_id": store.get_latest_seq_id(),
            "last_read_seq_id": store.get_read_seq_id(),
            "tls_sha256": tls_sha256,
            "push_configured": pusher.is_configured(),
        }

    @app.get("/api/v1/health")
    async def health() -> dict[str, Any]:
        return {
            "ok": True,
            "service": "yeling-gateway",
            "onebot_connected": ob_bridge.connected,
        }

    @app.get("/api/v1/profile")
    async def profile(_: str = Depends(require_token)) -> dict[str, Any]:
        return _build_profile_payload()

    @app.post("/api/v1/profile/avatar")
    async def upload_profile_avatar(
        file: UploadFile = File(...),
        role: str = Query(default="bot"),
        _: str = Depends(require_token),
    ) -> dict[str, Any]:
        clean_role = role.strip().lower()
        if clean_role not in {"bot", "user"}:
            raise HTTPException(status_code=400, detail="Unsupported avatar role")
        raw = await file.read()
        if not raw:
            raise HTTPException(status_code=400, detail="Empty upload")
        if len(raw) > MAX_UPLOAD_BYTES:
            raise HTTPException(status_code=413, detail="File exceeds 25MB limit")
        if not _looks_like_image(raw, file.content_type or ""):
            raise HTTPException(status_code=400, detail="Avatar must be an image file")
        stored = store.save_media_bytes(
            data=raw,
            kind=f"avatar_{clean_role}",
            filename=file.filename or "avatar.png",
            mime_type=file.content_type or "",
        )
        store.set_avatar_media(clean_role, stored.media_id)
        payload = _build_profile_payload()
        await ws_manager.broadcast({"type": "profile_updated", "data": payload})
        return {"ok": True, **payload}

    @app.get("/api/v1/profile/avatar")
    async def get_profile_avatar(
        role: str = Query(default="bot"),
        _: str = Depends(require_token),
    ) -> FileResponse:
        clean_role = role.strip().lower()
        stored = store.get_avatar_media(clean_role)
        if stored is None or not Path(stored.file_path).is_file():
            raise HTTPException(status_code=404, detail="Avatar not set")
        return FileResponse(
            stored.file_path,
            media_type=stored.mime_type,
            filename=stored.filename,
        )

    @app.delete("/api/v1/profile/avatar")
    async def delete_profile_avatar(
        role: str = Query(default="bot"),
        _: str = Depends(require_token),
    ) -> dict[str, Any]:
        clean_role = role.strip().lower()
        if clean_role not in {"bot", "user"}:
            raise HTTPException(status_code=400, detail="Unsupported avatar role")
        store.set_avatar_media(clean_role, "")
        payload = _build_profile_payload()
        await ws_manager.broadcast({"type": "profile_updated", "data": payload})
        return {"ok": True, **payload}

    @app.get("/api/v1/pairing")
    async def pairing_info(
        request: Request,
        _: str = Depends(require_token),
    ) -> dict[str, Any]:
        req_host = (request.url.hostname or "").strip()
        req_port = request.url.port or config.gateway.port
        resolved_host = public_host.strip() or req_host or config.gateway.host
        resolved_port = public_port or req_port
        return build_pairing_payload(
            config,
            public_host=resolved_host,
            public_port=resolved_port,
            tls_sha256=tls_sha256,
        )

    @app.get("/api/v1/messages/sync")
    async def sync_messages(
        after_seq: int = Query(default=0, ge=0),
        limit: int = Query(default=100, ge=1, le=500),
        _: str = Depends(require_token),
    ) -> dict[str, Any]:
        items = store.get_messages_after(after_seq=after_seq, limit=limit)
        latest = store.get_latest_seq_id()
        return {
            "messages": [item.to_app_dict() for item in items],
            "latest_seq_id": latest,
            "last_read_seq_id": store.get_read_seq_id(),
            "has_more": bool(items and items[-1].seq_id < latest),
        }

    @app.get("/api/v1/messages/history")
    async def history_messages(
        before_seq: int | None = Query(default=None, ge=1),
        limit: int = Query(default=50, ge=1, le=200),
        _: str = Depends(require_token),
    ) -> dict[str, Any]:
        items = store.get_messages_before(before_seq=before_seq, limit=limit)
        return {
            "messages": [item.to_app_dict() for item in items],
            "latest_seq_id": store.get_latest_seq_id(),
        }

    @app.post("/api/v1/messages/send")
    async def send_message(
        payload: SendMessageRequest,
        _: str = Depends(require_token),
    ) -> dict[str, Any]:
        segments = _build_segments_from_request(payload)
        if not segments:
            raise HTTPException(status_code=400, detail="Message segments or text required")

        stored, created = await ob_bridge.send_user_message(
            segments=segments,
            reply_to_msg_id=payload.reply_to_msg_id,
            client_msg_id=payload.client_msg_id,
        )
        if created:
            await ws_manager.broadcast(
                {"type": "message", "data": stored.to_app_dict()}
            )
        return {
            "ok": True,
            "created": created,
            "delivered_to_astrbot": ob_bridge.connected,
            "message": stored.to_app_dict(),
        }

    @app.post("/api/v1/messages/poke")
    async def send_poke(_: str = Depends(require_token)) -> dict[str, Any]:
        try:
            await ob_bridge.send_user_poke()
        except ConnectionError as exc:
            raise HTTPException(status_code=503, detail=str(exc)) from exc
        return {"ok": True}

    @app.post("/api/v1/messages/read")
    async def mark_read(
        payload: MarkReadRequest,
        _: str = Depends(require_token),
    ) -> dict[str, Any]:
        updated = store.set_read_seq_id(payload.seq_id)
        return {"ok": True, "last_read_seq_id": updated}

    @app.post("/api/v1/media/upload")
    async def upload_media(
        file: UploadFile = File(...),
        kind: str = Query(default="image"),
        _: str = Depends(require_token),
    ) -> dict[str, Any]:
        if kind not in {"image", "record", "file", "video"}:
            raise HTTPException(status_code=400, detail="Unsupported media kind")
        raw = await file.read()
        if not raw:
            raise HTTPException(status_code=400, detail="Empty upload")
        if len(raw) > MAX_UPLOAD_BYTES:
            raise HTTPException(status_code=413, detail="File exceeds 25MB limit")
        stored = store.save_media_bytes(
            data=raw,
            kind=kind,
            filename=file.filename or "",
            mime_type=file.content_type or "",
        )
        return {"ok": True, "media": stored.to_meta_dict()}

    @app.get("/api/v1/media/{media_id}")
    async def download_media(
        media_id: str,
        _: str = Depends(require_token),
    ) -> FileResponse:
        stored = store.get_media(media_id)
        if stored is None or not Path(stored.file_path).is_file():
            raise HTTPException(status_code=404, detail="Media not found")
        return FileResponse(
            stored.file_path,
            media_type=stored.mime_type,
            filename=stored.filename,
        )

    @app.post("/api/v1/push/test")
    async def test_push(_: str = Depends(require_token)) -> dict[str, Any]:
        if not pusher.is_configured():
            return {"ok": False, "detail": "No Bark or ntfy destination configured"}
        res = await pusher.notify(
            title=config.onebot.bot_nickname,
            body="测试通知：夜绫后台锁屏提醒已就绪",
        )
        return {"ok": True, "results": res}

    @app.websocket("/ws")
    async def mobile_ws(websocket: WebSocket) -> None:
        header_token = _extract_bearer(websocket.headers.get("authorization"))
        query_token = websocket.query_params.get("token")
        if not _token_matches(config.auth.access_token, header_token or query_token):
            await websocket.close(code=4001, reason="Unauthorized")
            return

        await ws_manager.connect(websocket)
        try:
            await websocket.send_json(
                {
                    "type": "hello",
                    "data": _build_profile_payload(),
                }
            )
            while True:
                raw = await websocket.receive_json()
                if not isinstance(raw, dict):
                    continue
                msg_type = str(raw.get("type", "")).lower()
                if msg_type == "ping":
                    await websocket.send_json(
                        {"type": "pong", "ts": raw.get("ts")}
                    )
                elif msg_type == "ack_read":
                    seq = int(raw.get("seq_id") or 0)
                    store.set_read_seq_id(seq)
                elif msg_type == "poke":
                    if ob_bridge.connected:
                        await ob_bridge.send_user_poke()
                elif msg_type == "send_message":
                    req = SendMessageRequest(
                        segments=raw.get("segments") or [],
                        text=raw.get("text"),
                        reply_to_msg_id=raw.get("reply_to_msg_id"),
                        client_msg_id=raw.get("client_msg_id"),
                    )
                    segments = _build_segments_from_request(req)
                    if not segments:
                        continue
                    stored, created = await ob_bridge.send_user_message(
                        segments=segments,
                        reply_to_msg_id=req.reply_to_msg_id,
                        client_msg_id=req.client_msg_id,
                    )
                    await websocket.send_json(
                        {
                            "type": "ack",
                            "data": {
                                "client_msg_id": req.client_msg_id,
                                "seq_id": stored.seq_id,
                                "onebot_msg_id": stored.onebot_msg_id,
                                "created": created,
                                "delivered_to_astrbot": ob_bridge.connected,
                            },
                        }
                    )
                    if created:
                        await ws_manager.broadcast(
                            {"type": "message", "data": stored.to_app_dict()}
                        )
        except WebSocketDisconnect:
            pass
        finally:
            await ws_manager.disconnect(websocket)

    @app.get("/debug", response_class=HTMLResponse)
    async def debug_console() -> HTMLResponse:
        html_file = STATIC_DIR / "debug.html"
        if not html_file.is_file():
            raise HTTPException(status_code=404, detail="Debug UI missing")
        return HTMLResponse(html_file.read_text(encoding="utf-8"))

    return app
