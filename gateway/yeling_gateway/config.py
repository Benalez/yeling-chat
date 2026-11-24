"""Configuration loader, validation, and pairing helper for Yeling Gateway."""

from __future__ import annotations

import base64
import json
import secrets
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any


def _validate_positive_uin(value: Any, field_name: str) -> int:
    text = str(value).strip()
    if not text.isascii() or not text.isdigit() or int(text) <= 0:
        raise ValueError(
            f"{field_name} must be a positive integer string/number (required by AstrBot aiocqhttp & private_companion), got {value!r}"
        )
    return int(text)


@dataclass
class GatewayServerConfig:
    host: str = "127.0.0.1"
    port: int = 8765
    tls_enabled: bool = True
    extra_sans: list[str] = field(default_factory=lambda: ["127.0.0.1", "localhost"])
    data_dir: str = "gateway_data"
    allow_public_debug: bool = False
    health_mirror_file: str = ""


@dataclass
class OneBotConfig:
    ws_url: str = "ws://127.0.0.1:6199/ws"
    ws_token: str = ""
    bot_uin: int = 100000001
    bot_nickname: str = "夜绫"
    user_uin: int = 200000001
    user_nickname: str = "主人"
    reconnect_min_seconds: float = 1.0
    reconnect_max_seconds: float = 30.0
    heartbeat_interval_seconds: float = 15.0


@dataclass
class AuthConfig:
    access_token: str = ""


@dataclass
class PushConfig:
    bark_url: str = ""
    bark_sound: str = "minuet"
    bark_group: str = "yeling"
    app_url_scheme: str = "yelingchat://open"
    ntfy_url: str = ""
    ntfy_topic: str = ""
    webhook_url: str = ""
    offline_grace_seconds: float = 1.5
    notify_preview: bool = True


@dataclass
class GatewayConfig:
    gateway: GatewayServerConfig = field(default_factory=GatewayServerConfig)
    onebot: OneBotConfig = field(default_factory=OneBotConfig)
    auth: AuthConfig = field(default_factory=AuthConfig)
    push: PushConfig = field(default_factory=PushConfig)

    def validate(self) -> None:
        self.onebot.bot_uin = _validate_positive_uin(
            self.onebot.bot_uin, "onebot.bot_uin"
        )
        self.onebot.user_uin = _validate_positive_uin(
            self.onebot.user_uin, "onebot.user_uin"
        )
        if self.onebot.bot_uin == self.onebot.user_uin:
            raise ValueError("onebot.bot_uin and onebot.user_uin must be different")
        if not (1 <= int(self.gateway.port) <= 65535):
            raise ValueError(f"gateway.port out of range: {self.gateway.port}")
        if not self.auth.access_token.strip():
            raise ValueError("auth.access_token must not be empty")

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)

    @classmethod
    def from_dict(cls, raw: dict[str, Any]) -> GatewayConfig:
        g_raw = raw.get("gateway") or {}
        o_raw = raw.get("onebot") or {}
        a_raw = raw.get("auth") or {}
        p_raw = raw.get("push") or {}
        cfg = cls(
            gateway=GatewayServerConfig(
                host=str(g_raw.get("host", "127.0.0.1")),
                port=int(g_raw.get("port", 8765)),
                tls_enabled=bool(g_raw.get("tls_enabled", True)),
                extra_sans=list(g_raw.get("extra_sans", ["127.0.0.1", "localhost"])),
                data_dir=str(g_raw.get("data_dir", "gateway_data")),
                allow_public_debug=bool(g_raw.get("allow_public_debug", False)),
                health_mirror_file=str(g_raw.get("health_mirror_file", "")),
            ),
            onebot=OneBotConfig(
                ws_url=str(o_raw.get("ws_url", "ws://127.0.0.1:6199/ws")),
                ws_token=str(o_raw.get("ws_token", "")),
                bot_uin=int(o_raw.get("bot_uin", 100000001)),
                bot_nickname=str(o_raw.get("bot_nickname", "夜绫")),
                user_uin=int(o_raw.get("user_uin", 200000001)),
                user_nickname=str(o_raw.get("user_nickname", "主人")),
                reconnect_min_seconds=float(o_raw.get("reconnect_min_seconds", 1.0)),
                reconnect_max_seconds=float(o_raw.get("reconnect_max_seconds", 30.0)),
                heartbeat_interval_seconds=float(
                    o_raw.get("heartbeat_interval_seconds", 15.0)
                ),
            ),
            auth=AuthConfig(
                access_token=str(a_raw.get("access_token", "")),
            ),
            push=PushConfig(
                bark_url=str(p_raw.get("bark_url", "")),
                bark_sound=str(p_raw.get("bark_sound", "minuet")),
                bark_group=str(p_raw.get("bark_group", "yeling")),
                app_url_scheme=str(p_raw.get("app_url_scheme", "yelingchat://open")),
                ntfy_url=str(p_raw.get("ntfy_url", "")),
                ntfy_topic=str(p_raw.get("ntfy_topic", "")),
                webhook_url=str(p_raw.get("webhook_url", "")),
                offline_grace_seconds=float(p_raw.get("offline_grace_seconds", 1.5)),
                notify_preview=bool(p_raw.get("notify_preview", True)),
            ),
        )
        return cfg


def load_or_create_config(config_path: str | Path) -> tuple[GatewayConfig, bool]:
    """Load config from disk or generate a secure default config on first run.

    Returns:
        (config, created_now)
    """
    path = Path(config_path)
    created = False
    if path.exists():
        raw = json.loads(path.read_text(encoding="utf-8-sig"))
        cfg = GatewayConfig.from_dict(raw)
        if not cfg.auth.access_token.strip():
            cfg.auth.access_token = secrets.token_urlsafe(32)
            path.write_text(
                json.dumps(cfg.to_dict(), ensure_ascii=False, indent=2),
                encoding="utf-8",
            )
    else:
        cfg = GatewayConfig()
        cfg.auth.access_token = secrets.token_urlsafe(32)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(
            json.dumps(cfg.to_dict(), ensure_ascii=False, indent=2),
            encoding="utf-8",
        )
        created = True

    cfg.validate()
    return cfg, created


def build_pairing_payload(
    cfg: GatewayConfig,
    *,
    public_host: str,
    public_port: int,
    tls_sha256: str = "",
) -> dict[str, Any]:
    """Build a compact pairing JSON & URI so the user or friends can import in 1 paste."""
    scheme = "https" if cfg.gateway.tls_enabled else "http"
    ws_scheme = "wss" if cfg.gateway.tls_enabled else "ws"
    compact = {
        "v": 1,
        "name": cfg.onebot.bot_nickname,
        "http": f"{scheme}://{public_host}:{public_port}",
        "ws": f"{ws_scheme}://{public_host}:{public_port}/ws",
        "token": cfg.auth.access_token,
        "pin": tls_sha256,
        "user_uin": str(cfg.onebot.user_uin),
        "bot_uin": str(cfg.onebot.bot_uin),
    }
    encoded = base64.urlsafe_b64encode(
        json.dumps(compact, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    ).decode("ascii")
    return {
        "json": compact,
        "uri": f"yeling://pair?d={encoded}",
        "astrchat_uri": f"astrchat://pair?d={encoded}",
    }
