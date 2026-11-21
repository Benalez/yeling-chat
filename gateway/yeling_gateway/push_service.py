"""Offline push notification bridge for Bark (iOS) and ntfy (Android/iOS)."""

from __future__ import annotations

import logging
from typing import Any

import httpx

from .config import PushConfig

logger = logging.getLogger("yeling_gateway.push")


def format_notification_body(
    plain_text: str, segments: list[dict[str, Any]], *, show_preview: bool
) -> str:
    if not show_preview:
        return "发来了一条新消息"
    text = plain_text.strip()
    if text:
        return text[:120] + ("..." if len(text) > 120 else "")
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
    """Delivers wake-up alerts via Bark or ntfy when no mobile socket is connected."""

    def __init__(self, config: PushConfig) -> None:
        self.config = config

    def is_configured(self) -> bool:
        return bool(
            self.config.bark_url.strip()
            or (self.config.ntfy_url.strip() and self.config.ntfy_topic.strip())
        )

    async def notify(self, *, title: str, body: str) -> dict[str, Any]:
        results: dict[str, Any] = {}
        bark_base = self.config.bark_url.strip().rstrip("/")
        if bark_base:
            payload: dict[str, Any] = {
                "title": title,
                "body": body,
                "group": self.config.bark_group or "yeling",
                "sound": self.config.bark_sound or "minuet",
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

        ntfy_base = self.config.ntfy_url.strip().rstrip("/")
        ntfy_topic = self.config.ntfy_topic.strip().strip("/")
        if ntfy_base and ntfy_topic:
            target = f"{ntfy_base}/{ntfy_topic}"
            headers = {
                "Title": title.encode("utf-8").decode("latin-1", errors="ignore") or "Yeling",
                "Tags": "speech_balloon",
            }
            if self.config.app_url_scheme.strip():
                headers["Click"] = self.config.app_url_scheme.strip()
            try:
                async with httpx.AsyncClient(timeout=10.0) as client:
                    resp = await client.post(
                        target,
                        content=body.encode("utf-8"),
                        headers=headers,
                    )
                results["ntfy"] = {"ok": resp.is_success, "status": resp.status_code}
            except Exception as exc:  # noqa: BLE001
                logger.warning("ntfy push failed: %s", exc)
                results["ntfy"] = {"ok": False, "error": str(exc)}

        return results
