"""Command-line entrypoint for agy-bridge."""

from __future__ import annotations

import argparse
import logging
import os
import socket
from pathlib import Path

import uvicorn

from .config import DEFAULT_DATA_DIR, BridgeSettings, load_or_create_token
from .server import create_app


def _guess_lan_ip() -> str:
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("8.8.8.8", 80))
            return str(s.getsockname()[0])
    except OSError:
        return "127.0.0.1"


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="agy-bridge",
        description="Run the Antigravity Mobile bridge server for the native iOS client.",
    )
    parser.add_argument(
        "--host",
        default=os.environ.get("AGY_BRIDGE_HOST", "0.0.0.0"),
        help="Bind host (default: 0.0.0.0)",
    )
    parser.add_argument(
        "--port",
        type=int,
        default=int(os.environ.get("AGY_BRIDGE_PORT", "8787")),
        help="Bind port (default: 8787)",
    )
    parser.add_argument(
        "--workspace",
        "-w",
        action="append",
        dest="workspaces",
        help="Allowed workspace root directory (repeatable; defaults to current directory).",
    )
    parser.add_argument(
        "--token",
        default=None,
        help="Explicit Bearer token (defaults to AGY_BRIDGE_TOKEN or auto-generated token in ~/.antigravity-bridge/token).",
    )
    parser.add_argument(
        "--data-dir",
        default=os.environ.get("AGY_BRIDGE_DATA_DIR", str(DEFAULT_DATA_DIR)),
        help="Directory for SQLite database and generated token.",
    )
    parser.add_argument(
        "--agy-bin",
        default=os.environ.get("AGY_BIN", "agy"),
        help="Path to the `agy` CLI executable (default: agy).",
    )
    parser.add_argument(
        "--mode",
        default=os.environ.get("AGY_DEFAULT_MODE") or None,
        help="Default agy execution mode (e.g. auto, plan, default).",
    )
    parser.add_argument(
        "--sandbox",
        action="store_true",
        default=os.environ.get("AGY_SANDBOX", "").lower() in {"1", "true", "yes"},
        help="Pass --sandbox to `agy` CLI sessions.",
    )
    parser.add_argument(
        "--demo",
        action="store_true",
        default=os.environ.get("AGY_BRIDGE_DEMO", "").lower() in {"1", "true", "yes"},
        help="Run in simulated demo mode without requiring the `agy` CLI.",
    )
    parser.add_argument(
        "--log-level",
        default="info",
        choices=["debug", "info", "warning", "error"],
        help="Server log level.",
    )
    return parser


def main(argv: list[str] | None = None) -> None:
    args = build_parser().parse_args(argv)
    logging.basicConfig(
        level=getattr(logging, args.log_level.upper()),
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )

    data_dir = Path(args.data_dir).expanduser().resolve()
    token, generated = load_or_create_token(data_dir, args.token)

    workspaces = [Path(w) for w in args.workspaces] if args.workspaces else [Path.cwd()]
    settings = BridgeSettings(
        host=args.host,
        port=args.port,
        token=token,
        data_dir=data_dir,
        workspaces=workspaces,
        agy_bin=args.agy_bin,
        demo_mode=args.demo,
        default_mode=args.mode,
        sandbox=args.sandbox,
    )

    lan_ip = _guess_lan_ip()
    print("\n" + "=" * 64)
    print("  Antigravity Mobile Bridge")
    print("=" * 64)
    print(f"  Local URL   : http://127.0.0.1:{settings.port}")
    print(f"  LAN URL     : http://{lan_ip}:{settings.port}")
    print(f"  Mode        : {'DEMO (simulated)' if settings.demo_mode else f'LIVE ({settings.agy_bin})'}")
    print(f"  Workspaces  : {', '.join(str(w) for w in settings.workspaces)}")
    print(f"  Auth Token  : {settings.token}")
    if generated:
        print(f"  (Saved new token to {data_dir / 'token'})")
    print("=" * 64)
    print("  Tip: On iPhone, enter LAN URL (same Wi-Fi) or your Tailscale URL")
    print("       plus the Auth Token above in Settings.")
    print("=" * 64 + "\n")

    app = create_app(settings)
    uvicorn.run(app, host=settings.host, port=settings.port, log_level=args.log_level)


if __name__ == "__main__":
    main()
