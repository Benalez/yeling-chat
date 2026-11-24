"""Home PC Bridge connecting local AstrBot (OneBot v11 Reverse-WS) to Cloudflare Worker Gateway.

Why this bridge exists:
1. Connects OUTBOUND to Cloudflare Durable Object (/api/v1/bridge/ws), enabling true WebSocket
   Hibernation (0 idle duration billing) and 24/7 proactive messages from AstrBot.
2. Reads local media paths sent by AstrBot plugins (e.g., GPT-SoVITS voice WAVs and local sticker
   GIF/WebP files) on the home PC and uploads them (with SHA-256 deduplication) to Cloudflare.
3. Mirrors Apple Watch / iPhone health JSON received on Cloudflare directly to a local file
   (e.g. health.json) so local AstrBot body-monitor plugins keep working with zero changes.
"""

from __future__ import annotations

import argparse
import asyncio
import base64
import binascii
import hashlib
import json
import logging
import mimetypes
import re
import time
import uuid
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any
from urllib.parse import quote, unquote, urlencode, urlparse

import httpx
import websockets

logger = logging.getLogger("astrchat.bridge")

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
        stem = re.sub(r"\.(?:gif|webp|png|jpe?g|bmp|heic|avif)$", "", base, flags=re.IGNORECASE).strip()
        if not stem or len(stem) > 32:
            continue
        if re.fullmatch(r"\d{5,}", stem):
            continue
        if re.fullmatch(r"[0-9a-f]{12,}", stem, re.IGNORECASE):
            continue
        if re.fullmatch(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", stem, re.IGNORECASE):
            continue
        if re.match(r"^\d{4}[-_]?\d{2}[-_]?\d{2}[_\-\sT]?\d{2}[-_:]?\d{2}", stem):
            continue
        if _GENERIC_STICKER_STEM_RE.match(stem):
            continue
        return stem
    return ""


@dataclass
class BridgeConfig:
    cloud_base_url: str
    cloud_token: str
    room_id: str = "default"
    verify_tls: bool = True
    onebot_ws_url: str = "ws://127.0.0.1:6199/ws"
    onebot_ws_token: str = ""
    bot_uin: int = 100000001
    bot_nickname: str = "AI 伙伴"
    user_uin: int = 200000001
    user_nickname: str = "我"
    heartbeat_interval_seconds: float = 15.0
    health_output_file: str = ""
    reconnect_min_seconds: float = 1.0
    reconnect_max_seconds: float = 30.0
    extra_headers: dict[str, str] = field(default_factory=dict)

    @property
    def normalized_http_base(self) -> str:
        return self.cloud_base_url.strip().rstrip("/")

    @property
    def cloud_ws_url(self) -> str:
        base = self.normalized_http_base
        if base.startswith("https://"):
            ws_base = "wss://" + base[8:]
        elif base.startswith("http://"):
            ws_base = "ws://" + base[7:]
        else:
            ws_base = "wss://" + base
        return f"{ws_base}/api/v1/bridge/ws"

    @classmethod
    def from_file(cls, path: str | Path) -> BridgeConfig:
        raw = json.loads(Path(path).read_text(encoding="utf-8-sig"))
        cloud = raw.get("cloud") or {}
        onebot = raw.get("onebot") or {}
        health = raw.get("health") or {}
        reconnect = raw.get("reconnect") or {}
        cfg = cls(
            cloud_base_url=str(cloud.get("base_url") or "").strip(),
            cloud_token=str(cloud.get("token") or "").strip(),
            room_id=str(cloud.get("room_id") or "default").strip() or "default",
            verify_tls=bool(cloud.get("verify_tls", True)),
            onebot_ws_url=str(onebot.get("ws_url") or "ws://127.0.0.1:6199/ws").strip(),
            onebot_ws_token=str(onebot.get("ws_token") or "").strip(),
            bot_uin=int(onebot.get("bot_uin") or 100000001),
            bot_nickname=str(onebot.get("bot_nickname") or "AI 伙伴").strip(),
            user_uin=int(onebot.get("user_uin") or 200000001),
            user_nickname=str(onebot.get("user_nickname") or "我").strip(),
            heartbeat_interval_seconds=float(onebot.get("heartbeat_interval_seconds") or 15.0),
            health_output_file=str(health.get("output_file") or "").strip(),
            reconnect_min_seconds=float(reconnect.get("min_seconds") or 1.0),
            reconnect_max_seconds=float(reconnect.get("max_seconds") or 30.0),
        )
        if not cfg.cloud_base_url or not cfg.cloud_token:
            raise ValueError("cloud.base_url and cloud.token are required in bridge_config.json")
        return cfg


def _decode_file_uri(value: str) -> Path | None:
    if not value.startswith("file://"):
        return None
    parsed = urlparse(value)
    raw_path = unquote(parsed.path or "")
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
    return ".wav"


def _write_json_atomic(path: Path, payload: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.tmp")
    tmp.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
    tmp.replace(path)


def _normalize_inbound_segment_list(raw_message: Any) -> list[dict[str, Any]]:
    if isinstance(raw_message, list):
        return [seg for seg in raw_message if isinstance(seg, dict)]
    if isinstance(raw_message, str):
        return [{"type": "text", "data": {"text": raw_message}}] if raw_message else []
    return []


async def _load_local_or_remote_media(source: str) -> tuple[bytes, str, str] | None:
    if not source:
        return None
    if source.startswith("base64://"):
        try:
            raw = base64.b64decode(source[len("base64://") :].strip(), validate=False)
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
            filename = Path(unquote(urlparse(source).path)).name
            mime = resp.headers.get("content-type", "").split(";")[0].strip()
            return resp.content, filename, mime
        except Exception as exc:  # noqa: BLE001
            logger.warning("Failed to fetch remote media %s: %s", source, exc)
            return None

    path = _decode_file_uri(source) or Path(source)
    if path.is_file():
        mime = mimetypes.guess_type(path.name)[0] or ""
        return path.read_bytes(), path.name, mime
    return None


class AstrBotCloudflareBridge:
    """Bidirectional relay between local AstrBot OneBot WS and Cloudflare Worker DO."""

    def __init__(self, config: BridgeConfig) -> None:
        self.config = config
        self._stop = asyncio.Event()
        self._onebot_ws: Any = None
        self._cloud_ws: Any = None
        self._onebot_lock = asyncio.Lock()
        self._cloud_lock = asyncio.Lock()
        self._onebot_connected = False
        self._cloud_connected = False
        self._pending_acks: dict[str, asyncio.Future[dict[str, Any]]] = {}
        self._http = httpx.AsyncClient(
            timeout=30.0,
            verify=config.verify_tls,
            follow_redirects=True,
        )

    @property
    def onebot_connected(self) -> bool:
        return self._onebot_connected and self._onebot_ws is not None

    @property
    def cloud_connected(self) -> bool:
        return self._cloud_connected and self._cloud_ws is not None

    def _cloud_headers(self) -> dict[str, str]:
        headers = {
            "Authorization": f"Bearer {self.config.cloud_token}",
            "X-Room-ID": self.config.room_id,
        }
        headers.update(self.config.extra_headers)
        return headers

    async def start(self) -> None:
        self._stop.clear()
        await asyncio.gather(
            self._onebot_loop(),
            self._cloud_loop(),
        )

    async def stop(self) -> None:
        self._stop.set()
        for ws in (self._onebot_ws, self._cloud_ws):
            if ws is not None:
                try:
                    await ws.close()
                except Exception:  # noqa: BLE001
                    pass
        await self._http.aclose()

    async def _send_onebot(self, payload: dict[str, Any]) -> None:
        ws = self._onebot_ws
        if ws is None:
            raise ConnectionError("Local AstrBot OneBot WS not connected")
        async with self._onebot_lock:
            await ws.send(json.dumps(payload, ensure_ascii=False))

    async def _send_cloud(self, payload: dict[str, Any]) -> None:
        ws = self._cloud_ws
        if ws is None:
            raise ConnectionError("Cloudflare bridge WS not connected")
        async with self._cloud_lock:
            await ws.send(json.dumps(payload, ensure_ascii=False))

    def _apply_profile_update(self, profile: dict[str, Any]) -> None:
        if not isinstance(profile, dict):
            return
        if profile.get("bot_name"):
            self.config.bot_nickname = str(profile["bot_name"]).strip()
        if profile.get("user_name"):
            self.config.user_nickname = str(profile["user_name"]).strip()
        if str(profile.get("bot_uin", "")).isdigit():
            self.config.bot_uin = int(profile["bot_uin"])
        if str(profile.get("user_uin", "")).isdigit():
            self.config.user_uin = int(profile["user_uin"])

    def _write_health_if_configured(self, health: Any) -> None:
        target = self.config.health_output_file.strip()
        if not target or not isinstance(health, dict):
            return
        try:
            _write_json_atomic(Path(target), health)
            logger.info("Synced health JSON to %s (date=%s)", target, health.get("date"))
        except Exception as exc:  # noqa: BLE001
            logger.warning("Failed to write local health file %s: %s", target, exc)

    # ---- Media upload/download with Cloudflare Worker ----

    async def _upload_media_to_cloud(
        self, raw_bytes: bytes, *, kind: str, filename: str, mime: str
    ) -> dict[str, Any] | None:
        sha = hashlib.sha256(raw_bytes).hexdigest()
        base = self.config.normalized_http_base
        headers = self._cloud_headers()
        try:
            lookup = await self._http.get(
                f"{base}/api/v1/media/lookup",
                params={"sha256": sha, "kind": kind},
                headers=headers,
            )
            if lookup.status_code == 200:
                existing = lookup.json().get("media")
                if isinstance(existing, dict) and existing.get("media_id"):
                    return existing
        except Exception as exc:  # noqa: BLE001
            logger.debug("Media lookup skipped: %s", exc)

        try:
            resp = await self._http.post(
                f"{base}/api/v1/media/upload",
                params={"kind": kind},
                headers=headers,
                files={"file": (filename, raw_bytes, mime or "application/octet-stream")},
            )
            resp.raise_for_status()
            meta = resp.json().get("media")
            return meta if isinstance(meta, dict) else None
        except Exception as exc:  # noqa: BLE001
            logger.warning("Failed to upload %s to Cloudflare: %s", kind, exc)
            return None

    async def _download_cloud_media(self, media_id: str) -> bytes | None:
        base = self.config.normalized_http_base
        try:
            resp = await self._http.get(
                f"{base}/api/v1/media/{quote(media_id)}",
                headers=self._cloud_headers(),
            )
            if resp.status_code == 200:
                return resp.content
        except Exception as exc:  # noqa: BLE001
            logger.warning("Failed to download media %s from Cloudflare: %s", media_id, exc)
        return None

    # ---- Segment conversion ----

    async def _app_segments_to_onebot(
        self, segments: list[dict[str, Any]]
    ) -> tuple[list[dict[str, Any]], str]:
        ob_segments: list[dict[str, Any]] = []
        raw_parts: list[str] = []

        for seg in segments:
            kind = str(seg.get("type", "")).lower()
            if kind == "reply":
                rid = seg.get("id") or seg.get("message_id")
                if rid is not None and str(rid).isdigit():
                    ob_segments.append({"type": "reply", "data": {"id": str(rid)}})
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
                if media_id:
                    data = await self._download_cloud_media(media_id)
                    if data is not None:
                        b64 = base64.b64encode(data).decode("ascii")
                        seg_data: dict[str, Any] = {"file": f"base64://{b64}"}
                        if kind == "file" and seg.get("filename"):
                            seg_data["name"] = str(seg["filename"])
                        ob_segments.append({"type": kind, "data": seg_data})
                        raw_parts.append(f"[{kind}]")
                elif seg.get("url"):
                    seg_data = {"file": str(seg["url"])}
                    if kind == "file" and seg.get("filename"):
                        seg_data["name"] = str(seg["filename"])
                    ob_segments.append({"type": kind, "data": seg_data})
                    raw_parts.append(f"[{kind}]")

        return ob_segments, "".join(raw_parts)

    async def _ingest_onebot_segments(
        self, raw_segments: Any
    ) -> tuple[list[dict[str, Any]], str, int | None]:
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
                app_segments.append({"type": "face", "id": face_id, "name": face_name})
                plain_parts.append(f"[表情:{face_name}]")
            elif seg_type in {"image", "record", "file", "video"}:
                source = str(data.get("file") or data.get("url") or "").strip()
                loaded = await _load_local_or_remote_media(source)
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
                    meta = await self._upload_media_to_cloud(
                        raw_bytes, kind=seg_type, filename=filename, mime=mime
                    )
                    if meta is not None:
                        app_segments.append({"type": seg_type, **meta})
                    elif source:
                        app_segments.append({"type": seg_type, "url": source})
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

    async def _stored_dict_to_onebot_record(self, msg: dict[str, Any]) -> dict[str, Any]:
        ob_segments, raw_msg = await self._app_segments_to_onebot(msg.get("segments") or [])
        sender_uin = int(msg.get("sender_uin") or self.config.user_uin)
        onebot_id = int(msg.get("onebot_msg_id") or 0)
        plain = str(msg.get("plain_text") or "")
        return {
            "time": int(msg.get("created_at") or time.time()),
            "message_type": "private",
            "sub_type": "friend",
            "group_id": None,
            "self_id": self.config.bot_uin,
            "user_id": sender_uin,
            "message_id": onebot_id,
            "message_seq": onebot_id,
            "real_id": onebot_id,
            "sender": {
                "user_id": sender_uin,
                "nickname": str(msg.get("sender_name") or self.config.user_nickname),
                "sex": "unknown",
            },
            "message": ob_segments or [{"type": "text", "data": {"text": plain}}],
            "raw_message": raw_msg or plain,
            "font": 0,
        }

    # ---- OneBot Action Dispatcher (AstrBot -> Cloudflare) ----

    async def dispatch_onebot_action(self, action: str, params: dict[str, Any]) -> Any:
        if action in {"send_private_msg", "send_msg", "send_private_forward_msg", "send_forward_msg"}:
            msg_type = params.get("message_type")
            if action in {"send_msg", "send_forward_msg"} and (
                msg_type == "group" or params.get("group_id") is not None
            ):
                raise ValueError("Group messaging is not supported by private bridge")
            target_uid = params.get("user_id")
            if target_uid is not None and int(target_uid) != self.config.user_uin:
                raise ValueError(f"Unknown user_id {target_uid}")

            raw_payload = (
                params.get("messages")
                if action in {"send_private_forward_msg", "send_forward_msg"}
                else params.get("message")
            )
            segments, plain_text, reply_to = await self._ingest_onebot_segments(raw_payload)
            if not segments and not plain_text:
                return {"message_id": 0}

            req_id = uuid.uuid4().hex
            loop = asyncio.get_running_loop()
            ack_fut: asyncio.Future[dict[str, Any]] = loop.create_future()
            self._pending_acks[req_id] = ack_fut
            try:
                await self._send_cloud(
                    {
                        "type": "bridge_bot_message",
                        "req_id": req_id,
                        "segments": segments,
                        "plain_text": plain_text,
                        "reply_to_msg_id": reply_to,
                    }
                )
                ack = await asyncio.wait_for(ack_fut, timeout=15.0)
                return {"message_id": int(ack.get("onebot_msg_id") or 0)}
            finally:
                self._pending_acks.pop(req_id, None)

        if action == "get_login_info":
            return {"user_id": self.config.bot_uin, "nickname": self.config.bot_nickname}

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
                "app_name": "AstrChatCloudflareBridge",
                "app_version": "1.0.0",
                "protocol_version": "v11",
            }

        if action == "get_msg":
            raw_id = str(params.get("message_id", "")).strip()
            if not raw_id.isdigit():
                raise ValueError(f"Invalid message_id: {raw_id}")
            resp = await self._http.get(
                f"{self.config.normalized_http_base}/api/v1/messages/by-onebot/{raw_id}",
                headers=self._cloud_headers(),
            )
            if resp.status_code != 200:
                raise ValueError(f"Message not found: {raw_id}")
            return await self._stored_dict_to_onebot_record(resp.json()["message"])

        if action == "get_friend_msg_history":
            raw_seq = params.get("message_seq")
            if raw_seq is not None and str(raw_seq).isdigit():
                resp = await self._http.get(
                    f"{self.config.normalized_http_base}/api/v1/messages/by-onebot/{raw_seq}",
                    headers=self._cloud_headers(),
                )
                if resp.status_code == 200:
                    rec = await self._stored_dict_to_onebot_record(resp.json()["message"])
                    return {"messages": [rec]}
                return {"messages": []}

            count = max(1, min(50, int(params.get("count") or 20)))
            resp = await self._http.get(
                f"{self.config.normalized_http_base}/api/v1/messages/history",
                params={"limit": count},
                headers=self._cloud_headers(),
            )
            if resp.status_code != 200:
                return {"messages": []}
            msgs = resp.json().get("messages") or []
            records = [await self._stored_dict_to_onebot_record(m) for m in msgs]
            return {"messages": records}

        if action in {"friend_poke", "send_poke", "send_like"}:
            if self.cloud_connected:
                await self._send_cloud({"type": "bridge_poke"})
            return {}

        if action == "set_input_status":
            try:
                event_type = int(params.get("event_type", 1))
            except (TypeError, ValueError):
                event_type = 1
            if self.cloud_connected:
                await self._send_cloud(
                    {
                        "type": "bridge_typing",
                        "typing": event_type == 1,
                        "event_type": event_type,
                    }
                )
            return {}

        if action == ".handle_quick_operation_async":
            op = params.get("operation")
            if isinstance(op, dict) and "reply" in op:
                await self.dispatch_onebot_action(
                    "send_private_msg",
                    {"user_id": self.config.user_uin, "message": op["reply"]},
                )
            return {}

        return {}

    # ---- Forward user messages & pokes from Cloudflare -> Local AstrBot ----

    async def _forward_user_message_to_onebot(self, msg: dict[str, Any]) -> None:
        if not self.onebot_connected:
            logger.warning("Dropping/deferring user message seq=%s because AstrBot is offline", msg.get("seq_id"))
            return
        ob_segments, raw_msg = await self._app_segments_to_onebot(msg.get("segments") or [])
        event_payload = {
            "time": int(msg.get("created_at") or time.time()),
            "self_id": self.config.bot_uin,
            "post_type": "message",
            "message_type": "private",
            "sub_type": "friend",
            "message_id": int(msg.get("onebot_msg_id") or 0),
            "user_id": self.config.user_uin,
            "message": ob_segments,
            "raw_message": raw_msg or str(msg.get("plain_text") or ""),
            "font": 0,
            "sender": {
                "user_id": self.config.user_uin,
                "nickname": self.config.user_nickname,
                "sex": "unknown",
                "age": 0,
            },
        }
        await self._send_onebot(event_payload)
        if self.cloud_connected and msg.get("seq_id"):
            await self._send_cloud({"type": "bridge_msg_delivered", "seq_id": int(msg["seq_id"])})

    async def _forward_user_poke_to_onebot(self) -> None:
        if not self.onebot_connected:
            return
        await self._send_onebot(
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

    # ---- Connection loops ----

    async def _notify_cloud_status(self) -> None:
        if not self.cloud_connected:
            return
        try:
            await self._send_cloud(
                {"type": "bridge_status", "onebot_connected": self.onebot_connected}
            )
        except Exception:  # noqa: BLE001
            pass

    async def _handle_onebot_raw(self, raw: str | bytes) -> None:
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
            data = await self.dispatch_onebot_action(action, params)
            resp: dict[str, Any] = {"status": "ok", "retcode": 0, "data": data}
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
        await self._send_onebot(resp)

    async def _onebot_heartbeat_loop(self) -> None:
        interval = max(5.0, self.config.heartbeat_interval_seconds)
        while not self._stop.is_set() and self._onebot_ws is not None:
            await asyncio.sleep(interval)
            if self._onebot_ws is None:
                break
            try:
                await self._send_onebot(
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

    async def _onebot_loop(self) -> None:
        delay = max(0.5, self.config.reconnect_min_seconds)
        max_delay = max(delay, self.config.reconnect_max_seconds)
        while not self._stop.is_set():
            headers = {
                "X-Self-ID": str(self.config.bot_uin),
                "X-Client-Role": "Universal",
            }
            if self.config.onebot_ws_token:
                headers["Authorization"] = f"Bearer {self.config.onebot_ws_token}"

            try:
                logger.info("Connecting to local AstrBot OneBot WS: %s", self.config.onebot_ws_url)
                async with websockets.connect(
                    self.config.onebot_ws_url,
                    additional_headers=headers,
                    max_size=64 * 1024 * 1024,
                    ping_interval=20,
                    ping_timeout=20,
                ) as ws:
                    self._onebot_ws = ws
                    self._onebot_connected = True
                    delay = max(0.5, self.config.reconnect_min_seconds)
                    logger.info("Connected to local AstrBot (bot_uin=%s)", self.config.bot_uin)

                    await self._send_onebot(
                        {
                            "time": int(time.time()),
                            "self_id": self.config.bot_uin,
                            "post_type": "meta_event",
                            "meta_event_type": "lifecycle",
                            "sub_type": "connect",
                        }
                    )
                    await self._notify_cloud_status()

                    hb = asyncio.create_task(self._onebot_heartbeat_loop())
                    try:
                        async for raw in ws:
                            asyncio.create_task(self._handle_onebot_raw(raw))
                    finally:
                        hb.cancel()
                        try:
                            await hb
                        except asyncio.CancelledError:
                            pass
            except asyncio.CancelledError:
                raise
            except Exception as exc:  # noqa: BLE001
                logger.warning("Local AstrBot WS disconnected (%s); retrying in %.1fs", exc, delay)
            finally:
                self._onebot_ws = None
                self._onebot_connected = False
                await self._notify_cloud_status()

            try:
                await asyncio.wait_for(self._stop.wait(), timeout=delay)
            except asyncio.TimeoutError:
                pass
            delay = min(max_delay, delay * 1.8)

    async def _handle_cloud_frame(self, raw: str | bytes) -> None:
        if isinstance(raw, bytes):
            raw = raw.decode("utf-8", errors="replace")
        try:
            frame = json.loads(raw)
        except json.JSONDecodeError:
            return
        if not isinstance(frame, dict):
            return

        ftype = str(frame.get("type", "")).lower()
        data = frame.get("data")

        if ftype == "bridge_welcome" and isinstance(data, dict):
            self._apply_profile_update(data.get("profile") or {})
            self._write_health_if_configured(data.get("latest_health"))
            pending = data.get("pending_user_messages") or []
            if isinstance(pending, list) and self.onebot_connected:
                for msg in pending:
                    if isinstance(msg, dict):
                        await self._forward_user_message_to_onebot(msg)
        elif ftype == "bridge_profile_updated" and isinstance(data, dict):
            self._apply_profile_update(data)
        elif ftype == "bridge_health_sync" and isinstance(data, dict):
            self._write_health_if_configured(data)
        elif ftype == "bridge_user_message" and isinstance(data, dict):
            await self._forward_user_message_to_onebot(data)
        elif ftype == "bridge_user_poke":
            await self._forward_user_poke_to_onebot()
        elif ftype == "bridge_ack":
            req_id = str(frame.get("req_id") or "")
            fut = self._pending_acks.get(req_id)
            if fut and not fut.done():
                fut.set_result(data if isinstance(data, dict) else {})

    async def _cloud_loop(self) -> None:
        delay = max(0.5, self.config.reconnect_min_seconds)
        max_delay = max(delay, self.config.reconnect_max_seconds)
        while not self._stop.is_set():
            qs = urlencode(
                {
                    "room": self.config.room_id,
                    "onebot_connected": "1" if self.onebot_connected else "0",
                    "version": "1.0.0",
                }
            )
            ws_url = f"{self.config.cloud_ws_url}?{qs}"
            try:
                logger.info("Connecting to Cloudflare Gateway Bridge WS: %s", self.config.cloud_ws_url)
                async with websockets.connect(
                    ws_url,
                    additional_headers=self._cloud_headers(),
                    max_size=32 * 1024 * 1024,
                    ping_interval=30,
                    ping_timeout=20,
                ) as ws:
                    self._cloud_ws = ws
                    self._cloud_connected = True
                    delay = max(0.5, self.config.reconnect_min_seconds)
                    logger.info("Connected to Cloudflare Gateway (room=%s)", self.config.room_id)
                    await self._notify_cloud_status()

                    async for raw in ws:
                        asyncio.create_task(self._handle_cloud_frame(raw))
            except asyncio.CancelledError:
                raise
            except Exception as exc:  # noqa: BLE001
                logger.warning("Cloudflare Bridge WS disconnected (%s); retrying in %.1fs", exc, delay)
            finally:
                self._cloud_ws = None
                self._cloud_connected = False
                for fut in list(self._pending_acks.values()):
                    if not fut.done():
                        fut.set_exception(ConnectionError("Cloudflare bridge disconnected"))

            try:
                await asyncio.wait_for(self._stop.wait(), timeout=delay)
            except asyncio.TimeoutError:
                pass
            delay = min(max_delay, delay * 1.8)


def main() -> None:
    parser = argparse.ArgumentParser(description="AstrBot <-> Cloudflare Gateway Home Bridge")
    parser.add_argument("--config", default="bridge_config.json", help="Path to bridge_config.json")
    args = parser.parse_args()

    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
    )
    cfg = BridgeConfig.from_file(args.config)
    bridge = AstrBotCloudflareBridge(cfg)
    try:
        asyncio.run(bridge.start())
    except KeyboardInterrupt:
        logger.info("Bridge stopped by user")


if __name__ == "__main__":
    main()
