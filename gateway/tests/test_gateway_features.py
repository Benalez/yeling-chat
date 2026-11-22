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


def test_avatar_upload_get_delete_and_ws_broadcast(tmp_path: Path) -> None:
    app = create_app(_build_cfg(tmp_path))
    png_bytes = b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15c4"
    with TestClient(app) as client:
        headers = {"Authorization": "Bearer secret-test-token"}
        init_prof = client.get("/api/v1/profile", headers=headers).json()
        assert init_prof["bot_avatar_url"] == ""
        assert client.get("/api/v1/profile/avatar?role=bot", headers=headers).status_code == 404

        bad = client.post(
            "/api/v1/profile/avatar?role=bot",
            headers=headers,
            files={"file": ("not_img.txt", b"hello world", "text/plain")},
        )
        assert bad.status_code == 400

        with client.websocket_connect("/ws?token=secret-test-token") as ws:
            hello = ws.receive_json()
            assert hello["data"]["bot_avatar_url"] == ""

            up = client.post(
                "/api/v1/profile/avatar?role=bot",
                headers=headers,
                files={"file": ("yeling.png", png_bytes, "image/png")},
            )
            assert up.status_code == 200
            av_url = up.json()["bot_avatar_url"]
            assert av_url.startswith("/api/v1/profile/avatar?role=bot&v=")

            ev = ws.receive_json()
            assert ev["type"] == "profile_updated"
            assert ev["data"]["bot_avatar_url"] == av_url

            got = client.get(av_url, headers=headers)
            assert got.status_code == 200
            assert got.content == png_bytes

            deleted = client.delete("/api/v1/profile/avatar?role=bot", headers=headers)
            assert deleted.status_code == 200
            assert deleted.json()["bot_avatar_url"] == ""
            ev2 = ws.receive_json()
            assert ev2["type"] == "profile_updated"
            assert ev2["data"]["bot_avatar_url"] == ""


@pytest.mark.asyncio
async def test_forward_node_unpacking_and_file_name_preservation(tmp_path: Path) -> None:
    app = create_app(_build_cfg(tmp_path))
    with TestClient(app):
        stored_file = app.state.storage.save_media_bytes(
            data=b"hello pdf",
            kind="file",
            filename="schedule.pdf",
            mime_type="application/pdf",
        )
        ob_segs, raw_text = app.state.bridge._to_onebot_wire_segments(
            [{"type": "file", "media_id": stored_file.media_id}],
            resolve_media_base64=True,
        )
        assert ob_segs[0]["type"] == "file"
        assert ob_segs[0]["data"]["name"] == "schedule.pdf"
        assert "[file]" in raw_text

        res = await app.state.bridge.dispatch_action(
            "send_private_forward_msg",
            {
                "user_id": 200000001,
                "messages": [
                    {"type": "node", "data": {"content": [{"type": "text", "data": {"text": "第一段长消息"}}]}},
                    {"type": "node", "data": {"content": [{"type": "text", "data": {"text": "第二段长消息"}}]}},
                ],
            },
        )
        assert res["message_id"] > 0
        synced = app.state.storage.get_messages_after(0, 10)
        assert len(synced) == 1
        assert "第一段长消息" in synced[0].plain_text
        assert "第二段长消息" in synced[0].plain_text
