"""Tests for typing indicator relay and pairing endpoint in Yeling Gateway."""

from __future__ import annotations

import asyncio
import base64
import json
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from yeling_gateway.app_api import create_app
from yeling_gateway.config import (
    AuthConfig,
    GatewayConfig,
    GatewayServerConfig,
    OneBotConfig,
    PushConfig,
)
from yeling_gateway.push_service import OfflinePushService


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


def test_health_report_normalization_merge_and_mirror(tmp_path: Path) -> None:
    mirror_dir = tmp_path / "icloud"
    mirror_dir.mkdir(parents=True, exist_ok=True)
    mirror_file = mirror_dir / "health.json"
    cfg = _build_cfg(tmp_path)
    cfg.gateway.health_mirror_file = str(mirror_file)
    app = create_app(cfg)
    headers = {"Authorization": "Bearer secret-test-token"}

    with TestClient(app) as client:
        empty = client.get("/api/v1/health/report", headers=headers)
        assert empty.status_code == 200
        assert empty.json()["health"] is None

        morning = client.post(
            "/api/v1/health/report",
            headers=headers,
            json={
                "recorded_at": "2026-11-22T08:30:00+08:00",
                "sleep_hours": 25920,
                "resting_bpm": 62.5,
                "steps": "",
            },
        )
        assert morning.status_code == 200
        m_health = morning.json()["health"]
        assert m_health["sleep_hours"] == 7.2
        assert m_health["resting_bpm"] == 62.5
        assert "steps" not in m_health
        assert mirror_file.is_file()

        afternoon = client.post(
            "/api/v1/health/report",
            headers=headers,
            json={
                "recorded_at": "2026-11-22T15:00:00+08:00",
                "steps": 5400,
                "latest_bpm": 104,
            },
        )
        assert afternoon.status_code == 200
        a_health = afternoon.json()["health"]
        assert a_health["steps"] == 5400
        assert a_health["latest_bpm"] == 104.0
        assert a_health["sleep_hours"] == 7.2
        assert a_health["resting_bpm"] == 62.5

        next_day = client.post(
            "/api/v1/health/report",
            headers=headers,
            json={
                "recorded_at": "2026-11-23T01:00:00+08:00",
                "latest_bpm": 68,
            },
        )
        assert next_day.status_code == 200
        n_health = next_day.json()["health"]
        assert n_health["latest_bpm"] == 68.0
        assert "sleep_hours" not in n_health
        assert "steps" not in n_health

        latest = client.get("/api/v1/health/report", headers=headers)
        assert latest.status_code == 200
        assert latest.json()["health"] == n_health

        localized = client.post(
            "/api/v1/health/report",
            headers=headers,
            json={
                "recorded_at": "2026年11月24日 20:05",
                "steps": "4,520 步",
                "latest_bpm": "88 次/分",
                "blood_oxygen": 0.98,
            },
        )
        assert localized.status_code == 200
        l_health = localized.json()["health"]
        assert l_health["steps"] == 4520
        assert l_health["latest_bpm"] == 88.0
        assert l_health["blood_oxygen"] == 98.0
        assert l_health["date"] == "2026-11-24"

        # Health Auto Export webhook format + public cert download endpoint
        hae = client.post(
            "/api/v1/health/webhook",
            headers=headers,
            json={
                "data": {
                    "metrics": [
                        {
                            "name": "step_count",
                            "units": "count",
                            "data": [
                                {"qty": 1200, "date": "2026-11-25 09:00:00 +0800"},
                                {"qty": 2400, "date": "2026-11-25 14:30:00 +0800"},
                            ],
                        },
                        {
                            "name": "resting_heart_rate",
                            "units": "count/min",
                            "data": [{"qty": 63, "date": "2026-11-25 08:00:00 +0800"}],
                        },
                        {
                            "name": "heart_rate",
                            "units": "count/min",
                            "data": [{"Avg": 81, "qty": 96, "date": "2026-11-25 14:32:00 +0800"}],
                        },
                        {
                            "name": "active_energy",
                            "units": "kJ",
                            "data": [{"qty": 418.4, "date": "2026-11-25 14:30:00 +0800"}],
                        },
                        {
                            "name": "sleep_analysis",
                            "units": "hr",
                            "data": [{"totalSleep": 6.5, "date": "2026-11-25 07:30:00 +0800"}],
                        },
                    ]
                }
            },
        )
        assert hae.status_code == 200
        h_data = hae.json()["health"]
        assert h_data["source"] == "health_auto_export"
        assert h_data["steps"] == 3600
        assert h_data["resting_bpm"] == 63.0
        assert h_data["latest_bpm"] == 96.0
        assert h_data["active_energy_kcal"] == 100.0
        assert h_data["sleep_hours"] == 6.5
        assert h_data["date"] == "2026-11-25"

        cert_dir = tmp_path / "data" / "certs"
        cert_dir.mkdir(parents=True, exist_ok=True)
        (cert_dir / "server.crt").write_text("-----BEGIN CERTIFICATE-----\nTEST\n-----END CERTIFICATE-----\n")
        cert_res = client.get("/cert")
        assert cert_res.status_code == 200
        assert b"BEGIN CERTIFICATE" in cert_res.content

        # Generic list / camelCase / empty ping payloads (e.g. Health Export Webhook)
        generic = client.post(
            "/api/v1/health/webhook?token=secret-test-token",
            json=[
                {
                    "date": "2026-11-26",
                    "stepCount": 6100,
                    "sleep": {"hours": 7.5},
                    "restingHeartRate": 61,
                    "heartRate": 79,
                    "bloodOxygen": 99,
                }
            ],
        )
        assert generic.status_code == 200
        g_data = generic.json()["health"]
        assert g_data["steps"] == 6100
        assert g_data["sleep_hours"] == 7.5
        assert g_data["resting_bpm"] == 61.0
        assert g_data["latest_bpm"] == 79.0
        assert g_data["blood_oxygen"] == 99.0

        ping_res = client.post("/api/v1/health/webhook?token=secret-test-token", json={"event": "ping"})
        assert ping_res.status_code == 200
        assert ping_res.json()["test_ping"] is True


def test_security_hardening_debug_health_ws_header_and_rate_limit(tmp_path: Path) -> None:
    cfg = _build_cfg(tmp_path)
    app = create_app(cfg)
    headers = {"Authorization": "Bearer secret-test-token"}

    with TestClient(app) as client:
        health_res = client.get("/api/v1/health")
        assert health_res.status_code == 200
        assert health_res.json() == {"ok": True, "onebot_connected": False}

        public_debug = client.get("/debug", headers={"Host": "frp-cup.com:56670"})
        assert public_debug.status_code == 404

        local_debug = client.get("/debug")
        assert local_debug.status_code == 200

        with client.websocket_connect("/ws", headers=headers) as ws:
            hello = ws.receive_json()
            assert hello["type"] == "hello"

        for _ in range(10):
            bad = client.get("/api/v1/profile", headers={"Authorization": "Bearer wrong-token"})
            assert bad.status_code == 401

        locked = client.get("/api/v1/profile", headers=headers)
        assert locked.status_code == 429
        assert int(locked.headers["Retry-After"]) >= 1

    pub_cfg = _build_cfg(tmp_path / "pub")
    pub_cfg.gateway.allow_public_debug = True
    pub_app = create_app(pub_cfg)
    with TestClient(pub_app) as pub_client:
        allowed_debug = pub_client.get("/debug", headers={"Host": "frp-cup.com:56670"})
        assert allowed_debug.status_code == 200


@pytest.mark.asyncio
async def test_custom_stickers_crud_ws_and_bot_meme_segments(tmp_path: Path) -> None:
    cfg = _build_cfg(tmp_path)
    app = create_app(cfg)
    headers = {"Authorization": "Bearer secret-test-token"}
    gif_bytes = b"GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff!\xf9\x04\x01\x00\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;"
    webp_bytes = b"RIFF\x1a\x00\x00\x00WEBPVP8 \x0e\x00\x00\x000\x01\x00\x9d\x01\x2a\x01\x00\x01\x00\x00\x00\x00\x00"

    with TestClient(app) as client:
        assert client.get("/api/v1/stickers", headers=headers).json()["stickers"] == []

        bad = client.post(
            "/api/v1/stickers",
            headers=headers,
            files={"file": ("note.txt", b"hello world", "text/plain")},
        )
        assert bad.status_code == 400

        with client.websocket_connect("/ws", headers=headers) as ws:
            _ = ws.receive_json()  # hello
            up = client.post(
                "/api/v1/stickers?label=%E5%BC%80%E5%BF%83",
                headers=headers,
                files={"file": ("happy.gif", gif_bytes, "image/gif")},
            )
            assert up.status_code == 200
            body = up.json()
            sticker = body["sticker"]
            assert sticker["label"] == "开心"
            assert sticker["mime_type"] == "image/gif"
            assert len(body["stickers"]) == 1

            ws_frame = ws.receive_json()
            assert ws_frame["type"] == "stickers_updated"
            assert len(ws_frame["data"]["stickers"]) == 1

            # Re-sending the same sticker as a chat message works directly via media_id
            sent = client.post(
                "/api/v1/messages/send",
                headers=headers,
                json={"segments": [{"type": "image", "media_id": sticker["media_id"]}]},
            )
            assert sent.status_code == 200
            msg_seg = sent.json()["message"]["segments"][0]
            assert msg_seg["type"] == "image"
            assert msg_seg["media_id"] == sticker["media_id"]
            assert ws.receive_json()["type"] == "message"

            # Deleting from sticker list keeps underlying chat media intact
            deleted = client.delete(f"/api/v1/stickers/{sticker['id']}", headers=headers)
            assert deleted.status_code == 200
            assert deleted.json()["removed"] is True
            assert deleted.json()["stickers"] == []
            ws_del = ws.receive_json()
            assert ws_del["type"] == "stickers_updated"
            assert ws_del["data"]["stickers"] == []

            media_res = client.get(msg_seg["url"], headers=headers)
            assert media_res.status_code == 200
            assert media_res.content == gif_bytes

        # Inbound bot WebP/GIF meme via OneBot action is stored & served cleanly
        ob_res = await app.state.bridge.dispatch_action(
            "send_private_msg",
            {
                "user_id": cfg.onebot.user_uin,
                "message": [
                    {"type": "text", "data": {"text": "给你一个表情"}},
                    {
                        "type": "image",
                        "data": {"file": "base64://" + base64.b64encode(webp_bytes).decode()},
                    },
                ],
            },
        )
        assert ob_res["message_id"] > 0
        sync_res = client.get("/api/v1/messages/sync?after_seq=0", headers=headers).json()
        bot_msgs = [m for m in sync_res["messages"] if m["direction"] == "bot"]
        assert bot_msgs
        img_seg = next(s for s in bot_msgs[-1]["segments"] if s["type"] == "image")
        assert img_seg["filename"].endswith(".webp")
        assert img_seg["mime_type"] == "image/webp"


class _FakePushService(OfflinePushService):
    def __init__(self, config: PushConfig) -> None:
        super().__init__(config)
        self.calls: list[tuple[str, str]] = []

    def is_configured(self) -> bool:
        return True

    async def notify(self, *, title: str, body: str) -> dict[str, object]:
        self.calls.append((title, body))
        return {"ok": True}


@pytest.mark.asyncio
async def test_ws_presence_background_triggers_coalesced_push(tmp_path: Path) -> None:
    cfg = _build_cfg(tmp_path)
    cfg.push = PushConfig(
        bark_url="https://api.day.app/testdevicekey",
        offline_grace_seconds=0.08,
        notify_preview=True,
    )
    fake_push = _FakePushService(cfg.push)
    app = create_app(cfg, push_service=fake_push)

    with TestClient(app) as client:
        with client.websocket_connect("/ws?token=secret-test-token") as ws:
            assert ws.receive_json()["type"] == "hello"

            # App reports background while socket still lingers before OS suspends it.
            ws.send_json({"type": "presence", "foreground": False})
            ws.send_json({"type": "ping", "ts": 1})
            assert ws.receive_json()["type"] == "pong"

            await app.state.bridge.dispatch_action(
                "send_private_msg",
                {
                    "user_id": cfg.onebot.user_uin,
                    "message": [{"type": "text", "data": {"text": "我在呢"}}],
                },
            )
            await app.state.bridge.dispatch_action(
                "send_private_msg",
                {
                    "user_id": cfg.onebot.user_uin,
                    "message": [{"type": "text", "data": {"text": "别急呀"}}],
                },
            )
            assert ws.receive_json()["type"] == "message"
            assert ws.receive_json()["type"] == "message"

            await asyncio.sleep(0.25)
            assert len(fake_push.calls) == 1
            assert fake_push.calls[0][0] == "夜绫"
            assert "我在呢" in fake_push.calls[0][1]
            assert "别急呀" in fake_push.calls[0][1]

            # Returning to foreground cancels/suppresses further push notifications.
            ws.send_json({"type": "presence", "foreground": True})
            ws.send_json({"type": "ping", "ts": 2})
            assert ws.receive_json()["type"] == "pong"

            await app.state.bridge.dispatch_action(
                "send_private_msg",
                {
                    "user_id": cfg.onebot.user_uin,
                    "message": [{"type": "text", "data": {"text": "看见啦"}}],
                },
            )
            assert ws.receive_json()["type"] == "message"
            await asyncio.sleep(0.18)
            assert len(fake_push.calls) == 1


def test_dynamic_profile_quick_actions_and_push_settings_api(tmp_path: Path) -> None:
    cfg = _build_cfg(tmp_path)
    app = create_app(cfg)
    headers = {"Authorization": "Bearer secret-test-token"}

    with TestClient(app) as client:
        upd = client.put(
            "/api/v1/profile",
            headers=headers,
            json={
                "bot_name": "星伴",
                "user_name": "旅人",
                "quick_actions": [{"id": "q1", "label": "天气", "command": "/weather"}],
            },
        )
        assert upd.status_code == 200
        body = upd.json()
        assert body["bot_name"] == "星伴"
        assert body["user_name"] == "旅人"
        assert body["quick_actions"] == [{"id": "q1", "label": "天气", "command": "/weather", "icon": "bolt"}]

        push_put = client.put(
            "/api/v1/settings/push",
            headers=headers,
            json={
                "bark_url": "https://api.day.app/DemoKey",
                "bark_sound": "calypso",
                "bark_group": "astrchat",
                "notify_preview": False,
            },
        )
        assert push_put.status_code == 200
        assert push_put.json()["push_configured"] is True

        push_get = client.get("/api/v1/settings/push", headers=headers)
        assert push_get.status_code == 200
        assert push_get.json()["push"]["bark_sound"] == "calypso"
        assert push_get.json()["push"]["notify_preview"] is False


def test_gif_sticker_rename_intent_priority_and_proactive_test(tmp_path: Path) -> None:
    cfg = _build_cfg(tmp_path)
    app = create_app(cfg)
    headers = {"Authorization": "Bearer secret-test-token"}
    gif_bytes = b"GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff!\xf9\x04\x01\x00\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;"

    with TestClient(app) as client:
        # Upload GIF sticker with stripped extension -> magic bytes still detect .gif / image/gif
        up = client.post(
            "/api/v1/stickers?label=初版",
            headers=headers,
            files={"file": ("picker_blob", gif_bytes, "application/octet-stream")},
        )
        assert up.status_code == 200
        sticker = up.json()["sticker"]
        assert sticker["mime_type"] == "image/gif"
        assert sticker["filename"].endswith(".gif")

        # Rename sticker via PATCH
        ren = client.patch(
            f"/api/v1/stickers/{sticker['id']}",
            headers=headers,
            json={"label": "摸摸头"},
        )
        assert ren.status_code == 200
        assert ren.json()["sticker"]["label"] == "摸摸头"

        # OneBot wire conversion prioritizes sticker text name for intent recognition
        ob_segs, raw = app.state.bridge._to_onebot_wire_segments(
            [
                {
                    "type": "image",
                    "media_id": sticker["media_id"],
                    "is_sticker": True,
                    "sticker_name": "摸摸头",
                }
            ]
        )
        assert ob_segs == [{"type": "text", "data": {"text": "[表情:摸摸头]"}}]
        assert raw == "[表情:摸摸头]"

        # Webhook push settings + immediate proactive_test endpoint
        wh_put = client.put(
            "/api/v1/settings/push",
            headers=headers,
            json={"webhook_url": "https://push.example.com/hook"},
        )
        assert wh_put.status_code == 200
        assert wh_put.json()["push_configured"] is True
        assert wh_put.json()["push"]["webhook_url"] == "https://push.example.com/hook"

        pro = client.post(
            "/api/v1/messages/proactive_test",
            headers=headers,
            json={"text": "嗨，主动消息测试来啦", "delay_seconds": 0, "force_push": False},
        )
        assert pro.status_code == 200
        pro_body = pro.json()
        assert pro_body["ok"] is True
        assert pro_body["message"]["plain_text"] == "嗨，主动消息测试来啦"
