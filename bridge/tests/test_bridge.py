"""End-to-end tests for the AstrBot <-> Cloudflare Home Bridge."""

from __future__ import annotations

import asyncio
import base64
import json
import socket
import sys
from pathlib import Path
from typing import Any

import pytest
import websockets

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from astrbot_bridge import (  # noqa: E402
    AstrBotCloudflareBridge,
    BridgeConfig,
    _guess_audio_ext,
    extract_meaningful_sticker_name,
)


def test_extract_meaningful_sticker_name_filters_generic_names() -> None:
    assert extract_meaningful_sticker_name({"sticker_name": "委屈哭哭"}) == "委屈哭哭"
    assert extract_meaningful_sticker_name({"summary": "[抱抱]"}) == "抱抱"
    assert extract_meaningful_sticker_name({"is_sticker": True, "filename": "摸摸头.gif"}) == "摸摸头"
    assert extract_meaningful_sticker_name({"is_sticker": True, "filename": "IMG_20261125_012345.jpg"}) == ""
    assert extract_meaningful_sticker_name({"is_sticker": True, "filename": "9f8e7d6c5b4a3210.gif"}) == ""


@pytest.mark.asyncio
async def test_app_segments_to_onebot_prefers_sticker_name_for_intent() -> None:
    cfg = BridgeConfig(
        cloud_base_url="http://127.0.0.1:8787",
        cloud_token="tok-test",
    )
    bridge = AstrBotCloudflareBridge(cfg)
    try:
        segs, raw = await bridge._app_segments_to_onebot(
            [
                {
                    "type": "image",
                    "media_id": "m_gif_1",
                    "filename": "委屈哭哭.gif",
                    "is_sticker": True,
                    "sticker_name": "委屈哭哭",
                },
                {"type": "face", "id": "179", "name": "doge"},
            ]
        )
        assert segs == [
            {"type": "text", "data": {"text": "[表情:委屈哭哭]"}},
            {"type": "text", "data": {"text": "[表情:doge]"}},
        ]
        assert raw == "[表情:委屈哭哭][表情:doge]"
    finally:
        await bridge.stop()


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def test_guess_audio_ext_detects_m4a_and_wav() -> None:
    assert _guess_audio_ext(b"RIFF\x00\x00\x00\x00WAVEfmt ") == ".wav"
    assert _guess_audio_ext(b"\x00\x00\x00\x18ftypM4A ") == ".m4a"
    assert _guess_audio_ext(b"OggS\x00\x02") == ".ogg"


@pytest.mark.asyncio
async def test_bridge_relays_messages_local_files_and_health_sync(tmp_path: Path) -> None:
    ob_port = _free_port()
    cf_port = _free_port()
    health_out = tmp_path / "health.json"
    local_sticker = tmp_path / "meme.png"
    png_bytes = b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR"
    local_sticker.write_bytes(png_bytes)

    ob_received: list[dict[str, Any]] = []
    cf_received: list[dict[str, Any]] = []
    uploaded_media: dict[str, bytes] = {}
    bridge_cf_ws_ref: list[Any] = []

    # 1. Mock local AstrBot OneBot Reverse-WS server
    async def ob_handler(ws: Any) -> None:
        async for raw in ws:
            ev = json.loads(raw)
            if ev.get("post_type") == "message":
                ob_received.append(ev)
                await ws.send(
                    json.dumps(
                        {
                            "action": "send_private_msg",
                            "params": {
                                "user_id": 200000001,
                                "message": [
                                    {"type": "text", "data": {"text": "收到贴纸！"}},
                                    {"type": "image", "data": {"file": local_sticker.as_uri()}},
                                ],
                            },
                            "echo": "e1",
                        }
                    )
                )

    # 2. Mock Cloudflare Worker Bridge WS
    async def cf_handler(ws: Any) -> None:
        bridge_cf_ws_ref.append(ws)
        await ws.send(
            json.dumps(
                {
                    "type": "bridge_welcome",
                    "data": {
                        "profile": {
                            "bot_name": "星伴",
                            "user_name": "小明",
                            "bot_uin": "100000001",
                            "user_uin": "200000001",
                        },
                        "latest_health": {
                            "recorded_at": "2026-11-24T22:00:00+08:00",
                            "date": "2026-11-24",
                            "source": "ios_shortcut",
                            "steps": 6666,
                        },
                        "pending_user_messages": [],
                    },
                }
            )
        )
        async for raw in ws:
            frame = json.loads(raw)
            cf_received.append(frame)
            if frame.get("type") == "bridge_bot_message":
                await ws.send(
                    json.dumps(
                        {
                            "type": "bridge_ack",
                            "req_id": frame.get("req_id"),
                            "data": {"seq_id": 2, "onebot_msg_id": 100002},
                        }
                    )
                )

    ob_server = await websockets.serve(ob_handler, "127.0.0.1", ob_port)
    cf_server = await websockets.serve(cf_handler, "127.0.0.1", cf_port)

    cfg = BridgeConfig(
        cloud_base_url=f"http://127.0.0.1:{cf_port}",
        cloud_token="tok-test",
        onebot_ws_url=f"ws://127.0.0.1:{ob_port}/ws",
        health_output_file=str(health_out),
        reconnect_min_seconds=0.1,
        reconnect_max_seconds=0.5,
    )
    bridge = AstrBotCloudflareBridge(cfg)

    async def fake_upload(raw_bytes: bytes, *, kind: str, filename: str, mime: str) -> dict[str, Any]:
        uploaded_media["last"] = raw_bytes
        return {
            "media_id": "m_local_1",
            "kind": kind,
            "filename": filename,
            "mime_type": mime or "image/png",
            "size_bytes": len(raw_bytes),
            "url": "/api/v1/media/m_local_1",
        }

    bridge._upload_media_to_cloud = fake_upload  # type: ignore[method-assign]

    task = asyncio.create_task(bridge.start())
    try:
        for _ in range(50):
            if bridge.onebot_connected and bridge.cloud_connected and bridge_cf_ws_ref:
                break
            await asyncio.sleep(0.05)
        assert bridge.onebot_connected and bridge.cloud_connected

        # Verify bridge_welcome synced profile & health.json
        for _ in range(30):
            if health_out.is_file():
                break
            await asyncio.sleep(0.05)
        assert health_out.is_file()
        assert json.loads(health_out.read_text(encoding="utf-8"))["steps"] == 6666
        assert bridge.config.bot_nickname == "星伴"

        # Send a user message from Cloudflare -> Bridge -> AstrBot -> bot reply with local file -> Cloudflare
        await bridge_cf_ws_ref[0].send(
            json.dumps(
                {
                    "type": "bridge_user_message",
                    "data": {
                        "seq_id": 1,
                        "onebot_msg_id": 100001,
                        "direction": "user",
                        "sender_uin": "200000001",
                        "receiver_uin": "100000001",
                        "sender_name": "小明",
                        "segments": [{"type": "text", "text": "你好"}],
                        "plain_text": "你好",
                        "created_at": 1795232000,
                    },
                }
            )
        )

        for _ in range(50):
            if any(f.get("type") == "bridge_bot_message" for f in cf_received):
                break
            await asyncio.sleep(0.05)

        assert len(ob_received) == 1
        assert ob_received[0]["raw_message"] == "你好"
        assert uploaded_media["last"] == png_bytes
        bot_frames = [f for f in cf_received if f.get("type") == "bridge_bot_message"]
        assert len(bot_frames) == 1
        assert bot_frames[0]["plain_text"] == "收到贴纸！"
        assert any(s.get("media_id") == "m_local_1" for s in bot_frames[0]["segments"])
    finally:
        await bridge.stop()
        task.cancel()
        try:
            await task
        except asyncio.CancelledError:
            pass
        ob_server.close()
        await ob_server.wait_closed()
        cf_server.close()
        await cf_server.wait_closed()
