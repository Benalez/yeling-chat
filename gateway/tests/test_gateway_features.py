"""Tests for typing indicator relay and pairing endpoint in Yeling Gateway."""

from __future__ import annotations

import asyncio
import base64
import json
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from yeling_gateway.app_api import create_app
from yeling_gateway.config import AuthConfig, GatewayConfig, GatewayServerConfig, OneBotConfig


def _build_cfg(tmp_path: Path) -> GatewayConfig:
    return GatewayConfig(
        gateway=GatewayServerConfig(host="127.0.0.1", port=8765, tls_enabled=False, data_dir=str(tmp_path / "data")),
        onebot=OneBotConfig(bot_uin=100000001, bot_nickname="夜绫", user_uin=200000001, user_nickname="主人"),
        auth=AuthConfig(access_token="secret-test-token"),
    )


def test_pairing_endpoint_uses_public_override(tmp_path: Path) -> None:
    app = create_app(
        _build_cfg(tmp_path),
        tls_sha256="AA:BB:CC",
        public_host="hk.natfrp.cloud",
        public_port=23456,
    )
    with TestClient(app) as client:
        unauth = client.get("/api/v1/pairing")
        assert unauth.status_code == 401

        res = client.get(
            "/api/v1/pairing",
            headers={"Authorization": "Bearer secret-test-token"},
        )
        assert res.status_code == 200
        body = res.json()
        assert body["json"]["http"] == "http://hk.natfrp.cloud:23456"
        assert body["json"]["ws"] == "ws://hk.natfrp.cloud:23456/ws"
        assert body["json"]["pin"] == "AA:BB:CC"
        assert body["uri"].startswith("yeling://pair?d=")
        encoded = body["uri"].split("d=", 1)[1]
        decoded = json.loads(base64.urlsafe_b64decode(encoded.encode("ascii")).decode("utf-8"))
        assert decoded["token"] == "secret-test-token"


@pytest.mark.asyncio
async def test_set_input_status_broadcasts_typing(tmp_path: Path) -> None:
    app = create_app(_build_cfg(tmp_path))
    with TestClient(app) as client:
        with client.websocket_connect("/ws?token=secret-test-token") as ws:
            hello = ws.receive_json()
            assert hello["type"] == "hello"
            await app.state.bridge.dispatch_action(
                "set_input_status",
                {"self_id": "100000001", "user_id": 200000001, "event_type": 1},
            )
            frame = ws.receive_json()
            assert frame["type"] == "typing"
            assert frame["data"]["typing"] is True
            assert frame["data"]["ttl_seconds"] == 6
