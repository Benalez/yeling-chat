"""FastAPI HTTP + WebSocket API exposed to the Yeling mobile app."""

from __future__ import annotations

import asyncio
from collections import deque
from datetime import datetime
import gzip
import json
import logging
import math
import re
import secrets
import time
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
from pydantic import BaseModel, Field, ValidationError, field_validator
from starlette.requests import ClientDisconnect

from .config import GatewayConfig, build_pairing_payload
from .onebot_bridge import OneBotBridge
from .push_service import OfflinePushService, format_notification_body
from .storage import GatewayStorage, StoredMessage

logger = logging.getLogger("yeling_gateway.api")

MAX_UPLOAD_BYTES = 25 * 1024 * 1024
STATIC_DIR = Path(__file__).resolve().parent / "static"
AUTH_FAIL_WINDOW_SECONDS = 60.0
AUTH_FAIL_MAX_ATTEMPTS = 10
AUTH_FAIL_BLOCK_SECONDS = 120.0
HEALTH_CARRY_OVER_FIELDS = (
    "steps",
    "sleep_hours",
    "sleep_deep_hours",
    "sleep_rem_hours",
    "sleep_core_hours",
    "resting_bpm",
    "heart_bpm",
    "latest_bpm",
    "active_energy_kcal",
    "exercise_minutes",
    "distance_m",
    "stress",
    "blood_oxygen",
)


class SendMessageRequest(BaseModel):
    segments: list[dict[str, Any]] = Field(default_factory=list)
    text: str | None = None
    reply_to_msg_id: int | None = None
    client_msg_id: str | None = None


class MarkReadRequest(BaseModel):
    seq_id: int = Field(..., ge=0)


def _coerce_optional_number(value: Any) -> float | None:
    if value is None:
        return None
    if isinstance(value, bool):
        raise ValueError("Boolean value is not valid for numeric health metrics")
    if isinstance(value, (int, float)):
        num = float(value)
    elif isinstance(value, str):
        text = value.strip()
        if not text or text.lower() in {"none", "null", "n/a", "--"}:
            return None
        cleaned = text.replace(",", "")
        match = re.match(
            r"^\s*([-+]?\d+(?:\.\d+)?)\s*(?:步|bpm|次/分|次|小时|h|分钟|min|m|秒|s|千卡|kcal|%)?\s*$",
            cleaned,
            re.IGNORECASE,
        )
        num = float(match.group(1)) if match else float(cleaned)
    else:
        raise ValueError(f"Unsupported numeric value: {value!r}")
    if not math.isfinite(num):
        raise ValueError("Health metric must be finite")
    return num


class HealthReportRequest(BaseModel):
    recorded_at: str | None = None
    steps: float | None = Field(default=None, ge=0, le=500000)
    sleep_hours: float | None = Field(default=None, ge=0, le=864000)
    sleep_minutes: float | None = Field(default=None, ge=0, le=14400)
    sleep_seconds: float | None = Field(default=None, ge=0, le=864000)
    resting_bpm: float | None = Field(default=None, gt=0, le=300)
    heart_bpm: float | None = Field(default=None, gt=0, le=300)
    latest_bpm: float | None = Field(default=None, gt=0, le=300)
    active_energy_kcal: float | None = Field(default=None, ge=0, le=100000)
    exercise_minutes: float | None = Field(default=None, ge=0, le=1440)
    distance_m: float | None = Field(default=None, ge=0, le=500000)
    stress: float | None = Field(default=None, ge=0, le=100)
    blood_oxygen: float | None = Field(default=None, ge=0, le=100)
    source: str = "ios_shortcut"

    @field_validator(
        "steps",
        "sleep_hours",
        "sleep_minutes",
        "sleep_seconds",
        "resting_bpm",
        "heart_bpm",
        "latest_bpm",
        "active_energy_kcal",
        "exercise_minutes",
        "distance_m",
        "stress",
        "blood_oxygen",
        mode="before",
    )
    @classmethod
    def _clean_numeric_field(cls, value: Any) -> float | None:
        return _coerce_optional_number(value)


class _AuthFailureLimiter:
    """Sliding-window tracker that temporarily locks out brute-force callers."""

    def __init__(
        self,
        *,
        window_seconds: float = AUTH_FAIL_WINDOW_SECONDS,
        max_attempts: int = AUTH_FAIL_MAX_ATTEMPTS,
        block_seconds: float = AUTH_FAIL_BLOCK_SECONDS,
    ) -> None:
        self._window_seconds = window_seconds
        self._max_attempts = max_attempts
        self._block_seconds = block_seconds
        self._failures: dict[str, deque[float]] = {}
        self._blocked_until: dict[str, float] = {}

    def check_blocked(self, key: str) -> int:
        now = time.monotonic()
        until = self._blocked_until.get(key, 0.0)
        if until <= now:
            self._blocked_until.pop(key, None)
            return 0
        return max(1, math.ceil(until - now))

    def record_failure(self, key: str) -> None:
        now = time.monotonic()
        bucket = self._failures.setdefault(key, deque())
        cutoff = now - self._window_seconds
        while bucket and bucket[0] < cutoff:
            bucket.popleft()
        bucket.append(now)
        if len(bucket) >= self._max_attempts:
            self._blocked_until[key] = now + self._block_seconds
            bucket.clear()

    def reset(self, key: str) -> None:
        self._failures.pop(key, None)
        self._blocked_until.pop(key, None)


class MobileConnectionManager:
    """Tracks connected mobile app WebSockets and broadcasts live frames."""

    def __init__(self) -> None:
        self._clients: dict[WebSocket, dict[str, Any]] = {}
        self._lock = asyncio.Lock()

    async def connect(self, ws: WebSocket, *, foreground: bool = True) -> None:
        await ws.accept()
        async with self._lock:
            self._clients[ws] = {
                "foreground": bool(foreground),
                "last_seen": time.monotonic(),
            }

    async def disconnect(self, ws: WebSocket) -> None:
        async with self._lock:
            self._clients.pop(ws, None)

    def mark_activity(self, ws: WebSocket) -> None:
        state = self._clients.get(ws)
        if state is not None:
            state["last_seen"] = time.monotonic()

    def set_foreground(self, ws: WebSocket, foreground: bool) -> None:
        state = self._clients.get(ws)
        if state is not None:
            state["foreground"] = bool(foreground)
            state["last_seen"] = time.monotonic()

    def active_count(self) -> int:
        return len(self._clients)

    def foreground_count(self, *, stale_seconds: float = 25.0) -> int:
        now = time.monotonic()
        return sum(
            1
            for state in self._clients.values()
            if state.get("foreground", True)
            and (stale_seconds <= 0 or (now - float(state.get("last_seen", now))) <= stale_seconds)
        )

    async def broadcast(self, payload: dict[str, Any]) -> None:
        async with self._lock:
            targets = list(self._clients.keys())
        stale: list[WebSocket] = []
        for ws in targets:
            try:
                await ws.send_json(payload)
            except Exception:  # noqa: BLE001
                stale.append(ws)
        if stale:
            async with self._lock:
                for ws in stale:
                    self._clients.pop(ws, None)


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


def _extract_host_only(raw_host: str) -> str:
    value = raw_host.strip().lower()
    if not value:
        return ""
    if value.startswith("["):
        end = value.find("]")
        return value[1:end] if end != -1 else value.strip("[]")
    if value.count(":") == 1:
        return value.split(":", 1)[0]
    return value


def _is_loopback_request(request: Request) -> bool:
    host_from_header = _extract_host_only(request.headers.get("host") or "")
    host_from_url = (request.url.hostname or "").strip().lower().strip("[]")
    candidate = host_from_header or host_from_url
    client_host = ((request.client.host if request.client else "") or "").strip().lower()
    if client_host and client_host not in {"127.0.0.1", "::1", "testclient"}:
        return False
    return candidate in {"127.0.0.1", "localhost", "::1", "testserver"}


def _normalize_sleep_hours(payload: HealthReportRequest) -> float | None:
    if payload.sleep_seconds is not None:
        return round(payload.sleep_seconds / 3600.0, 2)
    if payload.sleep_minutes is not None:
        return round(payload.sleep_minutes / 60.0, 2)
    if payload.sleep_hours is not None:
        val = float(payload.sleep_hours)
        if val > 300:
            return round(val / 3600.0, 2)
        if val > 24:
            return round(val / 60.0, 2)
        return round(val, 2)
    return None


def _parse_local_datetime(raw: str | None) -> datetime:
    local_tz = datetime.now().astimezone().tzinfo
    if raw is None or not raw.strip():
        return datetime.now().astimezone().replace(microsecond=0)
    text = raw.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    dt: datetime | None = None
    try:
        dt = datetime.fromisoformat(text)
    except ValueError:
        for fmt in (
            "%Y-%m-%d %H:%M:%S %z",
            "%Y-%m-%d %H:%M %z",
            "%Y-%m-%dT%H:%M:%S%z",
            "%Y年%m月%d日 %H:%M:%S",
            "%Y年%m月%d日 %H:%M",
            "%Y年%m月%d日%H:%M",
            "%Y/%m/%d %H:%M:%S",
            "%Y/%m/%d %H:%M",
            "%Y-%m-%d %H:%M:%S",
            "%Y-%m-%d %H:%M",
        ):
            try:
                dt = datetime.strptime(text, fmt)
                break
            except ValueError:
                continue
    if dt is None:
        logger.warning("Unrecognized recorded_at %r, using current local time", raw)
        return datetime.now().astimezone().replace(microsecond=0)
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=local_tz)
    return dt.replace(microsecond=0)


def _extract_health_auto_export_payload(raw_body: dict[str, Any]) -> dict[str, Any]:
    """Convert Health Auto Export JSON webhook payloads into HealthReportRequest fields."""
    data_block = raw_body.get("data")
    if not isinstance(data_block, dict) or not isinstance(data_block.get("metrics"), list):
        return raw_body

    parsed: dict[str, Any] = {"source": str(raw_body.get("source") or "health_auto_export")}
    newest_dt: datetime | None = None
    newest_raw: str | None = None

    def _track_date(raw_date: Any) -> None:
        nonlocal newest_dt, newest_raw
        if not isinstance(raw_date, str) or not raw_date.strip():
            return
        cand_dt = _parse_local_datetime(raw_date)
        if newest_dt is None or cand_dt >= newest_dt:
            newest_dt = cand_dt
            newest_raw = cand_dt.isoformat(timespec="seconds")

    for metric in data_block["metrics"]:
        if not isinstance(metric, dict):
            continue
        name = str(metric.get("name") or "").strip().lower()
        units = str(metric.get("units") or "").strip().lower()
        entries = [e for e in (metric.get("data") or []) if isinstance(e, dict)]
        if not entries:
            continue
        for entry in entries:
            _track_date(entry.get("date"))

        if name in {"step_count", "steps"}:
            dated = [(str(e.get("date") or "")[:10], e) for e in entries]
            latest_day = max((d for d, _ in dated if d), default="")
            day_entries = [e for d, e in dated if not latest_day or d == latest_day]
            total = 0.0
            found = False
            for e in day_entries:
                v = _coerce_optional_number(e.get("qty"))
                if v is not None:
                    total += v
                    found = True
            if found:
                parsed["steps"] = total
        elif name in {"active_energy", "active_energy_burned", "active_energy_kcal"}:
            dated = [(str(e.get("date") or "")[:10], e) for e in entries]
            latest_day = max((d for d, _ in dated if d), default="")
            day_entries = [e for d, e in dated if not latest_day or d == latest_day]
            total = 0.0
            found = False
            for e in day_entries:
                v = _coerce_optional_number(e.get("qty"))
                if v is not None:
                    total += (v / 4.184) if units == "kj" else v
                    found = True
            if found:
                parsed["active_energy_kcal"] = total
        elif name in {"resting_heart_rate", "resting_bpm"}:
            last = entries[-1]
            val = _coerce_optional_number(last.get("qty") if last.get("qty") is not None else last.get("Avg"))
            if val is not None:
                parsed["resting_bpm"] = val
        elif name in {"heart_rate", "latest_bpm"}:
            last = entries[-1]
            raw_val = last.get("qty")
            if raw_val is None:
                raw_val = last.get("Avg") if last.get("Avg") is not None else last.get("Max")
            val = _coerce_optional_number(raw_val)
            if val is not None:
                parsed["latest_bpm"] = val
        elif name in {"blood_oxygen_saturation", "blood_oxygen", "oxygen_saturation"}:
            last = entries[-1]
            val = _coerce_optional_number(last.get("qty"))
            if val is not None:
                parsed["blood_oxygen"] = val
        elif name in {"sleep_analysis", "sleep"}:
            last = entries[-1]
            raw_val = (
                last.get("totalSleep")
                if last.get("totalSleep") is not None
                else (last.get("asleep") if last.get("asleep") is not None else last.get("qty"))
            )
            val = _coerce_optional_number(raw_val)
            if val is not None:
                if "sec" in units or units == "s":
                    parsed["sleep_seconds"] = val
                elif "min" in units or units == "m":
                    parsed["sleep_minutes"] = val
                else:
                    parsed["sleep_hours"] = val

    if newest_raw and not parsed.get("recorded_at"):
        parsed["recorded_at"] = newest_raw
    return parsed


def _extract_generic_health_payload(raw_any: Any) -> dict[str, Any]:
    """Normalize dict, list, or nested exporter payloads (e.g., Health Export) into HealthReportRequest fields."""
    if isinstance(raw_any, list):
        dicts = [item for item in raw_any if isinstance(item, dict)]
        if not dicts:
            return {}
        dicts.sort(key=lambda item: str(item.get("date") or item.get("recorded_at") or ""))
        raw_any = dicts[-1]

    if not isinstance(raw_any, dict):
        return {}

    data_block = raw_any.get("data")
    if isinstance(data_block, dict) and isinstance(data_block.get("metrics"), list):
        return _extract_health_auto_export_payload(raw_any)

    candidate = dict(raw_any)
    for wrapper_key in ("payload", "summary", "metrics", "health"):
        nested = candidate.get(wrapper_key)
        if isinstance(nested, dict):
            candidate = {**nested, **{k: v for k, v in candidate.items() if k != wrapper_key}}
    for list_key in ("days", "records", "entries", "data"):
        seq = candidate.get(list_key)
        if isinstance(seq, list):
            dicts = [item for item in seq if isinstance(item, dict)]
            if dicts:
                dicts.sort(
                    key=lambda item: str(
                        item.get("dayKey")
                        or item.get("date")
                        or item.get("dayStart")
                        or item.get("recorded_at")
                        or ""
                    )
                )
                latest_item = dicts[-1]
                if list_key == "days" and (
                    "dayKey" in latest_item
                    or "sleepStages" in latest_item
                    or "heartRateAvg" in latest_item
                ):
                    candidate.setdefault("source", "apple_watch_export")
                candidate = {**candidate, **latest_item}

    if isinstance(candidate.get("metrics"), list):
        return _extract_health_auto_export_payload({"data": {"metrics": candidate["metrics"]}, **{k: v for k, v in candidate.items() if k != "metrics"}})

    def _norm_key(k: str) -> str:
        return re.sub(r"[^a-z0-9\u4e00-\u9fff]", "", k.strip().lower())

    flat: dict[str, Any] = {}
    if isinstance(candidate.get("sleepStages"), list):
        total_asleep_sec = 0.0
        for st in candidate["sleepStages"]:
            if not isinstance(st, dict):
                continue
            stage_name = re.sub(r"[^a-z0-9_]", "", str(st.get("stage") or st.get("type") or "").strip().lower())
            if stage_name in {"awake", "inbed", "in_bed"}:
                continue
            sec = _coerce_optional_number(st.get("seconds") or st.get("durationSeconds") or st.get("duration"))
            if sec is not None and sec > 0:
                total_asleep_sec += sec
        if total_asleep_sec > 0:
            flat["sleep_seconds"] = total_asleep_sec

    date_keys = {"recordedat", "exportedat", "generatedat", "date", "timestamp", "time", "day", "daykey", "updatedat"}
    key_map = {
        "steps": "steps",
        "step": "steps",
        "totalsteps": "steps",
        "stepcount": "steps",
        "步数": "steps",
        "sleephours": "sleep_hours",
        "sleepminutes": "sleep_minutes",
        "sleepseconds": "sleep_seconds",
        "sleepduration": "sleep_hours",
        "totalsleep": "sleep_hours",
        "totalsleeptime": "sleep_hours",
        "asleep": "sleep_hours",
        "asleephours": "sleep_hours",
        "sleep": "sleep_hours",
        "sleepanalysis": "sleep_hours",
        "睡眠": "sleep_hours",
        "睡眠时长": "sleep_hours",
        "总睡眠": "sleep_hours",
        "restingbpm": "resting_bpm",
        "restinghr": "resting_bpm",
        "rhr": "resting_bpm",
        "restingheartrate": "resting_bpm",
        "静息心率": "resting_bpm",
        "heartbpm": "heart_bpm",
        "avghr": "heart_bpm",
        "heartrateavg": "heart_bpm",
        "avgheartrate": "heart_bpm",
        "latestbpm": "latest_bpm",
        "currenthr": "latest_bpm",
        "hr": "latest_bpm",
        "heartrate": "latest_bpm",
        "bpm": "latest_bpm",
        "心率": "latest_bpm",
        "activeenergykcal": "active_energy_kcal",
        "activeenergy": "active_energy_kcal",
        "activeenergyburned": "active_energy_kcal",
        "activecalories": "active_energy_kcal",
        "calories": "active_energy_kcal",
        "cal": "active_energy_kcal",
        "kcal": "active_energy_kcal",
        "消耗": "active_energy_kcal",
        "卡路里": "active_energy_kcal",
        "活动能量": "active_energy_kcal",
        "exerciseminutes": "exercise_minutes",
        "appleexercisetime": "exercise_minutes",
        "workoutminutes": "exercise_minutes",
        "锻炼时长": "exercise_minutes",
        "锻炼分钟": "exercise_minutes",
        "distance": "distance_m",
        "distancem": "distance_m",
        "walkdistance": "distance_m",
        "步行距离": "distance_m",
        "距离": "distance_m",
        "stress": "stress",
        "stressscore": "stress",
        "stresslevel": "stress",
        "压力": "stress",
        "压力值": "stress",
        "bloodoxygen": "blood_oxygen",
        "oxygen": "blood_oxygen",
        "bloodoxygensaturation": "blood_oxygen",
        "oxygensaturation": "blood_oxygen",
        "spo2": "blood_oxygen",
        "血氧": "blood_oxygen",
        "血氧饱和度": "blood_oxygen",
    }

    for k, v in candidate.items():
        if not isinstance(k, str):
            continue
        nk = _norm_key(k)
        if k == "source" and isinstance(v, str) and v.strip():
            flat["source"] = v.strip()
        elif nk in date_keys and isinstance(v, str) and v.strip() and "recorded_at" not in flat:
            flat["recorded_at"] = v.strip()
        elif nk in key_map:
            target = key_map[nk]
            if isinstance(v, dict):
                val = (
                    v.get("totalSleep")
                    or v.get("asleep_hours")
                    or v.get("asleep")
                    or v.get("hours")
                    or v.get("qty")
                    or v.get("Avg")
                    or v.get("avg")
                    or v.get("value")
                )
            elif isinstance(v, list) and v:
                last_item = v[-1]
                val = last_item.get("qty") or last_item.get("value") or last_item.get("Avg") if isinstance(last_item, dict) else last_item
            else:
                val = v
            if val is not None and target not in flat:
                flat[target] = val
    if "latest_bpm" not in flat and "heart_bpm" in flat:
        flat["latest_bpm"] = flat["heart_bpm"]
    return flat


def _write_json_atomic(path: Path, payload: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.tmp")
    tmp.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
    tmp.replace(path)


def _load_existing_health(path: Path) -> tuple[dict[str, Any], datetime] | None:
    if not path.is_file():
        return None
    try:
        raw = json.loads(path.read_text(encoding="utf-8-sig"))
    except Exception:  # noqa: BLE001
        return None
    if not isinstance(raw, dict):
        return None
    rec = raw.get("recorded_at")
    try:
        if isinstance(rec, str) and rec.strip():
            dt = _parse_local_datetime(rec)
        else:
            dt = datetime.fromtimestamp(path.stat().st_mtime).astimezone()
    except Exception:  # noqa: BLE001
        dt = datetime.fromtimestamp(path.stat().st_mtime).astimezone()
    return raw, dt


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
    auth_limiter = _AuthFailureLimiter()
    health_lock = asyncio.Lock()
    health_file = Path(config.gateway.data_dir) / "health.json"

    default_quick_actions: list[dict[str, str]] = [
        {"id": "voice_status", "label": "语音状态", "command": "/语音 状态", "icon": "record_voice_over"},
        {"id": "help", "label": "帮助指令", "command": "/help", "icon": "help_outline"},
        {"id": "new_chat", "label": "开启新对话", "command": "/reset", "icon": "refresh"},
    ]

    def _sanitize_quick_actions(raw: Any) -> list[dict[str, str]]:
        if not isinstance(raw, list):
            return list(default_quick_actions)
        cleaned: list[dict[str, str]] = []
        for idx, item in enumerate(raw[:20]):
            if not isinstance(item, dict):
                continue
            label = str(item.get("label") or "").strip()[:24]
            command = str(item.get("command") or "").strip()[:200]
            if not label or not command:
                continue
            cleaned.append(
                {
                    "id": str(item.get("id") or f"qa_{idx}").strip()[:48],
                    "label": label,
                    "command": command,
                    "icon": str(item.get("icon") or "bolt").strip()[:40],
                }
            )
        return cleaned

    saved_prof = store.get_json_kv("profile_settings")
    if isinstance(saved_prof, dict):
        if str(saved_prof.get("bot_name") or "").strip():
            config.onebot.bot_nickname = str(saved_prof["bot_name"]).strip()[:40]
        if str(saved_prof.get("user_name") or "").strip():
            config.onebot.user_nickname = str(saved_prof["user_name"]).strip()[:40]
    saved_push = store.get_json_kv("push_settings")
    if isinstance(saved_push, dict):
        for attr in ("bark_url", "bark_sound", "bark_group", "app_url_scheme", "ntfy_url", "ntfy_topic", "webhook_url"):
            if isinstance(saved_push.get(attr), str):
                setattr(config.push, attr, saved_push[attr].strip())
        if isinstance(saved_push.get("offline_grace_seconds"), (int, float)):
            config.push.offline_grace_seconds = max(0.0, min(30.0, float(saved_push["offline_grace_seconds"])))
        if isinstance(saved_push.get("notify_preview"), bool):
            config.push.notify_preview = saved_push["notify_preview"]

    pending_push_msgs: list[StoredMessage] = []
    pending_push_task: asyncio.Task[None] | None = None

    def _cancel_pending_push() -> None:
        nonlocal pending_push_task
        if pending_push_task is not None and not pending_push_task.done():
            pending_push_task.cancel()
        pending_push_task = None
        pending_push_msgs.clear()

    def _format_coalesced_push_body(batch: list[StoredMessage]) -> str:
        texts = [m.plain_text.strip() for m in batch if m.plain_text.strip()]
        if texts:
            merged = "\n".join(texts[-3:])
            return format_notification_body(
                merged,
                batch[-1].segments,
                show_preview=config.push.notify_preview,
            )
        last = batch[-1]
        return format_notification_body(
            last.plain_text,
            last.segments,
            show_preview=config.push.notify_preview,
        )

    async def _flush_pending_push(delay_seconds: float) -> None:
        nonlocal pending_push_task
        try:
            if delay_seconds > 0:
                await asyncio.sleep(delay_seconds)
            if ws_manager.foreground_count() == 0 and pending_push_msgs and pusher.is_configured():
                batch = list(pending_push_msgs)
                pending_push_msgs.clear()
                body = _format_coalesced_push_body(batch)
                await pusher.notify(title=config.onebot.bot_nickname, body=body)
            else:
                pending_push_msgs.clear()
        except asyncio.CancelledError:
            pass
        finally:
            pending_push_task = None

    async def handle_bot_message(msg: StoredMessage) -> None:
        nonlocal pending_push_task
        await ws_manager.broadcast({"type": "message", "data": msg.to_app_dict()})
        if ws_manager.foreground_count() == 0 and pusher.is_configured():
            grace = max(0.0, float(config.push.offline_grace_seconds))
            if grace <= 0:
                body = format_notification_body(
                    msg.plain_text,
                    msg.segments,
                    show_preview=config.push.notify_preview,
                )
                asyncio.create_task(
                    pusher.notify(title=config.onebot.bot_nickname, body=body)
                )
                return
            pending_push_msgs.append(msg)
            if pending_push_task is None or pending_push_task.done():
                pending_push_task = asyncio.create_task(_flush_pending_push(grace))

    async def handle_poke(event_data: dict[str, Any]) -> None:
        await ws_manager.broadcast({"type": "poke", "data": event_data})
        if ws_manager.foreground_count() == 0 and pusher.is_configured():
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

    def _client_key(request: Request | WebSocket) -> str:
        return ((request.client.host if request.client else "") or "unknown").strip() or "unknown"

    def _enforce_rate_limit(key: str) -> None:
        retry_after = auth_limiter.check_blocked(key)
        if retry_after > 0:
            raise HTTPException(
                status_code=429,
                detail="Too many failed authentication attempts",
                headers={"Retry-After": str(retry_after)},
            )

    def require_token(
        request: Request,
        authorization: str | None = Header(default=None),
        token: str | None = Query(default=None),
    ) -> str:
        key = _client_key(request)
        _enforce_rate_limit(key)
        candidate = _extract_bearer(authorization) or token
        if not _token_matches(config.auth.access_token, candidate):
            auth_limiter.record_failure(key)
            raise HTTPException(status_code=401, detail="Unauthorized")
        auth_limiter.reset(key)
        return candidate or ""

    def _avatar_url_for(role: str) -> str:
        stored = store.get_avatar_media(role)
        if stored is None:
            return ""
        return f"/api/v1/profile/avatar?role={role}&v={stored.media_id[:12]}"

    def _build_profile_payload() -> dict[str, Any]:
        saved = store.get_json_kv("profile_settings")
        quick_actions = (
            _sanitize_quick_actions(saved.get("quick_actions"))
            if isinstance(saved, dict) and "quick_actions" in saved
            else list(default_quick_actions)
        )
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
            "quick_actions": quick_actions,
            "gateway_mode": "self-hosted-python",
        }

    @app.get("/api/v1/health")
    async def health() -> dict[str, Any]:
        return {
            "ok": True,
            "onebot_connected": ob_bridge.connected,
        }

    @app.get("/cert")
    @app.get("/api/v1/tls-cert")
    async def download_tls_cert() -> FileResponse:
        certs_dir = Path(config.gateway.data_dir) / "certs"
        ca_file = certs_dir / "ca.crt"
        server_file = certs_dir / "server.crt"
        cert_file = ca_file if ca_file.is_file() else server_file
        if not cert_file.is_file():
            raise HTTPException(status_code=404, detail="TLS certificate not generated")
        return FileResponse(
            cert_file,
            media_type="application/x-x509-ca-cert",
            filename="YelingRootCA.crt" if cert_file == ca_file else "yeling-gateway.crt",
        )

    @app.post("/api/v1/health/report")
    @app.post("/api/v1/health/webhook")
    async def report_health(
        request: Request,
        _: str = Depends(require_token),
    ) -> dict[str, Any]:
        raw_any: Any = {}
        ctype = (request.headers.get("content-type") or "").lower()
        clen = request.headers.get("content-length")
        cenc = (request.headers.get("content-encoding") or "").lower()
        logger.info("Health webhook incoming ctype=%r len=%r enc=%r", ctype, clen, cenc)
        try:
            if "multipart/form-data" in ctype or "application/x-www-form-urlencoded" in ctype:
                form = await request.form()
                for val in form.values():
                    if hasattr(val, "read"):
                        blob = await val.read()
                        if blob[:2] == b"\x1f\x8b":
                            blob = gzip.decompress(blob)
                        try:
                            raw_any = json.loads(blob.decode("utf-8-sig"))
                            break
                        except Exception:  # noqa: BLE001
                            continue
                    elif isinstance(val, str) and val.strip().startswith(("{", "[")):
                        try:
                            raw_any = json.loads(val)
                            break
                        except Exception:  # noqa: BLE001
                            continue
                if not raw_any:
                    raw_any = {k: str(v) for k, v in form.items() if isinstance(v, str)}
            else:
                chunks: list[bytes] = []
                async for chunk in request.stream():
                    chunks.append(chunk)
                raw_bytes = b"".join(chunks)
                if raw_bytes:
                    if cenc == "gzip" or raw_bytes[:2] == b"\x1f\x8b":
                        raw_bytes = gzip.decompress(raw_bytes)
                    try:
                        raw_any = json.loads(raw_bytes.decode("utf-8-sig"))
                    except Exception as exc:  # noqa: BLE001
                        raise HTTPException(status_code=400, detail=f"Invalid JSON payload: {exc}") from exc
                else:
                    qp = {k: v for k, v in request.query_params.items() if k not in {"token", "room"}}
                    if qp:
                        raw_any = qp
        except ClientDisconnect:
            logger.warning("Health webhook client disconnected early (declared len=%r)", clen)
            raise HTTPException(status_code=499, detail="Client disconnected while uploading body")

        try:
            debug_snapshot = json.dumps(raw_any, ensure_ascii=False)[:65536]
            (Path(config.gateway.data_dir) / "last_health_webhook.json").write_text(
                debug_snapshot, encoding="utf-8"
            )
        except Exception:  # noqa: BLE001
            pass

        normalized_body = _extract_generic_health_payload(raw_any)
        try:
            payload = HealthReportRequest.model_validate(normalized_body)
        except ValidationError as exc:
            raise HTTPException(status_code=422, detail=exc.errors()) from exc

        if not any(
            getattr(payload, f) is not None
            for f in (
                "steps",
                "sleep_hours",
                "sleep_minutes",
                "sleep_seconds",
                "resting_bpm",
                "heart_bpm",
                "latest_bpm",
                "active_energy_kcal",
                "exercise_minutes",
                "distance_m",
                "stress",
                "blood_oxygen",
            )
        ):
            logger.info("Received empty/test health webhook ping without metric fields")
            return {"ok": True, "health": None, "test_ping": True}

        try:
            recorded_dt = _parse_local_datetime(payload.recorded_at)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=f"Invalid recorded_at: {exc}") from exc

        spo2_val: float | None = None
        if payload.blood_oxygen is not None:
            raw_spo2 = float(payload.blood_oxygen)
            if 0 < raw_spo2 <= 1.0:
                raw_spo2 *= 100.0
            spo2_val = round(raw_spo2, 1)

        incoming: dict[str, Any] = {
            "steps": int(round(payload.steps)) if payload.steps is not None else None,
            "sleep_hours": _normalize_sleep_hours(payload),
            "resting_bpm": round(payload.resting_bpm, 1) if payload.resting_bpm is not None else None,
            "heart_bpm": round(payload.heart_bpm, 1) if payload.heart_bpm is not None else None,
            "latest_bpm": round(payload.latest_bpm, 1) if payload.latest_bpm is not None else None,
            "active_energy_kcal": round(payload.active_energy_kcal, 1)
            if payload.active_energy_kcal is not None
            else None,
            "exercise_minutes": int(round(payload.exercise_minutes))
            if payload.exercise_minutes is not None
            else None,
            "distance_m": int(round(payload.distance_m)) if payload.distance_m is not None else None,
            "stress": int(round(payload.stress)) if payload.stress is not None else None,
            "blood_oxygen": spo2_val,
        }

        async with health_lock:
            existing_pair = _load_existing_health(health_file)
            merged: dict[str, Any] = {
                "recorded_at": recorded_dt.isoformat(timespec="seconds"),
                "date": recorded_dt.date().isoformat(),
                "source": (payload.source or "ios_shortcut").strip() or "ios_shortcut",
            }
            same_day_prev: dict[str, Any] = {}
            if existing_pair is not None:
                prev_data, prev_dt = existing_pair
                prev_local_date = (
                    prev_dt.astimezone(recorded_dt.tzinfo).date()
                    if recorded_dt.tzinfo is not None and prev_dt.tzinfo is not None
                    else prev_dt.date()
                )
                if prev_local_date == recorded_dt.date():
                    same_day_prev = prev_data

            for field_name in HEALTH_CARRY_OVER_FIELDS:
                val = incoming.get(field_name)
                if val is not None:
                    merged[field_name] = val
                elif same_day_prev.get(field_name) is not None:
                    merged[field_name] = same_day_prev[field_name]

            _write_json_atomic(health_file, merged)

            mirror_raw = (config.gateway.health_mirror_file or "").strip()
            if mirror_raw:
                mirror_path = Path(mirror_raw)
                try:
                    if mirror_path.parent.exists():
                        _write_json_atomic(mirror_path, merged)
                except Exception as exc:  # noqa: BLE001
                    logger.warning("Failed to mirror health report to %s: %s", mirror_path, exc)

        return {"ok": True, "health": merged}

    @app.get("/api/v1/health/report")
    async def get_health_report(_: str = Depends(require_token)) -> dict[str, Any]:
        loaded = _load_existing_health(health_file)
        if loaded is None:
            return {"ok": True, "health": None}
        return {"ok": True, "health": loaded[0]}

    @app.get("/api/v1/profile")
    async def profile(_: str = Depends(require_token)) -> dict[str, Any]:
        return _build_profile_payload()

    @app.put("/api/v1/profile")
    async def update_profile(
        request: Request,
        _: str = Depends(require_token),
    ) -> dict[str, Any]:
        try:
            body = await request.json()
        except Exception as exc:  # noqa: BLE001
            raise HTTPException(status_code=400, detail=f"Invalid JSON: {exc}") from exc
        if not isinstance(body, dict):
            raise HTTPException(status_code=400, detail="Body must be a JSON object")

        current_saved = store.get_json_kv("profile_settings")
        next_saved = dict(current_saved) if isinstance(current_saved, dict) else {}
        if isinstance(body.get("bot_name"), str) and body["bot_name"].strip():
            config.onebot.bot_nickname = body["bot_name"].strip()[:40]
            next_saved["bot_name"] = config.onebot.bot_nickname
        if isinstance(body.get("user_name"), str) and body["user_name"].strip():
            config.onebot.user_nickname = body["user_name"].strip()[:40]
            next_saved["user_name"] = config.onebot.user_nickname
        if "quick_actions" in body:
            next_saved["quick_actions"] = _sanitize_quick_actions(body["quick_actions"])

        store.set_json_kv("profile_settings", next_saved)
        payload = _build_profile_payload()
        await ws_manager.broadcast({"type": "profile_updated", "data": payload})
        return {"ok": True, **payload}

    @app.get("/api/v1/settings/push")
    async def get_push_settings(_: str = Depends(require_token)) -> dict[str, Any]:
        return {
            "ok": True,
            "push": {
                "bark_url": config.push.bark_url,
                "bark_sound": config.push.bark_sound,
                "bark_group": config.push.bark_group,
                "app_url_scheme": config.push.app_url_scheme,
                "ntfy_url": config.push.ntfy_url,
                "ntfy_topic": config.push.ntfy_topic,
                "webhook_url": config.push.webhook_url,
                "offline_grace_seconds": config.push.offline_grace_seconds,
                "notify_preview": config.push.notify_preview,
            },
            "push_configured": pusher.is_configured(),
        }

    @app.put("/api/v1/settings/push")
    async def update_push_settings(
        request: Request,
        _: str = Depends(require_token),
    ) -> dict[str, Any]:
        try:
            body = await request.json()
        except Exception as exc:  # noqa: BLE001
            raise HTTPException(status_code=400, detail=f"Invalid JSON: {exc}") from exc
        if not isinstance(body, dict):
            raise HTTPException(status_code=400, detail="Body must be a JSON object")

        for attr in ("bark_url", "bark_sound", "bark_group", "app_url_scheme", "ntfy_url", "ntfy_topic", "webhook_url"):
            if isinstance(body.get(attr), str):
                setattr(config.push, attr, body[attr].strip())
        if isinstance(body.get("offline_grace_seconds"), (int, float)):
            config.push.offline_grace_seconds = max(0.0, min(30.0, float(body["offline_grace_seconds"])))
        if isinstance(body.get("notify_preview"), bool):
            config.push.notify_preview = body["notify_preview"]

        saved_push_dict = {
            "bark_url": config.push.bark_url,
            "bark_sound": config.push.bark_sound,
            "bark_group": config.push.bark_group,
            "app_url_scheme": config.push.app_url_scheme,
            "ntfy_url": config.push.ntfy_url,
            "ntfy_topic": config.push.ntfy_topic,
            "webhook_url": config.push.webhook_url,
            "offline_grace_seconds": config.push.offline_grace_seconds,
            "notify_preview": config.push.notify_preview,
        }
        store.set_json_kv("push_settings", saved_push_dict)
        await ws_manager.broadcast({"type": "profile_updated", "data": _build_profile_payload()})
        return {"ok": True, "push": saved_push_dict, "push_configured": pusher.is_configured()}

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

    @app.get("/api/v1/stickers")
    async def list_stickers(_: str = Depends(require_token)) -> dict[str, Any]:
        return {"ok": True, "stickers": store.list_custom_stickers()}

    @app.post("/api/v1/stickers")
    async def upload_sticker(
        file: UploadFile = File(...),
        label: str = Query(default=""),
        _: str = Depends(require_token),
    ) -> dict[str, Any]:
        raw = await file.read()
        if not raw:
            raise HTTPException(status_code=400, detail="Empty upload")
        if len(raw) > MAX_UPLOAD_BYTES:
            raise HTTPException(status_code=413, detail="File exceeds 25MB limit")
        if not _looks_like_image(raw, file.content_type or ""):
            raise HTTPException(status_code=400, detail="Sticker must be an image file")
        stored = store.save_media_bytes(
            data=raw,
            kind="image",
            filename=file.filename or "sticker.png",
            mime_type=file.content_type or "",
        )
        items, added = store.add_custom_sticker(media=stored, label=label)
        await ws_manager.broadcast(
            {"type": "stickers_updated", "data": {"stickers": items}}
        )
        return {"ok": True, "sticker": added, "stickers": items}

    @app.delete("/api/v1/stickers/{sticker_id}")
    async def delete_sticker(
        sticker_id: str,
        _: str = Depends(require_token),
    ) -> dict[str, Any]:
        items, removed = store.delete_custom_sticker(sticker_id)
        if removed:
            await ws_manager.broadcast(
                {"type": "stickers_updated", "data": {"stickers": items}}
            )
        return {"ok": True, "removed": removed, "stickers": items}

    @app.patch("/api/v1/stickers/{sticker_id}")
    @app.put("/api/v1/stickers/{sticker_id}")
    async def rename_sticker(
        sticker_id: str,
        request: Request,
        _: str = Depends(require_token),
    ) -> dict[str, Any]:
        try:
            body = await request.json()
        except Exception as exc:  # noqa: BLE001
            raise HTTPException(status_code=400, detail=f"Invalid JSON: {exc}") from exc
        label = str(body.get("label") or "").strip() if isinstance(body, dict) else ""
        items, updated = store.rename_custom_sticker(sticker_id, label)
        if updated is None:
            raise HTTPException(status_code=404, detail="Sticker not found")
        await ws_manager.broadcast(
            {"type": "stickers_updated", "data": {"stickers": items}}
        )
        return {"ok": True, "updated": True, "sticker": updated, "stickers": items}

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
            return {"ok": False, "detail": "No Bark, ntfy, or Webhook destination configured"}
        res = await pusher.notify(
            title=config.onebot.bot_nickname,
            body=f"测试通知：{config.onebot.bot_nickname} 后台锁屏提醒已就绪",
        )
        return {"ok": True, "results": res}

    @app.post("/api/v1/messages/proactive_test")
    async def proactive_message_test(
        request: Request,
        _: str = Depends(require_token),
    ) -> dict[str, Any]:
        body: dict[str, Any] = {}
        try:
            raw = await request.body()
            if raw.strip():
                parsed = json.loads(raw.decode("utf-8"))
                if isinstance(parsed, dict):
                    body = parsed
        except Exception as exc:  # noqa: BLE001
            raise HTTPException(status_code=400, detail=f"Invalid JSON: {exc}") from exc

        text = str(body.get("text") or "").strip()[:300]
        if not text:
            text = f"嗨，{config.onebot.bot_nickname} 刚刚突然想到你了～ 这是一条主动消息推送测试 ✨"
        delay_seconds = max(0.0, min(30.0, float(body.get("delay_seconds") or 0)))
        force_push = body.get("force_push", True) is not False

        async def _deliver_proactive() -> tuple[StoredMessage, dict[str, Any] | None]:
            stored, _ = store.save_message(
                direction="bot",
                sender_uin=config.onebot.bot_uin,
                receiver_uin=config.onebot.user_uin,
                sender_name=config.onebot.bot_nickname,
                segments=[{"type": "text", "text": text}],
                plain_text=text,
            )
            await ws_manager.broadcast(
                {"type": "message", "data": stored.to_app_dict(), "proactive": True}
            )
            push_res: dict[str, Any] | None = None
            if pusher.is_configured() and (force_push or ws_manager.foreground_count() == 0):
                push_body = format_notification_body(
                    stored.plain_text,
                    stored.segments,
                    show_preview=config.push.notify_preview,
                )
                push_res = await pusher.notify(
                    title=config.onebot.bot_nickname,
                    body=push_body,
                )
            return stored, push_res

        if delay_seconds > 0:
            async def _delayed() -> None:
                await asyncio.sleep(delay_seconds)
                await _deliver_proactive()

            asyncio.create_task(_delayed())
            return {
                "ok": True,
                "scheduled": True,
                "delay_seconds": delay_seconds,
                "push_configured": pusher.is_configured(),
            }

        stored, push_res = await _deliver_proactive()
        return {
            "ok": True,
            "scheduled": False,
            "message": stored.to_app_dict(),
            "push_configured": pusher.is_configured(),
            "push_results": push_res,
        }

    @app.websocket("/ws")
    async def mobile_ws(websocket: WebSocket) -> None:
        key = _client_key(websocket)
        if auth_limiter.check_blocked(key) > 0:
            await websocket.close(code=4029, reason="Too many auth failures")
            return
        header_token = _extract_bearer(websocket.headers.get("authorization"))
        query_token = websocket.query_params.get("token")
        if not _token_matches(config.auth.access_token, header_token or query_token):
            auth_limiter.record_failure(key)
            await websocket.close(code=4001, reason="Unauthorized")
            return
        auth_limiter.reset(key)

        fg_param = (websocket.query_params.get("foreground") or "1").strip().lower()
        init_fg = fg_param not in {"0", "false", "no"}
        await ws_manager.connect(websocket, foreground=init_fg)
        if init_fg:
            _cancel_pending_push()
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
                ws_manager.mark_activity(websocket)
                msg_type = str(raw.get("type", "")).lower()
                if msg_type == "ping":
                    await websocket.send_json(
                        {"type": "pong", "ts": raw.get("ts")}
                    )
                elif msg_type == "presence":
                    fg = bool(raw.get("foreground", False))
                    ws_manager.set_foreground(websocket, fg)
                    if fg:
                        _cancel_pending_push()
                elif msg_type == "ack_read":
                    seq = int(raw.get("seq_id") or 0)
                    store.set_read_seq_id(seq)
                    _cancel_pending_push()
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
    async def debug_console(request: Request) -> HTMLResponse:
        if not config.gateway.allow_public_debug and not _is_loopback_request(request):
            raise HTTPException(status_code=404, detail="Not Found")
        html_file = STATIC_DIR / "debug.html"
        if not html_file.is_file():
            raise HTTPException(status_code=404, detail="Debug UI missing")
        return HTMLResponse(html_file.read_text(encoding="utf-8"))

    return app
