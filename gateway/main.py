"""Entrypoint to run Yeling Chat Gateway with TLS & friend pairing printout."""

from __future__ import annotations

import argparse
import json
import logging
from pathlib import Path

import uvicorn

from yeling_gateway.app_api import create_app
from yeling_gateway.config import build_pairing_payload, load_or_create_config
from yeling_gateway.tls_utils import ensure_tls_certificate


def main() -> None:
    parser = argparse.ArgumentParser(description="Yeling Chat Gateway")
    parser.add_argument(
        "--config",
        default="gateway_config.json",
        help="Path to gateway_config.json",
    )
    parser.add_argument(
        "--public-host",
        default="",
        help="Optional public/tunnel host to print pairing URI",
    )
    parser.add_argument(
        "--public-port",
        type=int,
        default=0,
        help="Optional public/tunnel port to print pairing URI",
    )
    args = parser.parse_args()

    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
    )
    logger = logging.getLogger("yeling_gateway")

    config_path = Path(args.config).resolve()
    cfg, created = load_or_create_config(config_path)
    data_dir = Path(cfg.gateway.data_dir)
    if not data_dir.is_absolute():
        data_dir = config_path.parent / data_dir
    cfg.gateway.data_dir = str(data_dir)

    ssl_certfile: str | None = None
    ssl_keyfile: str | None = None
    tls_sha256 = ""
    if cfg.gateway.tls_enabled:
        cert_path, key_path, tls_sha256 = ensure_tls_certificate(
            data_dir / "certs", extra_sans=cfg.gateway.extra_sans
        )
        ssl_certfile = str(cert_path)
        ssl_keyfile = str(key_path)

    if created:
        logger.info("Created default config at %s", config_path)

    pub_host = args.public_host.strip() or cfg.gateway.host
    pub_port = args.public_port or cfg.gateway.port
    pairing = build_pairing_payload(
        cfg,
        public_host=pub_host,
        public_port=pub_port,
        tls_sha256=tls_sha256,
    )

    print("=" * 72)
    print(f" Yeling Gateway ({cfg.onebot.bot_nickname})")
    print(f" Listen   : {'https' if cfg.gateway.tls_enabled else 'http'}://{cfg.gateway.host}:{cfg.gateway.port}")
    print(f" Debug UI : {'https' if cfg.gateway.tls_enabled else 'http'}://127.0.0.1:{cfg.gateway.port}/debug")
    print(f" OneBot   : {cfg.onebot.ws_url} (bot_uin={cfg.onebot.bot_uin}, user_uin={cfg.onebot.user_uin})")
    if tls_sha256:
        print(f" TLS PIN  : {tls_sha256}")
    print(f" Token    : {cfg.auth.access_token}")
    print(f" Pair URI : {pairing['uri']}")
    print(f" Pair JSON: {json.dumps(pairing['json'], ensure_ascii=False)}")
    print("=" * 72)

    app = create_app(
        cfg,
        tls_sha256=tls_sha256,
        public_host=args.public_host.strip(),
        public_port=args.public_port,
    )
    uvicorn.run(
        app,
        host=cfg.gateway.host,
        port=cfg.gateway.port,
        ssl_certfile=ssl_certfile,
        ssl_keyfile=ssl_keyfile,
        log_level="info",
    )


if __name__ == "__main__":
    main()
