"""Unit and integration tests for MyAudioCast."""

from __future__ import annotations

import asyncio
import json
import unittest

import numpy as np
from aiohttp import WSMsgType
from aiohttp.test_utils import AioHTTPTestCase

from backend.audio_capture import AudioEngine, TARGET_SAMPLE_RATE
from backend.protocol import (
    HEADER_SIZE,
    MAGIC,
    MAX_FEC_DATAGRAM_BYTES,
    PKT_OPUS,
    PKT_PCM,
    pack_opus_packet,
    pack_pcm_packet,
    unpack_audio_packet,
)
from backend.server import MyAudioCastServer


class TestProtocol(unittest.TestCase):
    def test_opus_packet_without_fec(self) -> None:
        raw = pack_opus_packet(seq=42, timestamp_us=123456789, payload=b"\x01\x02\x03")
        self.assertEqual(len(raw), HEADER_SIZE + 3)
        parsed = unpack_audio_packet(raw)
        self.assertEqual(parsed["magic"], MAGIC)
        self.assertEqual(parsed["pkt_type"], PKT_OPUS)
        self.assertEqual(parsed["seq"], 42)
        self.assertEqual(parsed["timestamp_us"], 123456789)
        self.assertEqual(parsed["payload"], b"\x01\x02\x03")
        self.assertIsNone(parsed["fec_payload"])

    def test_opus_packet_with_fec_and_mtu_guard(self) -> None:
        cur = b"A" * 200
        prev = b"B" * 180
        pkt = pack_opus_packet(seq=7, timestamp_us=999, payload=cur, prev_payload=prev)
        self.assertLessEqual(len(pkt), MAX_FEC_DATAGRAM_BYTES)
        parsed = unpack_audio_packet(pkt)
        self.assertEqual(parsed["payload"], cur)
        self.assertEqual(parsed["fec_payload"], prev)

        # Exceeds 1400B MTU guard -> omit FEC
        huge_cur = b"C" * 1390
        pkt_no_fec = pack_opus_packet(seq=8, timestamp_us=1000, payload=huge_cur, prev_payload=prev)
        parsed2 = unpack_audio_packet(pkt_no_fec)
        self.assertEqual(parsed2["payload"], huge_cur)
        self.assertIsNone(parsed2["fec_payload"])

    def test_pcm_packet_roundtrip(self) -> None:
        pcm = bytes(range(16)) * 10
        pkt = pack_pcm_packet(seq=99, timestamp_us=5555, pcm_i16le=pcm)
        parsed = unpack_audio_packet(pkt)
        self.assertEqual(parsed["pkt_type"], PKT_PCM)
        self.assertEqual(parsed["seq"], 99)
        self.assertEqual(parsed["payload"], pcm)
        self.assertIsNone(parsed["fec_payload"])


class TestAudioEncoding(unittest.TestCase):
    def test_opus_10ms_and_20ms_and_pcm_switching(self) -> None:
        engine = AudioEngine()
        # 20ms (960 samples) in Music mode
        engine.set_latency_mode("music")
        self.assertEqual(engine.frame_ms, 20)
        t20 = np.arange(960, dtype=np.float32) / TARGET_SAMPLE_RATE
        tone20 = 0.25 * np.sin(2 * np.pi * 440.0 * t20)
        stereo20 = np.stack([tone20, tone20], axis=1)
        pkts1 = engine.encode_frame(stereo20)
        self.assertGreaterEqual(len(pkts1), 1)
        parsed1 = unpack_audio_packet(pkts1[0])
        self.assertEqual(parsed1["pkt_type"], PKT_OPUS)
        self.assertGreater(len(parsed1["payload"]), 10)

        # Second frame attaches previous frame as FEC
        pkts2 = engine.encode_frame(stereo20)
        parsed2 = unpack_audio_packet(pkts2[0])
        self.assertEqual(parsed2["fec_payload"], parsed1["payload"])

        # 10ms Auto & Game modes (480 samples)
        engine.set_latency_mode("auto")
        self.assertEqual(engine.frame_ms, 10)
        engine.set_latency_mode("game")
        self.assertEqual(engine.frame_ms, 10)
        pkts_game = engine.encode_frame(stereo20[:480])
        self.assertGreaterEqual(len(pkts_game), 1)
        self.assertEqual(unpack_audio_packet(pkts_game[0])["pkt_type"], PKT_OPUS)

        # Lossless PCM mode
        engine.set_codec("pcm")
        pkts_pcm = engine.encode_frame(stereo20[:480])
        parsed_pcm = unpack_audio_packet(pkts_pcm[0])
        self.assertEqual(parsed_pcm["pkt_type"], PKT_PCM)
        self.assertEqual(len(parsed_pcm["payload"]), 480 * 2 * 2)

    def test_ring_buffer_trims_stale_backlog(self) -> None:
        engine = AudioEngine()
        chunk = np.zeros((480, 2), dtype=np.float32)
        with engine._lock:
            for _ in range(12):  # 120ms backlog
                engine._ring.append(chunk.copy())
                engine._ring_samples += len(chunk)
        popped = engine._pop_frame(480)
        self.assertEqual(len(popped), 480)
        self.assertLessEqual(engine._ring_samples, 1440)

    def test_wasapi_loopback_enumeration(self) -> None:
        engine = AudioEngine()
        devices = engine.list_loopback_devices()
        self.assertGreaterEqual(len(devices), 1)

    def test_aac_adts_encoding(self) -> None:
        engine = AudioEngine()
        t20 = np.arange(960, dtype=np.float32) / TARGET_SAMPLE_RATE
        tone = 0.25 * np.sin(2 * np.pi * 440.0 * t20)
        stereo = np.stack([tone, tone], axis=1)
        all_chunks: list[bytes] = []
        for _ in range(4):
            all_chunks.extend(engine.encode_aac_chunk(stereo))
        self.assertGreaterEqual(len(all_chunks), 1)
        first = all_chunks[0]
        self.assertGreater(len(first), 7)
        # ADTS syncword 0xFFFx
        self.assertEqual(first[0], 0xFF)
        self.assertEqual(first[1] & 0xF0, 0xF0)


class TestServerIntegration(AioHTTPTestCase):
    async def get_application(self):
        self.srv = MyAudioCastServer(port=0, enable_audio=False, enable_mdns=False)
        return self.srv.app

    async def test_http_routes_and_assets(self) -> None:
        for path, ctype in [
            ("/", "text/html"),
            ("/receiver", "text/html"),
            ("/manifest.json", "application/manifest+json"),
            ("/api/qr.svg", "image/svg+xml"),
            ("/static/opus-decoder.min.js", "javascript"),
            ("/static/receiver.js", "javascript"),
            ("/static/dashboard.js", "javascript"),
        ]:
            resp = await self.client.get(path)
            self.assertEqual(resp.status, 200, f"GET {path} returned {resp.status}")
            self.assertIn(ctype, resp.headers.get("Content-Type", ""))

        status_resp = await self.client.get("/api/status")
        self.assertEqual(status_resp.status, 200)
        status_data = await status_resp.json()
        self.assertEqual(status_data["sample_rate"], 48000)
        self.assertEqual(status_data["codec"], "opus")

        dev_resp = await self.client.get("/api/devices")
        self.assertEqual(dev_resp.status, 200)
        dev_data = await dev_resp.json()
        self.assertIn("devices", dev_data)

    async def test_receiver_websocket_handshake_and_controls(self) -> None:
        async with self.client.ws_connect("/ws/receiver") as ws:
            welcome_msg = await ws.receive_json()
            self.assertEqual(welcome_msg["type"], "welcome")
            self.assertEqual(welcome_msg["sample_rate"], 48000)

            await ws.send_json({"type": "ping", "ts": 123.45})
            pong_msg = await ws.receive_json()
            self.assertEqual(pong_msg["type"], "pong")
            self.assertEqual(pong_msg["ts"], 123.45)

            await ws.send_json({"type": "settings", "codec": "pcm"})
            upd = await ws.receive_json()
            self.assertEqual(upd["type"], "settings_updated")
            self.assertEqual(upd["codec"], "pcm")

            await ws.send_json({"type": "latency_mode", "mode": "game"})
            lat_upd = await ws.receive_json()
            self.assertEqual(lat_upd["type"], "latency_mode_updated")
            self.assertEqual(lat_upd["latency_mode"], "game")
            self.assertEqual(lat_upd["frame_ms"], 10)

    async def test_http_aac_stream_endpoint(self) -> None:
        async def pump_chunks() -> None:
            for _ in range(20):
                if self.srv.audio._aac_listeners:
                    break
                await asyncio.sleep(0.02)
            stereo = np.zeros((1024, 2), dtype=np.float32)
            for _ in range(4):
                for c in self.srv.audio.encode_aac_chunk(stereo):
                    for cb in list(self.srv.audio._aac_listeners):
                        cb(c)

        task = asyncio.create_task(pump_chunks())
        async with self.client.get("/stream.aac") as resp:
            self.assertEqual(resp.status, 200)
            self.assertIn("audio/aac", resp.headers.get("Content-Type", ""))
            chunk = await asyncio.wait_for(resp.content.readany(), timeout=2.0)
            self.assertGreater(len(chunk), 7)
            self.assertEqual(chunk[0], 0xFF)
        await task

    async def test_hls_playlist_and_segment_range(self) -> None:
        m3u8 = await self.client.get("/hls/live.m3u8")
        self.assertEqual(m3u8.status, 200)
        self.assertIn("application/vnd.apple.mpegurl", m3u8.headers.get("Content-Type", ""))
        body = await m3u8.text()
        self.assertIn("#EXTM3U", body)
        seg_lines = [ln.strip() for ln in body.splitlines() if ln.strip().startswith("/hls/seg_")]
        self.assertGreaterEqual(len(seg_lines), 2)

        seg_path = seg_lines[0]
        full = await self.client.get(seg_path)
        self.assertEqual(full.status, 200)
        self.assertIn("video/mp2t", full.headers.get("Content-Type", ""))
        full_bytes = await full.read()
        self.assertGreater(len(full_bytes), 188)
        self.assertEqual(full_bytes[0], 0x47)

        ranged = await self.client.get(seg_path, headers={"Range": "bytes=0-1"})
        self.assertEqual(ranged.status, 206)
        self.assertTrue(ranged.headers.get("Content-Range", "").startswith("bytes 0-1/"))
        ranged_bytes = await ranged.read()
        self.assertEqual(len(ranged_bytes), 2)
        self.assertEqual(ranged_bytes, full_bytes[:2])


if __name__ == "__main__":
    unittest.main()
