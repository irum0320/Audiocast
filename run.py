"""Entrypoint launcher for MyAudioCast PC Sender & Web Receiver."""

from __future__ import annotations

import argparse
import logging
import threading
import time
import webbrowser

from aiohttp import web

from backend.server import MyAudioCastServer


def main() -> None:
    parser = argparse.ArgumentParser(description="MyAudioCast PC-to-Mobile Audio Caster")
    parser.add_argument("--port", type=int, default=8765, help="HTTP/WebSocket listen port")
    parser.add_argument("--no-browser", action="store_true", help="Do not open dashboard in browser")
    parser.add_argument("--no-mdns", action="store_true", help="Disable mDNS advertisement")
    args = parser.parse_args()

    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
    )

    server = MyAudioCastServer(port=args.port, enable_audio=True, enable_mdns=not args.no_mdns)
    dashboard_url = f"http://127.0.0.1:{args.port}/"

    print("\n" + "=" * 58)
    print("  MyAudioCast is running!")
    print(f"  PC Dashboard : {dashboard_url}")
    print(f"  iPhone / LAN : {server.receiver_url}")
    print("=" * 58 + "\n")

    if not args.no_browser:
        threading.Timer(0.8, lambda: webbrowser.open(dashboard_url)).start()

    web.run_app(server.app, host="0.0.0.0", port=args.port, print=None)


if __name__ == "__main__":
    main()
