"""Offline push notification bridge for Bark (iOS), ntfy (Android/iOS/Desktop), and universal Webhooks."""

from __future__ import annotations

import logging
from typing import Any
from urllib.parse import urlparse

import httpx

from .config import PushConfig

logger = logging.getLogger("yeling_gateway.push")


def normalize_bark_url(raw: str) -> str:
    trimmed = raw.strip()
    if not trimmed:
        return ""
    parsed = urlparse(trimmed)
    if parsed.scheme and parsed.netloc:
        segments = [seg for seg in parsed.path.split("/") if seg]
        if (parsed.hostname or "").lower() == "api.day.app" and len(segments) > 1:
            return f"{parsed.scheme}://{parsed.netloc}/{segments[0]}"
    return trimmed.rstrip("/")


def format_notification_body(
    plain_text: str, segments: list[dict[str, Any]], *, show_preview: bool
) -> str:
    if not show_preview:
        return "发来了一条新消息"
    text = plain_text.strip()
    if text:
        return text[:120] + ("..." if len(text) > 120 else "")
    for seg in segments:
        s_name = str(seg.get("sticker_name") or seg.get("summary") or "").strip().strip("[]")
        if s_name:
            return f"[表情:{s_name}]"
    kinds = [str(seg.get("type", "")) for seg in segments]
    if "image" in kinds:
        return "[图片]"
    if "record" in kinds:
        return "[语音]"
    if "face" in kinds:
        return "[表情]"
    if "poke" in kinds:
        return "戳了戳你"
    return "发来了一条新消息"


class OfflinePushService:
    """Delivers wake-up alerts via Bark, ntfy (UTF-8 JSON), or universal Webhook."""

    def __init__(self, config: PushConfig) -> None:
        self.config = config

    def is_configured(self) -> bool:
        return bool(
            self.config.bark_url.strip()
            or (self.config.ntfy_url.strip() and self.config.ntfy_topic.strip())
            or self.config.webhook_url.strip()
        )

    async def notify(self, *, title: str, body: str) -> dict[str, Any]:
        results: dict[str, Any] = {}
        bark_base = normalize_bark_url(self.config.bark_url)
        if bark_base:
            payload: dict[str, Any] = {
                "title": title,
                "body": body,
                "group": self.config.bark_group or "astrchat",
                "sound": self.config.bark_sound or "minuet",
                "level": "timeSensitive",
                "isArchive": 1,
            }
            if self.config.app_url_scheme.strip():
                payload["url"] = self.config.app_url_scheme.strip()
            try:
                async with httpx.AsyncClient(timeout=10.0) as client:
                    resp = await client.post(bark_base, json=payload)
                results["bark"] = {"ok": resp.is_success, "status": resp.status_code}
            except Exception as exc:  # noqa: BLE001
                logger.warning("Bark push failed: %s", exc)
                results["bark"] = {"ok": False, "error": str(exc)}

        # Use ntfy JSON publish API so UTF-8 Chinese titles & emojis render cleanly across Android/iOS/Desktop.
        ntfy_base = self.config.ntfy_url.strip().rstrip("/")
        ntfy_topic = self.config.ntfy_topic.strip().strip("/")
        if ntfy_base and ntfy_topic:
            ntfy_payload: dict[str, Any] = {
                "topic": ntfy_topic,
                "title": title or "AstrChat",
                "message": body,
                "tags": ["speech_balloon"],
            }
            if self.config.app_url_scheme.strip():
                ntfy_payload["click"] = self.config.app_url_scheme.strip()
            try:
                async with httpx.AsyncClient(timeout=10.0) as client:
                    resp = await client.post(ntfy_base, json=ntfy_payload)
                results["ntfy"] = {"ok": resp.is_success, "status": resp.status_code}
            except Exception as exc:  # noqa: BLE001
                logger.warning("ntfy push failed: %s", exc)
                results["ntfy"] = {"ok": False, "error": str(exc)}

        webhook_url = self.config.webhook_url.strip()
        if webhook_url:
            wh_payload: dict[str, Any] = {
                "title": title or "AstrChat",
                "body": body,
                "message": body,
                "text": f"{title or 'AstrChat'}: {body}",
                "desp": body,
                "app": "AstrChat",
                "url": self.config.app_url_scheme.strip() or "astrchat://open",
            }
            try:
                async with httpx.AsyncClient(timeout=10.0) as client:
                    resp = await client.post(webhook_url, json=wh_payload)
                results["webhook"] = {"ok": resp.is_success, "status": resp.status_code}
            except Exception as exc:  # noqa: BLE001
                logger.warning("Webhook push failed: %s", exc)
                results["webhook"] = {"ok": False, "error": str(exc)}

        return results
