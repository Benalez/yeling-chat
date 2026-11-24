"""OneBot v11 Reverse WebSocket bridge connecting to AstrBot's aiocqhttp adapter."""

from __future__ import annotations

import asyncio
import base64
import binascii
import json
import logging
import mimetypes
import re
import time
from collections.abc import Awaitable, Callable
from pathlib import Path
from typing import Any
from urllib.parse import unquote, urlparse

import httpx
import websockets

from .config import OneBotConfig
from .storage import GatewayStorage, StoredMessage

logger = logging.getLogger("yeling_gateway.onebot")

OnBotMessageCallback = Callable[[StoredMessage], Awaitable[None]]
OnPokeCallback = Callable[[dict[str, Any]], Awaitable[None]]
OnStatusCallback = Callable[[bool], Awaitable[None]]
OnTypingCallback = Callable[[dict[str, Any]], Awaitable[None]]

FACE_NAME_FALLBACK = {
    "14": "微笑",
    "1": "撇嘴",
    "2": "色",
    "4": "得意",
    "5": "流泪",
    "6": "害羞",
    "9": "大哭",
    "12": "调皮",
    "13": "呲牙",
    "15": "难过",
    "18": "抓狂",
    "20": "偷笑",
    "21": "可爱",
    "26": "惊恐",
    "27": "流汗",
    "31": "骂",
    "32": "疑问",
    "39": "再见",
    "63": "玫瑰",
    "66": "爱心",
    "76": "赞",
    "99": "鼓掌",
    "179": "doge",
    "285": "摸鱼",
    "319": "比心",
    "106": "委屈",
    "107": "快哭了",
    "109": "亲亲",
    "111": "可怜",
    "178": "斜眼笑",
    "277": "汪汪",
    "324": "吃瓜",
}

_GENERIC_STICKER_STEM_RE = re.compile(
    r"^(?:img|dsc|pxl|screenshot|image_picker|scaled|mmexport|wx_camera|qq图片|wechatimg|file|photo|image|sticker|media|tmp|temp|cache)[_\-\s0-9]*$",
    re.IGNORECASE,
)


def extract_meaningful_sticker_name(seg: dict[str, Any]) -> str:
    """Return a clean human-readable sticker name if present, ignoring random/camera filenames."""
    raw_summary = str(seg.get("summary") or "").strip().strip("[]")
    candidates = [
        str(seg.get("sticker_name") or "").strip(),
        raw_summary,
    ]
    if seg.get("is_sticker"):
        candidates.append(str(seg.get("filename") or "").strip())

    for raw in candidates:
        if not raw:
            continue
        base = Path(raw).name
        stem = re.sub(
            r"\.(?:gif|webp|png|jpe?g|bmp|heic|avif)$", "", base, flags=re.IGNORECASE
        ).strip()
        if not stem or len(stem) > 32:
            continue
        if re.fullmatch(r"\d{5,}", stem):
            continue
        if re.fullmatch(r"[0-9a-f]{12,}", stem, re.IGNORECASE):
            continue
        if re.fullmatch(
            r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}",
            stem,
            re.IGNORECASE,
        ):
            continue
        if re.match(r"^\d{4}[-_]?\d{2}[-_]?\d{2}[_\-\sT]?\d{2}[-_:]?\d{2}", stem):
            continue
        if _GENERIC_STICKER_STEM_RE.match(stem):
            continue
        return stem
    return ""


def _decode_file_uri(value: str) -> Path | None:
    if not value.startswith("file://"):
        return None
    parsed = urlparse(value)
    raw_path = unquote(parsed.path or "")
    # Windows file:///C:/... -> /C:/...
    if len(raw_path) >= 3 and raw_path[0] == "/" and raw_path[2] == ":":
        raw_path = raw_path[1:]
    return Path(raw_path)


def _guess_image_ext(data: bytes) -> str:
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return ".png"
    if data.startswith(b"\xff\xd8\xff"):
        return ".jpg"
    if data.startswith((b"GIF87a", b"GIF89a")):
        return ".gif"
    if data.startswith(b"RIFF") and b"WEBP" in data[:16]:
        return ".webp"
    return ".png"


def _guess_audio_ext(data: bytes) -> str:
    if data.startswith(b"RIFF") and b"WAVE" in data[:16]:
        return ".wav"
    if len(data) >= 8 and data[4:8] == b"ftyp":
        return ".m4a"
    if data.startswith(b"OggS"):
        return ".ogg"
    if data.startswith(b"ID3") or (len(data) > 1 and data[0] == 0xFF and (data[1] & 0xE0) == 0xE0):
        return ".mp3"
    if data.startswith(b"#!AMR"):
        return ".amr"
    if b"SILK" in data[:16]:
        return ".silk"
    return ".mp3"


async def _load_media_bytes(source: str) -> tuple[bytes, str, str] | None:
    """Resolve base64://, file://, local path, or http(s):// into (bytes, filename, mime)."""
    if not source:
        return None
    if source.startswith("base64://"):
        b64_payload = source[len("base64://") :].strip()
        try:
            raw = base64.b64decode(b64_payload, validate=False)
            return raw, "", ""
        except (binascii.Error, ValueError):
            return None

    if source.startswith("data:") and ";base64," in source:
        header, b64_payload = source.split(";base64,", 1)
        mime = header[5:]
        try:
            raw = base64.b64decode(b64_payload, validate=False)
            return raw, "", mime
        except (binascii.Error, ValueError):
            return None

    if source.startswith(("http://", "https://")):
        try:
            async with httpx.AsyncClient(timeout=20.0, follow_redirects=True) as client:
                resp = await client.get(source)
                resp.raise_for_status()
            parsed = urlparse(source)
            filename = Path(unquote(parsed.path)).name
            mime = resp.headers.get("content-type", "").split(";")[0].strip()
            return resp.content, filename, mime
        except Exception as exc:  # noqa: BLE001
            logger.warning("Failed to download outbound media %s: %s", source, exc)
            return None

    path = _decode_file_uri(source) or Path(source)
    if path.is_file():
        mime = mimetypes.guess_type(path.name)[0] or ""
        return path.read_bytes(), path.name, mime
    return None


def _normalize_inbound_segment_list(raw_message: Any) -> list[dict[str, Any]]:
    """Ensure OneBot segment array format for message payloads."""
    if isinstance(raw_message, list):
        return [seg for seg in raw_message if isinstance(seg, dict)]
    if isinstance(raw_message, str):
        return [{"type": "text", "data": {"text": raw_message}}] if raw_message else []
    return []


class OneBotBridge:
    """Maintains a OneBot v11 Universal Reverse-WS connection to AstrBot aiocqhttp."""

    def __init__(
        self,
        config: OneBotConfig,
        storage: GatewayStorage,
        *,
        on_bot_message: OnBotMessageCallback | None = None,
        on_poke: OnPokeCallback | None = None,
        on_status: OnStatusCallback | None = None,
        on_typing: OnTypingCallback | None = None,
    ) -> None:
        self.config = config
        self.storage = storage
        self.on_bot_message = on_bot_message
        self.on_poke = on_poke
        self.on_status = on_status
        self.on_typing = on_typing

        self._ws: Any = None
        self._send_lock = asyncio.Lock()
        self._stop_event = asyncio.Event()
        self._runner_task: asyncio.Task[None] | None = None
        self._connected = False
        self._start_time = int(time.time())

    @property
    def connected(self) -> bool:
        return self._connected and self._ws is not None

    async def start(self) -> None:
        if self._runner_task is not None and not self._runner_task.done():
            return
        self._stop_event.clear()
        self._runner_task = asyncio.create_task(self._connection_loop())

    async def stop(self) -> None:
        self._stop_event.set()
        if self._ws is not None:
            try:
                await self._ws.close()
            except Exception:  # noqa: BLE001
                pass
        if self._runner_task is not None:
            self._runner_task.cancel()
            try:
                await self._runner_task
            except asyncio.CancelledError:
                pass
            self._runner_task = None
        await self._set_connected(False)

    async def _set_connected(self, value: bool) -> None:
        if self._connected == value:
            return
        self._connected = value
        if self.on_status is not None:
            try:
                await self.on_status(value)
            except Exception:  # noqa: BLE001
                logger.exception("on_status callback failed")

    async def _send_ws_json(self, payload: dict[str, Any]) -> None:
        ws = self._ws
        if ws is None:
            raise ConnectionError("OneBot WebSocket is not connected to AstrBot")
        text = json.dumps(payload, ensure_ascii=False)
        async with self._send_lock:
            await ws.send(text)

    async def _connection_loop(self) -> None:
        delay = max(0.5, self.config.reconnect_min_seconds)
        max_delay = max(delay, self.config.reconnect_max_seconds)
        while not self._stop_event.is_set():
            headers = {
                "X-Self-ID": str(self.config.bot_uin),
                "X-Client-Role": "Universal",
            }
            if self.config.ws_token.strip():
                headers["Authorization"] = f"Bearer {self.config.ws_token.strip()}"

            try:
                logger.info("Connecting to AstrBot OneBot WS: %s", self.config.ws_url)
                async with websockets.connect(
                    self.config.ws_url,
                    additional_headers=headers,
                    max_size=64 * 1024 * 1024,
                    ping_interval=20,
                    ping_timeout=20,
                ) as ws:
                    self._ws = ws
                    await self._set_connected(True)
                    delay = max(0.5, self.config.reconnect_min_seconds)
                    logger.info(
                        "Connected to AstrBot aiocqhttp (bot_uin=%s, user_uin=%s)",
                        self.config.bot_uin,
                        self.config.user_uin,
                    )

                    await self._send_ws_json(
                        {
                            "time": int(time.time()),
                            "self_id": self.config.bot_uin,
                            "post_type": "meta_event",
                            "meta_event_type": "lifecycle",
                            "sub_type": "connect",
                        }
                    )

                    hb_task = asyncio.create_task(self._heartbeat_loop())
                    try:
                        async for raw in ws:
                            await self._handle_raw_action(raw)
                    finally:
                        hb_task.cancel()
                        try:
                            await hb_task
                        except asyncio.CancelledError:
                            pass
            except asyncio.CancelledError:
                raise
            except Exception as exc:  # noqa: BLE001
                logger.warning("OneBot WS disconnected (%s); retrying in %.1fs", exc, delay)
            finally:
                self._ws = None
                await self._set_connected(False)

            try:
                await asyncio.wait_for(self._stop_event.wait(), timeout=delay)
            except asyncio.TimeoutError:
                pass
            delay = min(max_delay, delay * 1.8)

    async def _heartbeat_loop(self) -> None:
        interval = max(5.0, float(self.config.heartbeat_interval_seconds))
        while not self._stop_event.is_set() and self._ws is not None:
            await asyncio.sleep(interval)
            if self._ws is None:
                break
            try:
                await self._send_ws_json(
                    {
                        "time": int(time.time()),
                        "self_id": self.config.bot_uin,
                        "post_type": "meta_event",
                        "meta_event_type": "heartbeat",
                        "status": {"online": True, "good": True},
                        "interval": int(interval * 1000),
                    }
                )
            except Exception:  # noqa: BLE001
                break

    async def _handle_raw_action(self, raw: str | bytes) -> None:
        if isinstance(raw, bytes):
            raw = raw.decode("utf-8", errors="replace")
        try:
            payload = json.loads(raw)
        except json.JSONDecodeError:
            return
        if not isinstance(payload, dict) or "action" not in payload:
            return

        action = str(payload.get("action", ""))
        params = payload.get("params") if isinstance(payload.get("params"), dict) else {}
        echo = payload.get("echo")
        try:
            data = await self.dispatch_action(action, params)
            resp: dict[str, Any] = {
                "status": "ok",
                "retcode": 0,
                "data": data,
            }
        except Exception as exc:  # noqa: BLE001
            logger.exception("OneBot action %s failed", action)
            resp = {
                "status": "failed",
                "retcode": 1400,
                "msg": str(exc),
                "wording": str(exc),
                "data": None,
            }
        if echo is not None:
            resp["echo"] = echo
        await self._send_ws_json(resp)

    def _to_onebot_wire_segments(
        self, segments: list[dict[str, Any]], *, resolve_media_base64: bool = True
    ) -> tuple[list[dict[str, Any]], str]:
        """Convert App message segments into OneBot v11 wire segments + raw_message."""
        ob_segments: list[dict[str, Any]] = []
        raw_parts: list[str] = []

        for seg in segments:
            kind = str(seg.get("type", "")).lower()
            if kind == "reply":
                reply_id = seg.get("id") or seg.get("message_id")
                if reply_id is not None and str(reply_id).isdigit():
                    ob_segments.append({"type": "reply", "data": {"id": str(reply_id)}})
            elif kind == "text":
                text = str(seg.get("text", ""))
                if text:
                    ob_segments.append({"type": "text", "data": {"text": text}})
                    raw_parts.append(text)
            elif kind == "face":
                face_id = str(seg.get("id", "")).strip()
                name = str(seg.get("name", "")).strip() or FACE_NAME_FALLBACK.get(face_id, "")
                if name:
                    tag = f"[表情:{name}]"
                    ob_segments.append({"type": "text", "data": {"text": tag}})
                    raw_parts.append(tag)
                elif face_id.isdigit():
                    ob_segments.append({"type": "face", "data": {"id": face_id}})
            elif kind in {"image", "record", "file", "video"}:
                if kind == "image":
                    sticker_name = extract_meaningful_sticker_name(seg)
                    if sticker_name:
                        tag = f"[表情:{sticker_name}]"
                        ob_segments.append({"type": "text", "data": {"text": tag}})
                        raw_parts.append(tag)
                        continue
                media_id = str(seg.get("media_id", "")).strip()
                file_ref = str(seg.get("file", "")).strip()
                if media_id:
                    stored = self.storage.get_media(media_id)
                    if stored and Path(stored.file_path).is_file():
                        if resolve_media_base64:
                            b64 = base64.b64encode(
                                Path(stored.file_path).read_bytes()
                            ).decode("ascii")
                            seg_data: dict[str, Any] = {"file": f"base64://{b64}"}
                        else:
                            seg_data = {"file": stored.file_path}
                        if kind == "file" and stored.filename:
                            seg_data["name"] = stored.filename
                        ob_segments.append({"type": kind, "data": seg_data})
                        raw_parts.append(f"[{kind}]")
                elif file_ref:
                    seg_data = {"file": file_ref}
                    if kind == "file" and seg.get("filename"):
                        seg_data["name"] = str(seg["filename"])
                    ob_segments.append({"type": kind, "data": seg_data})
                    raw_parts.append(f"[{kind}]")

        return ob_segments, "".join(raw_parts)

    async def _ingest_onebot_segments(
        self, raw_segments: Any
    ) -> tuple[list[dict[str, Any]], str, int | None]:
        """Convert AstrBot outbound OneBot segments into App segments + local stored media."""
        raw_list = _normalize_inbound_segment_list(raw_segments)
        app_segments: list[dict[str, Any]] = []
        plain_parts: list[str] = []
        reply_to_msg_id: int | None = None

        for seg in raw_list:
            seg_type = str(seg.get("type", "")).lower()
            data = seg.get("data") if isinstance(seg.get("data"), dict) else {}

            if seg_type == "text":
                text = str(data.get("text", ""))
                if text:
                    app_segments.append({"type": "text", "text": text})
                    plain_parts.append(text)
            elif seg_type == "reply":
                raw_id = str(data.get("id", "")).strip()
                if raw_id.isdigit():
                    reply_to_msg_id = int(raw_id)
                    app_segments.append({"type": "reply", "id": reply_to_msg_id})
            elif seg_type == "face":
                face_id = str(data.get("id", "")).strip()
                face_name = FACE_NAME_FALLBACK.get(face_id, f"表情{face_id}")
                app_segments.append(
                    {"type": "face", "id": face_id, "name": face_name}
                )
                plain_parts.append(f"[表情:{face_name}]")
            elif seg_type in {"image", "record", "file", "video"}:
                source = str(data.get("file") or data.get("url") or "").strip()
                loaded = await _load_media_bytes(source)
                if loaded is not None:
                    raw_bytes, filename, mime = loaded
                    if not filename:
                        ext = (
                            _guess_image_ext(raw_bytes)
                            if seg_type == "image"
                            else _guess_audio_ext(raw_bytes)
                            if seg_type == "record"
                            else ".bin"
                        )
                        filename = f"{seg_type}{ext}"
                    stored = self.storage.save_media_bytes(
                        data=raw_bytes,
                        kind=seg_type,
                        filename=filename,
                        mime_type=mime,
                    )
                    app_segments.append({"type": seg_type, **stored.to_meta_dict()})
                elif source:
                    app_segments.append({"type": seg_type, "url": source})
            elif seg_type in {"node", "forward"}:
                nested = data.get("content") or data.get("messages")
                if isinstance(nested, (list, str)):
                    sub_segs, sub_plain, sub_reply = await self._ingest_onebot_segments(nested)
                    if reply_to_msg_id is None and sub_reply is not None:
                        reply_to_msg_id = sub_reply
                    if sub_segs:
                        if app_segments and sub_plain:
                            app_segments.append({"type": "text", "text": "\n"})
                            plain_parts.append("\n")
                        app_segments.extend(sub_segs)
                        plain_parts.append(sub_plain)
            elif seg_type == "at":
                qq = str(data.get("qq", "")).strip()
                if qq and qq != str(self.config.user_uin):
                    text = f"@{qq} "
                    app_segments.append({"type": "text", "text": text})
                    plain_parts.append(text)
            elif seg_type == "json":
                content = str(data.get("data", "")).strip()
                if content:
                    app_segments.append({"type": "text", "text": content})
                    plain_parts.append(content)
            else:
                text = str(data.get("text", "")).strip()
                if text:
                    app_segments.append({"type": "text", "text": text})
                    plain_parts.append(text)

        return app_segments, "".join(plain_parts), reply_to_msg_id

    def _stored_to_onebot_record(self, msg: StoredMessage) -> dict[str, Any]:
        """Serialize StoredMessage to OneBot v11 get_msg / get_friend_msg_history shape."""
        ob_segments, raw_msg = self._to_onebot_wire_segments(
            msg.segments, resolve_media_base64=True
        )
        return {
            "time": msg.created_at,
            "message_type": "private",
            "sub_type": "friend",
            "group_id": None,
            "self_id": self.config.bot_uin,
            "user_id": msg.sender_uin,
            "message_id": msg.onebot_msg_id,
            "message_seq": msg.onebot_msg_id,
            "real_id": msg.onebot_msg_id,
            "sender": {
                "user_id": msg.sender_uin,
                "nickname": msg.sender_name,
                "sex": "unknown",
            },
            "message": ob_segments or [{"type": "text", "data": {"text": msg.plain_text}}],
            "raw_message": raw_msg or msg.plain_text,
            "font": 0,
        }

    async def dispatch_action(self, action: str, params: dict[str, Any]) -> Any:
        if action in {"send_private_msg", "send_msg", "send_private_forward_msg", "send_forward_msg"}:
            msg_type = params.get("message_type")
            if action in {"send_msg", "send_forward_msg"} and (
                msg_type == "group" or params.get("group_id") is not None
            ):
                raise ValueError("Group messaging is not supported by Yeling private gateway")
            target_uid = params.get("user_id")
            if target_uid is not None and int(target_uid) != self.config.user_uin:
                raise ValueError(f"Unknown user_id {target_uid}")

            raw_msg_payload = (
                params.get("messages")
                if action in {"send_private_forward_msg", "send_forward_msg"}
                else params.get("message")
            )
            segments, plain_text, reply_to = await self._ingest_onebot_segments(
                raw_msg_payload
            )
            if not segments and not plain_text:
                return {"message_id": 0}

            stored, _ = self.storage.save_message(
                direction="bot",
                sender_uin=self.config.bot_uin,
                receiver_uin=self.config.user_uin,
                sender_name=self.config.bot_nickname,
                segments=segments,
                plain_text=plain_text,
                reply_to_msg_id=reply_to,
            )
            if self.on_bot_message is not None:
                await self.on_bot_message(stored)
            return {"message_id": stored.onebot_msg_id}

        if action == "get_login_info":
            return {
                "user_id": self.config.bot_uin,
                "nickname": self.config.bot_nickname,
            }

        if action == "get_stranger_info":
            uid = int(params.get("user_id") or self.config.user_uin)
            nickname = (
                self.config.bot_nickname
                if uid == self.config.bot_uin
                else self.config.user_nickname
            )
            return {
                "user_id": uid,
                "nickname": nickname,
                "nick": nickname,
                "sex": "unknown",
                "age": 0,
            }

        if action == "get_friend_list":
            return [
                {
                    "user_id": self.config.user_uin,
                    "nickname": self.config.user_nickname,
                    "remark": self.config.user_nickname,
                }
            ]

        if action == "get_group_list":
            return []

        if action == "get_status":
            return {"online": True, "good": True}

        if action == "get_version_info":
            return {
                "app_name": "YelingGateway",
                "app_version": "0.1.0",
                "protocol_version": "v11",
            }

        if action == "get_msg":
            raw_id = str(params.get("message_id", "")).strip()
            if not raw_id.isdigit():
                raise ValueError(f"Invalid message_id: {raw_id}")
            stored = self.storage.get_message_by_onebot_id(int(raw_id))
            if stored is None:
                raise ValueError(f"Message not found: {raw_id}")
            return self._stored_to_onebot_record(stored)

        if action == "get_friend_msg_history":
            raw_seq = params.get("message_seq")
            if raw_seq is not None and str(raw_seq).isdigit():
                stored = self.storage.get_message_by_onebot_id(int(raw_seq))
                records = [self._stored_to_onebot_record(stored)] if stored else []
                return {"messages": records}
            count = int(params.get("count") or 20)
            recent = self.storage.get_messages_before(None, limit=max(1, min(count, 50)))
            return {"messages": [self._stored_to_onebot_record(item) for item in recent]}

        if action in {"friend_poke", "send_poke", "send_like"}:
            event_data = {
                "type": "poke",
                "from_uin": str(self.config.bot_uin),
                "target_uin": str(params.get("user_id") or self.config.user_uin),
                "sender_name": self.config.bot_nickname,
                "created_at": int(time.time()),
            }
            if self.on_poke is not None:
                await self.on_poke(event_data)
            return {}

        if action == "set_input_status":
            raw_type = params.get("event_type", 1)
            try:
                event_type = int(raw_type)
            except (TypeError, ValueError):
                event_type = 1
            typing_data = {
                "typing": event_type == 1,
                "event_type": event_type,
                "user_id": str(params.get("user_id") or self.config.user_uin),
                "sender_name": self.config.bot_nickname,
                "ttl_seconds": 6,
                "created_at": int(time.time()),
            }
            if self.on_typing is not None:
                await self.on_typing(typing_data)
            return {}

        if action == ".handle_quick_operation_async":
            op = params.get("operation")
            if isinstance(op, dict) and "reply" in op:
                await self.dispatch_action(
                    "send_private_msg",
                    {
                        "user_id": self.config.user_uin,
                        "message": op["reply"],
                    },
                )
            return {}

        logger.debug("Unhandled OneBot action %s (returning empty dict)", action)
        return {}

    async def send_user_message(
        self,
        *,
        segments: list[dict[str, Any]],
        reply_to_msg_id: int | None = None,
        client_msg_id: str | None = None,
    ) -> tuple[StoredMessage, bool]:
        """Persist user message and forward to AstrBot if connected."""
        normalized_segments: list[dict[str, Any]] = []
        if reply_to_msg_id is not None and not any(
            str(seg.get("type", "")).lower() == "reply" for seg in segments
        ):
            normalized_segments.append({"type": "reply", "id": int(reply_to_msg_id)})

        plain_parts: list[str] = []
        for seg in segments:
            kind = str(seg.get("type", "")).lower()
            if kind == "text":
                text = str(seg.get("text", ""))
                if text:
                    normalized_segments.append({"type": "text", "text": text})
                    plain_parts.append(text)
            elif kind == "face":
                face_id = str(seg.get("id", "")).strip()
                name = str(seg.get("name", "")).strip() or FACE_NAME_FALLBACK.get(face_id, "")
                normalized_segments.append({"type": "face", "id": face_id, "name": name})
                if name:
                    plain_parts.append(f"[表情:{name}]")
            elif kind == "reply":
                rid = seg.get("id") or seg.get("message_id")
                if rid is not None and str(rid).isdigit():
                    reply_to_msg_id = int(rid)
                    normalized_segments.append({"type": "reply", "id": reply_to_msg_id})
            elif kind in {"image", "record", "file", "video"}:
                media_id = str(seg.get("media_id", "")).strip()
                stored_media = self.storage.get_media(media_id) if media_id else None
                is_sticker = bool(seg.get("is_sticker"))
                merged_seg: dict[str, Any] | None = None
                if stored_media is not None:
                    merged_seg = {"type": kind, **stored_media.to_meta_dict()}
                elif seg.get("url"):
                    merged_seg = {"type": kind, "url": str(seg["url"])}
                if merged_seg is not None:
                    if is_sticker:
                        merged_seg["is_sticker"] = True
                    sticker_name = (
                        extract_meaningful_sticker_name({**merged_seg, **seg})
                        if kind == "image"
                        else ""
                    )
                    if sticker_name:
                        merged_seg["sticker_name"] = sticker_name
                        merged_seg["summary"] = f"[{sticker_name}]"
                        plain_parts.append(f"[表情:{sticker_name}]")
                    normalized_segments.append(merged_seg)

        plain_text = "".join(plain_parts)
        stored, created = self.storage.save_message(
            direction="user",
            sender_uin=self.config.user_uin,
            receiver_uin=self.config.bot_uin,
            sender_name=self.config.user_nickname,
            segments=normalized_segments,
            plain_text=plain_text,
            reply_to_msg_id=reply_to_msg_id,
            client_msg_id=client_msg_id,
        )

        if created and self.connected:
            ob_segments, raw_msg = self._to_onebot_wire_segments(
                stored.segments, resolve_media_base64=True
            )
            event_payload = {
                "time": stored.created_at,
                "self_id": self.config.bot_uin,
                "post_type": "message",
                "message_type": "private",
                "sub_type": "friend",
                "message_id": stored.onebot_msg_id,
                "user_id": self.config.user_uin,
                "message": ob_segments,
                "raw_message": raw_msg or stored.plain_text,
                "font": 0,
                "sender": {
                    "user_id": self.config.user_uin,
                    "nickname": self.config.user_nickname,
                    "sex": "unknown",
                    "age": 0,
                },
            }
            await self._send_ws_json(event_payload)

        return stored, created

    async def send_user_poke(self) -> None:
        if not self.connected:
            raise ConnectionError("OneBot WebSocket is not connected to AstrBot")
        await self._send_ws_json(
            {
                "time": int(time.time()),
                "self_id": self.config.bot_uin,
                "post_type": "notice",
                "notice_type": "notify",
                "sub_type": "poke",
                "user_id": self.config.user_uin,
                "sender_id": self.config.user_uin,
                "target_id": self.config.bot_uin,
            }
        )
