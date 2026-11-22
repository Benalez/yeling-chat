"""End-to-end and contract tests for Yeling Chat Gateway."""

from __future__ import annotations

import asyncio
import base64
import json
import socket
import threading
import time
from pathlib import Path
from typing import Any

import pytest
import websockets
from fastapi.testclient import TestClient

from yeling_gateway.app_api import create_app
from yeling_gateway.config import (
    AuthConfig,
    GatewayConfig,
    GatewayServerConfig,
    OneBotConfig,
    PushConfig,
    build_pairing_payload,
    load_or_create_config,
)
from yeling_gateway.onebot_bridge import OneBotBridge
from yeling_gateway.push_service import OfflinePushService
from yeling_gateway.storage import GatewayStorage
from yeling_gateway.tls_utils import ensure_tls_certificate


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def _make_config(tmp_path: Path, ws_url: str = "ws://127.0.0.1:6199/ws") -> GatewayConfig:
    return GatewayConfig(
        gateway=GatewayServerConfig(
            host="127.0.0.1",
            port=8765,
            tls_enabled=True,
            data_dir=str(tmp_path / "data"),
        ),
        onebot=OneBotConfig(
            ws_url=ws_url,
            ws_token="ob_secret",
            bot_uin=100000001,
            bot_nickname="夜绫",
            user_uin=200000001,
            user_nickname="测试主人",
            reconnect_min_seconds=0.1,
            reconnect_max_seconds=0.5,
            heartbeat_interval_seconds=60.0,
        ),
        auth=AuthConfig(access_token="app_secret_token"),
        push=PushConfig(offline_grace_seconds=0.0),
    )


class _MockAstrBotServer:
    """Runs a mock AstrBot aiocqhttp reverse-WS server in a background thread."""

    def __init__(self, port: int) -> None:
        self.port = port
        self.received_headers: dict[str, str] = {}
        self.received_events: list[dict[str, Any]] = []
        self._ready = threading.Event()
        self._stop_loop: asyncio.Event | None = None
        self._loop: asyncio.AbstractEventLoop | None = None
        self._thread = threading.Thread(target=self._run, daemon=True)

    def _run(self) -> None:
        asyncio.run(self._serve())

    async def _serve(self) -> None:
        self._loop = asyncio.get_running_loop()
        self._stop_loop = asyncio.Event()

        async def handler(websocket: Any) -> None:
            self.received_headers.update(
                {k.lower(): v for k, v in websocket.request.headers.items()}
            )
            async for raw in websocket:
                data = json.loads(raw)
                if data.get("post_type") == "message":
                    self.received_events.append(data)
                    img_b64 = base64.b64encode(b"\x89PNG\r\n\x1a\nmock").decode("ascii")
                    await websocket.send(
                        json.dumps(
                            {
                                "action": "send_private_msg",
                                "params": {
                                    "user_id": 200000001,
                                    "message": [
                                        {
                                            "type": "reply",
                                            "data": {"id": str(data["message_id"])},
                                        },
                                        {"type": "text", "data": {"text": "收到啦~"}},
                                        {
                                            "type": "image",
                                            "data": {"file": f"base64://{img_b64}"},
                                        },
                                    ],
                                },
                                "echo": {"seq": len(self.received_events)},
                            }
                        )
                    )

        server = await websockets.serve(handler, "127.0.0.1", self.port)
        self._ready.set()
        try:
            await self._stop_loop.wait()
        finally:
            server.close()
            await server.wait_closed()

    def start(self) -> None:
        self._thread.start()
        assert self._ready.wait(timeout=5.0)

    def stop(self) -> None:
        if self._loop and self._stop_loop:
            self._loop.call_soon_threadsafe(self._stop_loop.set)
        self._thread.join(timeout=5.0)


def test_config_creation_and_pairing(tmp_path: Path) -> None:
    cfg_file = tmp_path / "gateway_config.json"
    cfg, created = load_or_create_config(cfg_file)
    assert created is True
    assert len(cfg.auth.access_token) >= 32
    assert cfg.onebot.bot_uin > 0 and cfg.onebot.user_uin > 0

    cfg2, created2 = load_or_create_config(cfg_file)
    assert created2 is False
    assert cfg2.auth.access_token == cfg.auth.access_token

    pairing = build_pairing_payload(
        cfg, public_host="hk.example.com", public_port=23456, tls_sha256="ABCDEF"
    )
    assert pairing["uri"].startswith("yeling://pair?d=")
    assert pairing["json"]["ws"] == "wss://hk.example.com:23456/ws"


def test_tls_certificate_generation_and_stability(tmp_path: Path) -> None:
    from cryptography import x509
    from cryptography.x509.oid import ExtendedKeyUsageOID

    cert1, key1, fp1 = ensure_tls_certificate(tmp_path / "certs", ["100.64.0.1"])
    cert2, key2, fp2 = ensure_tls_certificate(tmp_path / "certs", ["100.64.0.1"])
    assert cert1.is_file() and key1.is_file()
    assert (tmp_path / "certs" / "ca.crt").is_file()
    assert len(fp1) == 64
    assert fp1 == fp2
    leaf = x509.load_pem_x509_certificate(cert1.read_bytes())
    assert (leaf.not_valid_after_utc - leaf.not_valid_before_utc).days <= 825
    eku = leaf.extensions.get_extension_for_class(x509.ExtendedKeyUsage).value
    assert ExtendedKeyUsageOID.SERVER_AUTH in eku


def test_storage_idempotency_and_incremental_sync(tmp_path: Path) -> None:
    store = GatewayStorage(tmp_path / "data")
    try:
        m1, c1 = store.save_message(
            direction="user",
            sender_uin=200000001,
            receiver_uin=100000001,
            sender_name="测试主人",
            segments=[{"type": "text", "text": "早安"}],
            plain_text="早安",
            client_msg_id="cid-1",
        )
        m1_dup, c1_dup = store.save_message(
            direction="user",
            sender_uin=200000001,
            receiver_uin=100000001,
            sender_name="测试主人",
            segments=[{"type": "text", "text": "早安"}],
            plain_text="早安",
            client_msg_id="cid-1",
        )
        assert c1 is True
        assert c1_dup is False
        assert m1.seq_id == m1_dup.seq_id
        assert m1.onebot_msg_id == m1_dup.onebot_msg_id

        m2, _ = store.save_message(
            direction="bot",
            sender_uin=100000001,
            receiver_uin=200000001,
            sender_name="夜绫",
            segments=[{"type": "text", "text": "早呀"}],
            plain_text="早呀",
        )
        synced = store.get_messages_after(after_seq=m1.seq_id)
        assert [m.seq_id for m in synced] == [m2.seq_id]
        assert store.get_message_by_onebot_id(m1.onebot_msg_id) == m1
    finally:
        store.close()


@pytest.mark.asyncio
async def test_onebot_history_and_quote_contract(tmp_path: Path) -> None:
    cfg = _make_config(tmp_path)
    store = GatewayStorage(cfg.gateway.data_dir)
    try:
        bridge = OneBotBridge(cfg.onebot, store)
        png_bytes = b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR"
        media = store.save_media_bytes(data=png_bytes, kind="image", filename="a.png")
        user_msg, _ = await bridge.send_user_message(
            segments=[
                {"type": "text", "text": "看这张图"},
                {"type": "image", "media_id": media.media_id},
            ]
        )

        # Matches astrbot_plugin_private_companion quotes.py invariants
        history = await bridge.dispatch_action(
            "get_friend_msg_history",
            {
                "user_id": cfg.onebot.user_uin,
                "message_seq": user_msg.onebot_msg_id,
                "count": 1,
                "reverse_order": False,
                "parse_mult_msg": True,
            },
        )
        assert isinstance(history, dict)
        records = history["messages"]
        assert len(records) == 1
        rec = records[0]
        assert rec["message_type"] == "private"
        assert rec["sub_type"] == "friend"
        assert rec["group_id"] is None
        assert int(rec["self_id"]) == cfg.onebot.bot_uin
        assert int(rec["message_id"]) == user_msg.onebot_msg_id
        assert int(rec["sender"]["user_id"]) == cfg.onebot.user_uin
        assert any(
            s["type"] == "image" and s["data"]["file"].startswith("base64://")
            for s in rec["message"]
        )

        single = await bridge.dispatch_action(
            "get_msg", {"message_id": user_msg.onebot_msg_id}
        )
        assert single["message_id"] == user_msg.onebot_msg_id
    finally:
        store.close()


def test_mock_astrbot_rest_and_websocket_roundtrip(tmp_path: Path) -> None:
    port = _free_port()
    mock_server = _MockAstrBotServer(port)
    mock_server.start()
    push_calls: list[tuple[str, str]] = []

    class FakePusher(OfflinePushService):
        def is_configured(self) -> bool:
            return True

        async def notify(self, *, title: str, body: str) -> dict[str, Any]:
            push_calls.append((title, body))
            return {"bark": {"ok": True}}

    try:
        cfg = _make_config(tmp_path, ws_url=f"ws://127.0.0.1:{port}/ws")
        store = GatewayStorage(cfg.gateway.data_dir)
        app = create_app(cfg, storage=store, push_service=FakePusher(cfg.push))

        with TestClient(app) as client:
            deadline = time.time() + 3.0
            while not app.state.bridge.connected and time.time() < deadline:
                time.sleep(0.05)
            assert app.state.bridge.connected
            assert mock_server.received_headers.get("x-self-id") == "100000001"
            assert mock_server.received_headers.get("x-client-role") == "Universal"
            assert mock_server.received_headers.get("authorization") == "Bearer ob_secret"

            headers = {"Authorization": "Bearer app_secret_token"}
            assert client.get("/api/v1/profile").status_code == 401
            assert client.get("/api/v1/profile", headers=headers).status_code == 200

            # 1) REST send with no mobile WS connected -> triggers offline push
            up = client.post(
                "/api/v1/media/upload?kind=image",
                headers=headers,
                files={"file": ("hello.png", b"\x89PNG\r\n\x1a\n123", "image/png")},
            )
            assert up.status_code == 200
            media_id = up.json()["media"]["media_id"]

            send_res = client.post(
                "/api/v1/messages/send",
                headers=headers,
                json={
                    "segments": [
                        {"type": "text", "text": "夜绫你在吗"},
                        {"type": "image", "media_id": media_id},
                    ],
                    "client_msg_id": "cli-99",
                },
            )
            assert send_res.status_code == 200
            assert send_res.json()["delivered_to_astrbot"] is True

            for _ in range(40):
                sync_res = client.get(
                    "/api/v1/messages/sync?after_seq=0", headers=headers
                ).json()
                if len(sync_res["messages"]) >= 2:
                    break
                time.sleep(0.05)

            assert len(sync_res["messages"]) == 2
            bot_msg = sync_res["messages"][1]
            assert bot_msg["direction"] == "bot"
            assert bot_msg["plain_text"] == "收到啦~"
            bot_img_seg = [s for s in bot_msg["segments"] if s["type"] == "image"][0]
            dl = client.get(bot_img_seg["url"], headers=headers)
            assert dl.status_code == 200
            assert dl.content.startswith(b"\x89PNG")
            time.sleep(0.1)
            assert push_calls == [("夜绫", "收到啦~")]

            # 2) Mobile WebSocket real-time session: hello -> ping/pong -> send -> ack -> reply
            with client.websocket_connect("/ws?token=app_secret_token") as ws:
                hello = ws.receive_json()
                assert hello["type"] == "hello"
                assert hello["data"]["onebot_connected"] is True

                ws.send_json({"type": "ping", "ts": 1234})
                pong = ws.receive_json()
                assert pong == {"type": "pong", "ts": 1234}

                ws.send_json(
                    {
                        "type": "send_message",
                        "text": "WS实时消息",
                        "client_msg_id": "ws-1",
                    }
                )
                frames = [ws.receive_json(), ws.receive_json(), ws.receive_json()]
                types = {f["type"] for f in frames}
                assert "ack" in types
                assert "message" in types
                bot_frames = [
                    f for f in frames if f["type"] == "message" and f["data"]["direction"] == "bot"
                ]
                assert len(bot_frames) == 1
                assert bot_frames[0]["data"]["plain_text"] == "收到啦~"

                ws.send_json({"type": "ack_read", "seq_id": bot_frames[0]["data"]["seq_id"]})
            # Ensure push did NOT fire again while mobile WS was connected
            assert len(push_calls) == 1
    finally:
        mock_server.stop()
