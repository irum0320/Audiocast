"""aiohttp HTTP + WebSocket server for MyAudioCast Dashboard and Mobile Receiver."""

from __future__ import annotations

import asyncio
import json
import logging
import re
import socket
import time
import uuid
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from aiohttp import ClientConnectionResetError, WSMsgType, web

from .audio_capture import AudioEngine, TARGET_CHANNELS, TARGET_SAMPLE_RATE
from .media_control import MediaController
from .network import MdnsAdvertiser, generate_qr_svg, get_lan_ip

log = logging.getLogger("myaudiocast.server")

FRONTEND_DIR = Path(__file__).resolve().parent.parent / "frontend"


@dataclass
class ReceiverClient:
    """Tracks a connected receiver WebSocket client."""

    client_id: str
    ip: str
    ws: web.WebSocketResponse
    user_agent: str = ""
    listening: bool = False
    rtt_ms: float | None = None
    connected_at: float = field(default_factory=time.time)


class MyAudioCastServer:
    """Coordinates audio capture, media control, mDNS, HTTP routes, and WebSockets."""

    def __init__(
        self,
        port: int = 8765,
        enable_audio: bool = True,
        enable_mdns: bool = True,
    ) -> None:
        self.port = port
        self.enable_audio = enable_audio
        self.enable_mdns = enable_mdns
        self.lan_ip = get_lan_ip()

        self.audio = AudioEngine()
        self.media = MediaController()
        self.mdns = MdnsAdvertiser(self.lan_ip, self.port) if enable_mdns else None

        self.receivers: dict[str, ReceiverClient] = {}
        self.http_clients: dict[str, dict[str, Any]] = {}
        self.hls_clients: dict[str, float] = {}
        self.dashboards: set[web.WebSocketResponse] = set()
        self._now_playing_cache: dict[str, Any] | None = None
        self._bg_task: asyncio.Task[None] | None = None

        self.app = web.Application()
        self._setup_routes()
        self.app.on_startup.append(self._on_startup)
        self.app.on_cleanup.append(self._on_cleanup)

    @property
    def receiver_url(self) -> str:
        return f"http://{self.lan_ip}:{self.port}/receiver"

    def _setup_routes(self) -> None:
        self.app.router.add_get("/", self._handle_dashboard_html)
        self.app.router.add_get("/receiver", self._handle_receiver_html)
        self.app.router.add_get("/manifest.json", self._handle_manifest)
        self.app.router.add_get("/api/status", self._handle_status)
        self.app.router.add_get("/api/devices", self._handle_devices)
        self.app.router.add_get("/api/qr.svg", self._handle_qr_svg)
        self.app.router.add_get("/stream.aac", self._handle_aac_stream)
        self.app.router.add_get("/hls/live.m3u8", self._handle_hls_playlist)
        self.app.router.add_get(r"/hls/seg_{seq:\d+}.ts", self._handle_hls_segment)
        self.app.router.add_get("/ws/receiver", self._handle_ws_receiver)
        self.app.router.add_get("/ws/dashboard", self._handle_ws_dashboard)
        self.app.router.add_static("/static", FRONTEND_DIR / "static")

    async def _on_startup(self, _app: web.Application) -> None:
        self.audio.add_listener(self._broadcast_audio_frame)
        if self.enable_audio:
            await self.audio.start()
        if self.mdns is not None:
            await self.mdns.start()
        self._now_playing_cache = await self.media.get_now_playing()
        self._bg_task = asyncio.create_task(self._telemetry_loop(), name="telemetry")

    async def _on_cleanup(self, _app: web.Application) -> None:
        if self._bg_task is not None:
            self._bg_task.cancel()
            try:
                await self._bg_task
            except asyncio.CancelledError:
                pass
        for client in list(self.receivers.values()):
            await client.ws.close()
        for ws in list(self.dashboards):
            await ws.close()
        self.audio.remove_listener(self._broadcast_audio_frame)
        if self.enable_audio:
            await self.audio.stop()
        if self.mdns is not None:
            await self.mdns.stop()

    def build_state_payload(self) -> dict[str, Any]:
        vol = self.media.get_volume_state()
        return {
            "lan_ip": self.lan_ip,
            "port": self.port,
            "receiver_url": self.receiver_url,
            "sample_rate": TARGET_SAMPLE_RATE,
            "channels": TARGET_CHANNELS,
            "codec": self.audio.codec,
            "bitrate": self.audio.bitrate,
            "frame_ms": self.audio.frame_ms,
            "latency_mode": self.audio.latency_mode,
            "streaming": self.audio.streaming,
            "device": {
                "index": self.audio.device_index,
                "name": self.audio.device_name,
            },
            "levels": [round(self.audio.levels[0], 3), round(self.audio.levels[1], 3)],
            "volume": vol["volume"],
            "muted": vol["muted"],
            "now_playing": self._now_playing_cache,
            "clients": [
                {
                    "id": c.client_id,
                    "ip": c.ip,
                    "listening": c.listening,
                    "rtt_ms": c.rtt_ms,
                    "mode": "ws",
                }
                for c in self.receivers.values()
            ]
            + [
                {
                    "id": hc["id"],
                    "ip": hc["ip"],
                    "listening": True,
                    "rtt_ms": None,
                    "mode": "http-aac",
                }
                for hc in self.http_clients.values()
            ]
            + [
                {
                    "id": f"hls-{idx}",
                    "ip": ip,
                    "listening": True,
                    "rtt_ms": None,
                    "mode": "hls-aac",
                }
                for idx, (ip, ts) in enumerate(list(self.hls_clients.items()), start=1)
                if (time.monotonic() - ts) < 15.0
            ],
        }

    async def _broadcast_audio_frame(self, packet: bytes) -> None:
        for cid, client in list(self.receivers.items()):
            if not client.listening or client.ws.closed:
                continue
            try:
                await client.ws.send_bytes(packet)
            except Exception:
                self.receivers.pop(cid, None)

    async def _broadcast_control(self, message: dict[str, Any]) -> None:
        raw = json.dumps(message)
        for client in list(self.receivers.values()):
            if not client.ws.closed:
                try:
                    await client.ws.send_str(raw)
                except Exception:
                    pass
        for ws in list(self.dashboards):
            if not ws.closed:
                try:
                    await ws.send_str(raw)
                except Exception:
                    pass

    async def _telemetry_loop(self) -> None:
        tick = 0
        while True:
            try:
                await asyncio.sleep(0.066)  # ~15 Hz UI meter refresh
                tick += 1
                if tick % 15 == 0:
                    np_info = await self.media.get_now_playing()
                    if np_info != self._now_playing_cache:
                        self._now_playing_cache = np_info
                        await self._broadcast_control(
                            {"type": "now_playing", "now_playing": np_info}
                        )
                if self.dashboards:
                    payload = json.dumps(
                        {
                            "type": "telemetry",
                            "state": self.build_state_payload(),
                        }
                    )
                    for ws in list(self.dashboards):
                        if not ws.closed:
                            try:
                                await ws.send_str(payload)
                            except Exception:
                                self.dashboards.discard(ws)
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                log.debug("telemetry_loop error: %s", exc)

    async def _apply_control_command(self, data: dict[str, Any]) -> None:
        cmd = data.get("type")
        if cmd == "settings":
            if "codec" in data:
                self.audio.set_codec(str(data["codec"]))
            if "bitrate" in data:
                self.audio.set_bitrate(int(data["bitrate"]))
            await self._broadcast_control(
                {
                    "type": "settings_updated",
                    "codec": self.audio.codec,
                    "bitrate": self.audio.bitrate,
                    "frame_ms": self.audio.frame_ms,
                }
            )
        elif cmd == "latency_mode":
            mode = str(data.get("mode", "auto"))
            self.audio.set_latency_mode(mode)
            await self._broadcast_control(
                {
                    "type": "latency_mode_updated",
                    "latency_mode": self.audio.latency_mode,
                    "frame_ms": self.audio.frame_ms,
                }
            )
        elif cmd == "streaming":
            self.audio.set_streaming(bool(data.get("enabled", True)))
            await self._broadcast_control(
                {"type": "streaming_updated", "streaming": self.audio.streaming}
            )
        elif cmd == "device":
            idx = int(data["index"])
            self.audio.switch_device(idx)
            await self._broadcast_control(
                {
                    "type": "device_updated",
                    "device": {
                        "index": self.audio.device_index,
                        "name": self.audio.device_name,
                    },
                }
            )
        elif cmd == "volume":
            vol = self.media.set_volume(
                level=data.get("level"),
                muted=data.get("muted"),
            )
            await self._broadcast_control({"type": "volume_updated", **vol})
        elif cmd == "media_control":
            action = str(data.get("action", "play_pause"))
            await self.media.send_media_action(action)
            await asyncio.sleep(0.15)
            self._now_playing_cache = await self.media.get_now_playing()
            await self._broadcast_control(
                {"type": "now_playing", "now_playing": self._now_playing_cache}
            )

    # ---- HTTP handlers ----
    async def _handle_dashboard_html(self, _req: web.Request) -> web.Response:
        return web.FileResponse(FRONTEND_DIR / "dashboard.html")

    async def _handle_receiver_html(self, _req: web.Request) -> web.Response:
        return web.FileResponse(FRONTEND_DIR / "receiver.html")

    async def _handle_manifest(self, _req: web.Request) -> web.Response:
        return web.FileResponse(
            FRONTEND_DIR / "manifest.json",
            headers={"Content-Type": "application/manifest+json"},
        )

    async def _handle_status(self, _req: web.Request) -> web.Response:
        return web.json_response(self.build_state_payload())

    async def _handle_devices(self, _req: web.Request) -> web.Response:
        return web.json_response({"devices": self.audio.list_loopback_devices()})

    async def _handle_qr_svg(self, _req: web.Request) -> web.Response:
        svg = generate_qr_svg(self.receiver_url)
        return web.Response(text=svg, content_type="image/svg+xml")

    async def _handle_aac_stream(self, request: web.Request) -> web.StreamResponse:
        resp = web.StreamResponse(
            status=200,
            headers={
                "Content-Type": "audio/aac",
                "Cache-Control": "no-store, no-cache, must-revalidate",
                "Pragma": "no-cache",
                "Connection": "keep-alive",
                "icy-name": "MyAudioCast",
            },
        )
        await resp.prepare(request)

        cid = uuid.uuid4().hex[:8]
        queue: asyncio.Queue[bytes] = asyncio.Queue(maxsize=32)

        def on_aac(chunk: bytes) -> None:
            if queue.full():
                try:
                    queue.get_nowait()
                except asyncio.QueueEmpty:
                    pass
            try:
                queue.put_nowait(chunk)
            except asyncio.QueueFull:
                pass

        self.http_clients[cid] = {"id": cid, "ip": request.remote or "unknown"}
        self.audio.add_aac_listener(on_aac)
        log.info("HTTP AAC receiver connected: %s (%s)", cid, request.remote)

        try:
            while True:
                chunk = await queue.get()
                await resp.write(chunk)
        except (ConnectionResetError, ClientConnectionResetError, asyncio.CancelledError):
            pass
        finally:
            self.audio.remove_aac_listener(on_aac)
            self.http_clients.pop(cid, None)
            log.info("HTTP AAC receiver disconnected: %s", cid)
        return resp

    async def _handle_hls_playlist(self, request: web.Request) -> web.Response:
        ip = request.remote or "unknown"
        now = time.monotonic()
        self.hls_clients = {
            k: v for k, v in self.hls_clients.items() if (now - v) < 15.0
        }
        self.hls_clients[ip] = now
        playlist = self.audio.hls.render_playlist()
        return web.Response(
            text=playlist,
            headers={
                "Content-Type": "application/vnd.apple.mpegurl",
                "Cache-Control": "no-store, no-cache, must-revalidate",
            },
        )

    async def _handle_hls_segment(self, request: web.Request) -> web.Response:
        seq = int(request.match_info["seq"])
        data = self.audio.hls.get_segment(seq)
        if data is None:
            raise web.HTTPNotFound(text="Segment expired")

        total = len(data)
        range_hdr = request.headers.get("Range")
        if range_hdr:
            m = re.match(r"bytes=(\d+)-(\d*)", range_hdr.strip())
            if m:
                start = int(m.group(1))
                end = int(m.group(2)) if m.group(2) else total - 1
                end = min(end, total - 1)
                if start >= total or start > end:
                    return web.Response(
                        status=416,
                        headers={"Content-Range": f"bytes */{total}"},
                    )
                chunk = data[start : end + 1]
                return web.Response(
                    status=206,
                    body=chunk,
                    headers={
                        "Content-Type": "video/mp2t",
                        "Accept-Ranges": "bytes",
                        "Content-Range": f"bytes {start}-{end}/{total}",
                        "Content-Length": str(len(chunk)),
                        "Cache-Control": "no-store",
                    },
                )

        return web.Response(
            status=200,
            body=data,
            headers={
                "Content-Type": "video/mp2t",
                "Accept-Ranges": "bytes",
                "Content-Length": str(total),
                "Cache-Control": "no-store",
            },
        )

    # ---- WebSocket handlers ----
    @staticmethod
    def _enable_tcp_nodelay(request: web.Request) -> None:
        if request.transport is None:
            return
        sock = request.transport.get_extra_info("socket")
        if sock is not None:
            try:
                sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            except OSError:
                pass

    async def _handle_ws_receiver(self, request: web.Request) -> web.WebSocketResponse:
        self._enable_tcp_nodelay(request)
        ws = web.WebSocketResponse(heartbeat=15.0, compress=False)
        await ws.prepare(request)

        cid = uuid.uuid4().hex[:8]
        client = ReceiverClient(
            client_id=cid,
            ip=request.remote or "unknown",
            ws=ws,
            user_agent=request.headers.get("User-Agent", ""),
        )
        self.receivers[cid] = client
        log.info("Receiver connected: %s (%s)", cid, client.ip)

        state = self.build_state_payload()
        await ws.send_str(
            json.dumps(
                {
                    "type": "welcome",
                    "client_id": cid,
                    "sample_rate": TARGET_SAMPLE_RATE,
                    "channels": TARGET_CHANNELS,
                    "codec": state["codec"],
                    "bitrate": state["bitrate"],
                    "frame_ms": state["frame_ms"],
                    "latency_mode": state["latency_mode"],
                    "streaming": state["streaming"],
                    "volume": state["volume"],
                    "muted": state["muted"],
                    "now_playing": state["now_playing"],
                }
            )
        )

        try:
            async for msg in ws:
                if msg.type == WSMsgType.TEXT:
                    try:
                        data = json.loads(msg.data)
                    except json.JSONDecodeError:
                        continue
                    msg_type = data.get("type")
                    if msg_type == "ping":
                        if "rtt_ms" in data and data["rtt_ms"] is not None:
                            client.rtt_ms = round(float(data["rtt_ms"]), 1)
                        await ws.send_str(
                            json.dumps({"type": "pong", "ts": data.get("ts")})
                        )
                    elif msg_type == "listen":
                        client.listening = bool(data.get("enabled", True))
                    else:
                        try:
                            await self._apply_control_command(data)
                        except ValueError as exc:
                            await ws.send_str(
                                json.dumps({"type": "error", "message": str(exc)})
                            )
                elif msg.type == WSMsgType.ERROR:
                    break
        finally:
            self.receivers.pop(cid, None)
            log.info("Receiver disconnected: %s", cid)
        return ws

    async def _handle_ws_dashboard(self, request: web.Request) -> web.WebSocketResponse:
        self._enable_tcp_nodelay(request)
        ws = web.WebSocketResponse(heartbeat=15.0, compress=False)
        await ws.prepare(request)
        self.dashboards.add(ws)
        await ws.send_str(
            json.dumps({"type": "telemetry", "state": self.build_state_payload()})
        )
        try:
            async for msg in ws:
                if msg.type == WSMsgType.TEXT:
                    try:
                        data = json.loads(msg.data)
                        await self._apply_control_command(data)
                        await ws.send_str(
                            json.dumps(
                                {
                                    "type": "telemetry",
                                    "state": self.build_state_payload(),
                                }
                            )
                        )
                    except Exception as exc:
                        await ws.send_str(
                            json.dumps({"type": "error", "message": str(exc)})
                        )
        finally:
            self.dashboards.discard(ws)
        return ws
