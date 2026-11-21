"""Safely configure a stopped AstrBot instance to connect to Yeling Gateway.

Usage (STOP AstrBot in AstrBot Launcher first!):
  python patch_live_astrbot.py --dry-run
  python patch_live_astrbot.py --apply
"""

from __future__ import annotations

import argparse
import json
import shutil
import time
from pathlib import Path

DEFAULT_INSTANCE = Path(r"C:\srb\instances\cca7d4c0-8d61-444b-b755-203f8460bea6")
DEFAULT_GATEWAY_CFG = Path(__file__).resolve().parent / "gateway_config.json"


def _backup(path: Path, stamp: str) -> Path:
    bak = path.with_name(f"{path.name}.bak-{stamp}")
    shutil.copy2(path, bak)
    return bak


def _load_json(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8-sig"))


def _save_json(path: Path, data: dict) -> None:
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")


def _append_owner_csv(raw: str, new_id: str) -> str:
    parts = [p.strip() for p in str(raw or "").replace("，", ",").split(",") if p.strip()]
    if new_id not in parts:
        parts.append(new_id)
    return ",".join(parts)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--instance", default=str(DEFAULT_INSTANCE))
    parser.add_argument("--gateway-config", default=str(DEFAULT_GATEWAY_CFG))
    parser.add_argument("--platform-id", default="yeling_app")
    parser.add_argument("--apply", action="store_true", help="Write changes (default is dry-run)")
    args = parser.parse_args()

    inst = Path(args.instance)
    data_dir = inst / "core" / "data"
    if not data_dir.is_dir():
        raise SystemExit(f"AstrBot data directory not found: {data_dir}")

    gw = _load_json(Path(args.gateway_config))
    ws_token = gw["onebot"]["ws_token"]
    user_uin = str(gw["onebot"]["user_uin"])
    ws_url = gw["onebot"]["ws_url"]
    # Extract port from ws://127.0.0.1:6199/ws
    port_str = ws_url.split("://", 1)[-1].split("/", 1)[0].split(":")[-1]
    ws_port = int(port_str)

    stamp = time.strftime("%Y%m%d_%H%M%S")
    cmd_path = data_dir / "cmd_config.json"
    cmd_cfg = _load_json(cmd_path)

    platforms = cmd_cfg.setdefault("platform", [])
    existing_idx = next(
        (i for i, p in enumerate(platforms) if isinstance(p, dict) and p.get("id") == args.platform_id),
        None,
    )
    new_platform = {
        "id": args.platform_id,
        "type": "aiocqhttp",
        "enable": True,
        "ws_reverse_host": "127.0.0.1",
        "ws_reverse_port": ws_port,
        "ws_reverse_token": ws_token,
    }
    if existing_idx is None:
        platforms.append(new_platform)
    else:
        platforms[existing_idx] = {**platforms[existing_idx], **new_platform}

    admins = cmd_cfg.setdefault("admins_id", [])
    if user_uin not in admins:
        admins.append(user_uin)

    print(f"[{'APPLY' if args.apply else 'DRY-RUN'}] {cmd_path}: add/update aiocqhttp id={args.platform_id} port={ws_port}, admin={user_uin}")
    if args.apply:
        _backup(cmd_path, stamp)
        _save_json(cmd_path, cmd_cfg)

    for fn in ("astrbot_plugin_class_schedule_config.json", "astrbot_plugin_dsh_workspace_config.json"):
        cfg_path = data_dir / "config" / fn
        if cfg_path.is_file():
            pcfg = _load_json(cfg_path)
            before = str(pcfg.get("owner_user_ids", ""))
            after = _append_owner_csv(before, user_uin)
            if after != before:
                pcfg["owner_user_ids"] = after
                print(f"[{'APPLY' if args.apply else 'DRY-RUN'}] {cfg_path}: owner_user_ids -> {after}")
                if args.apply:
                    _backup(cfg_path, stamp)
                    _save_json(cfg_path, pcfg)

    for pname in ("astrbot_plugin_class_schedule", "astrbot_plugin_dsh_workspace"):
        settings_path = data_dir / "plugin_data" / pname / "settings.json"
        if settings_path.is_file():
            scfg = _load_json(settings_path)
            before = str(scfg.get("owner_user_ids", ""))
            after = _append_owner_csv(before, user_uin)
            if after != before:
                scfg["owner_user_ids"] = after
                print(f"[{'APPLY' if args.apply else 'DRY-RUN'}] {settings_path}: owner_user_ids -> {after}")
                if args.apply:
                    _backup(settings_path, stamp)
                    _save_json(settings_path, scfg)

    if not args.apply:
        print("Dry-run complete. Stop AstrBot in AstrBot Launcher, then re-run with --apply.")


if __name__ == "__main__":
    main()
