"""Windows WASAPI loopback capture, resampling, and Opus/PCM encoding engine."""

from __future__ import annotations

import asyncio
import collections
import ctypes
import logging
import sys
import threading
import time
from typing import Awaitable, Callable

import av
import numpy as np
import pyaudiowpatch as pyaudio

from .hls import LiveHlsMuxer
from .protocol import (
    LATENCY_PRESETS,
    VALID_CODECS,
    clamp_bitrate,
    pack_opus_packet,
    pack_pcm_packet,
)

log = logging.getLogger("myaudiocast.audio")

TARGET_SAMPLE_RATE = 48_000
TARGET_CHANNELS = 2
MAX_RING_SECONDS = 0.05  # Cap buffered audio to keep latency tightly bounded


class _ByteChunkSink:
    """In-memory writable sink used by PyAV ADTS muxer to collect live AAC chunks."""

    def __init__(self) -> None:
        self._chunks: list[bytes] = []

    def write(self, data: bytes) -> int:
        self._chunks.append(bytes(data))
        return len(data)

    def flush(self) -> None:
        pass

    def drain(self) -> list[bytes]:
        out = self._chunks
        self._chunks = []
        return out


def _downmix_to_stereo(samples: np.ndarray, channels: int) -> np.ndarray:
    """Convert arbitrary channel layout (1, 2, 4, 6, 8 ch) float32 array to (N, 2)."""
    if channels == 2:
        return samples
    if channels == 1:
        return np.repeat(samples, 2, axis=1)
    # Multi-channel (quad / 5.1 / 7.1): FL=0, FR=1, FC=2, LFE=3, SL/BL=4, SR/BR=5...
    left = samples[:, 0].copy()
    right = samples[:, 1].copy()
    if channels >= 3:
        center = 0.7071 * samples[:, 2]
        left += center
        right += center
    if channels >= 6:
        left += 0.5 * samples[:, 4]
        right += 0.5 * samples[:, 5]
    elif channels >= 5:
        left += 0.5 * samples[:, 3]
        right += 0.5 * samples[:, 4]
    if channels >= 8:
        left += 0.5 * samples[:, 6]
        right += 0.5 * samples[:, 7]
    stereo = np.stack([left, right], axis=1)
    return np.clip(stereo, -1.0, 1.0)


class AudioEngine:
    """Captures PC system audio via WASAPI loopback and emits Opus/PCM packets."""

    def __init__(self) -> None:
        self._pa: pyaudio.PyAudio | None = None
        self._stream = None
        self._lock = threading.Lock()
        self._ring: collections.deque[np.ndarray] = collections.deque()
        self._ring_samples = 0
        self._max_ring_samples = int(TARGET_SAMPLE_RATE * MAX_RING_SECONDS)

        self._resampler: av.AudioResampler | None = None
        self._device_rate = TARGET_SAMPLE_RATE
        self._device_channels = TARGET_CHANNELS
        self._device_format = pyaudio.paFloat32
        self._device_index: int | None = None
        self._device_name = "No Device"

        self._codec = "opus"
        self._bitrate = 128_000
        self._latency_mode = "auto"
        self._frame_ms = int(LATENCY_PRESETS["auto"]["frame_ms"])
        self._streaming = True

        self._opus_ctx: av.CodecContext | None = None
        self._prev_opus_packet: bytes | None = None
        self._aac_sink: _ByteChunkSink | None = None
        self._aac_container = None
        self._aac_stream = None
        self._aac_pts = 0
        self._aac_buf: np.ndarray = np.zeros((0, TARGET_CHANNELS), dtype=np.float32)
        self._seq = 0
        self._start_ns = time.monotonic_ns()
        self._levels = (0.0, 0.0)

        self._listeners: set[Callable[[bytes], Awaitable[None] | None]] = set()
        self._aac_listeners: set[Callable[[bytes], Awaitable[None] | None]] = set()
        self.hls = LiveHlsMuxer()
        self._pump_task: asyncio.Task[None] | None = None
        self._loop: asyncio.AbstractEventLoop | None = None
        self._data_event: asyncio.Event | None = None
        self._win_timer_enabled = False
        self._running = False

    @property
    def codec(self) -> str:
        return self._codec

    @property
    def bitrate(self) -> int:
        return self._bitrate

    @property
    def latency_mode(self) -> str:
        return self._latency_mode

    @property
    def frame_ms(self) -> int:
        return self._frame_ms

    @property
    def streaming(self) -> bool:
        return self._streaming

    @property
    def device_index(self) -> int | None:
        return self._device_index

    @property
    def device_name(self) -> str:
        return self._device_name

    @property
    def levels(self) -> tuple[float, float]:
        return self._levels

    def add_listener(self, cb: Callable[[bytes], Awaitable[None] | None]) -> None:
        self._listeners.add(cb)

    def remove_listener(self, cb: Callable[[bytes], Awaitable[None] | None]) -> None:
        self._listeners.discard(cb)

    def add_aac_listener(self, cb: Callable[[bytes], Awaitable[None] | None]) -> None:
        self._aac_listeners.add(cb)

    def remove_aac_listener(self, cb: Callable[[bytes], Awaitable[None] | None]) -> None:
        self._aac_listeners.discard(cb)
        if not self._aac_listeners:
            with self._lock:
                if self._aac_container is not None:
                    try:
                        self._aac_container.close()
                    except Exception:
                        pass
                self._aac_container = None
                self._aac_stream = None
                self._aac_sink = None
                self._aac_pts = 0
                self._aac_buf = np.zeros((0, TARGET_CHANNELS), dtype=np.float32)

    def list_loopback_devices(self) -> list[dict]:
        """Return all available WASAPI loopback devices with default indicator."""
        devices: list[dict] = []
        pa = self._pa or pyaudio.PyAudio()
        own_pa = self._pa is None
        try:
            default_idx = None
            try:
                default_dev = pa.get_default_wasapi_loopback()
                default_idx = int(default_dev["index"])
            except Exception:
                pass
            for dev in pa.get_loopback_device_info_generator():
                idx = int(dev["index"])
                devices.append(
                    {
                        "index": idx,
                        "name": dev["name"],
                        "sample_rate": int(dev["defaultSampleRate"]),
                        "channels": int(dev["maxInputChannels"]),
                        "is_default": idx == default_idx,
                    }
                )
        except Exception as exc:
            log.warning("Failed to enumerate WASAPI loopback devices: %s", exc)
        finally:
            if own_pa:
                pa.terminate()
        return devices

    def _init_opus(self) -> None:
        ctx = av.CodecContext.create("libopus", "w")
        ctx.sample_rate = TARGET_SAMPLE_RATE
        ctx.layout = "stereo"
        ctx.format = "flt"
        ctx.bit_rate = self._bitrate
        ctx.options = {"frame_duration": str(self._frame_ms), "application": "lowdelay"}
        ctx.open()
        self._opus_ctx = ctx
        self._prev_opus_packet = None

    def set_codec(self, codec: str) -> None:
        if codec not in VALID_CODECS:
            raise ValueError(f"Unsupported codec: {codec}")
        if codec == self._codec:
            return
        with self._lock:
            self._codec = codec
            if codec == "opus":
                self._init_opus()
            else:
                self._prev_opus_packet = None

    def set_bitrate(self, bitrate: int) -> None:
        clamped = clamp_bitrate(bitrate)
        if clamped == self._bitrate:
            return
        with self._lock:
            self._bitrate = clamped
            if self._codec == "opus":
                self._init_opus()

    def set_latency_mode(self, mode: str) -> None:
        if mode not in LATENCY_PRESETS:
            raise ValueError(f"Unknown latency mode: {mode}")
        new_frame_ms = int(LATENCY_PRESETS[mode]["frame_ms"])
        with self._lock:
            self._latency_mode = mode
            if new_frame_ms != self._frame_ms:
                self._frame_ms = new_frame_ms
                if self._codec == "opus":
                    self._init_opus()

    def set_streaming(self, enabled: bool) -> None:
        self._streaming = bool(enabled)

    def _open_stream(self, device_index: int | None = None) -> None:
        if self._stream is not None:
            try:
                self._stream.stop_stream()
                self._stream.close()
            except Exception:
                pass
            self._stream = None

        if self._pa is None:
            self._pa = pyaudio.PyAudio()

        if device_index is None:
            dev = self._pa.get_default_wasapi_loopback()
        else:
            dev = self._pa.get_device_info_by_index(int(device_index))

        self._device_index = int(dev["index"])
        self._device_name = str(dev["name"])
        self._device_rate = int(dev["defaultSampleRate"])
        self._device_channels = max(1, int(dev["maxInputChannels"]))

        if self._device_rate != TARGET_SAMPLE_RATE:
            self._resampler = av.AudioResampler(
                format="flt", layout="stereo", rate=TARGET_SAMPLE_RATE
            )
        else:
            self._resampler = None

        # Clear stale buffered audio on device switch
        with self._lock:
            self._ring.clear()
            self._ring_samples = 0

        # Prefer float32, fallback to int16 if driver rejects float32
        for fmt in (pyaudio.paFloat32, pyaudio.paInt16):
            try:
                self._device_format = fmt
                frames_per_buf = max(240, int(self._device_rate * 0.005))
                self._stream = self._pa.open(
                    format=fmt,
                    channels=self._device_channels,
                    rate=self._device_rate,
                    frames_per_buffer=frames_per_buf,
                    input=True,
                    input_device_index=self._device_index,
                    stream_callback=self._on_audio_data,
                )
                self._stream.start_stream()
                log.info(
                    "Opened WASAPI loopback [%d] %s (%dHz, %dch, fmt=%s)",
                    self._device_index,
                    self._device_name,
                    self._device_rate,
                    self._device_channels,
                    "f32" if fmt == pyaudio.paFloat32 else "i16",
                )
                return
            except Exception as exc:
                log.warning("Stream open failed for fmt=%s: %s", fmt, exc)
        raise RuntimeError(f"Could not open loopback device {self._device_index}")

    def switch_device(self, device_index: int) -> None:
        self._open_stream(device_index)

    def _on_audio_data(self, in_data, frame_count, time_info, status_flags):
        if not in_data or not self._streaming:
            return (None, pyaudio.paContinue)

        if self._device_format == pyaudio.paFloat32:
            arr = np.frombuffer(in_data, dtype=np.float32)
        else:
            arr = np.frombuffer(in_data, dtype=np.int16).astype(np.float32) / 32768.0

        samples = arr.reshape(-1, self._device_channels)
        stereo = _downmix_to_stereo(samples, self._device_channels)

        if self._resampler is not None and len(stereo) > 0:
            in_frame = av.AudioFrame.from_ndarray(
                np.ascontiguousarray(stereo, dtype=np.float32).reshape(1, -1),
                format="flt",
                layout="stereo",
            )
            in_frame.sample_rate = self._device_rate
            out_frames = self._resampler.resample(in_frame)
            chunks = []
            for of in out_frames:
                out_arr = of.to_ndarray().reshape(-1, TARGET_CHANNELS)
                chunks.append(out_arr)
            if not chunks:
                return (None, pyaudio.paContinue)
            stereo = np.concatenate(chunks, axis=0)

        if len(stereo) == 0:
            return (None, pyaudio.paContinue)

        with self._lock:
            self._ring.append(np.ascontiguousarray(stereo, dtype=np.float32))
            self._ring_samples += len(stereo)
            while self._ring_samples > self._max_ring_samples and self._ring:
                dropped = self._ring.popleft()
                self._ring_samples -= len(dropped)
            enough = self._ring_samples >= (TARGET_SAMPLE_RATE * self._frame_ms) // 1000

        if enough and self._loop is not None and self._data_event is not None:
            try:
                self._loop.call_soon_threadsafe(self._data_event.set)
            except RuntimeError:
                pass

        return (None, pyaudio.paContinue)

    def _pop_frame(self, needed: int) -> np.ndarray:
        """Pop exact `needed` stereo float32 frames, trimming stale backlog and padding silence if dry."""
        with self._lock:
            if self._ring_samples < needed:
                if self._ring_samples == 0:
                    return np.zeros((needed, TARGET_CHANNELS), dtype=np.float32)
                avail = list(self._ring)
                self._ring.clear()
                self._ring_samples = 0
                joined = np.concatenate(avail, axis=0)
                pad = np.zeros((needed - len(joined), TARGET_CHANNELS), dtype=np.float32)
                return np.concatenate([joined, pad], axis=0)

            trim_limit = max(needed * 2, int(TARGET_SAMPLE_RATE * 0.03))
            while self._ring_samples > trim_limit and self._ring:
                excess = self._ring_samples - trim_limit
                head = self._ring[0]
                if len(head) <= excess and (self._ring_samples - len(head)) >= needed:
                    self._ring.popleft()
                    self._ring_samples -= len(head)
                else:
                    drop = min(excess, self._ring_samples - needed, len(head))
                    if drop <= 0:
                        break
                    self._ring[0] = head[drop:]
                    self._ring_samples -= drop
                    break

            collected: list[np.ndarray] = []
            remaining = needed
            while remaining > 0 and self._ring:
                head = self._ring[0]
                if len(head) <= remaining:
                    collected.append(self._ring.popleft())
                    self._ring_samples -= len(head)
                    remaining -= len(head)
                else:
                    collected.append(head[:remaining])
                    self._ring[0] = head[remaining:]
                    self._ring_samples -= remaining
                    remaining = 0
            return (
                collected[0]
                if len(collected) == 1
                else np.concatenate(collected, axis=0)
            )

    def encode_frame(self, stereo_f32: np.ndarray) -> list[bytes]:
        """Encode a (frame_samples, 2) float32 array into wire-ready 0xAC packets."""
        with self._lock:
            self._seq = (self._seq + 1) & 0xFFFFFFFF
            seq = self._seq
            ts_us = (time.monotonic_ns() - self._start_ns) // 1000

            if self._codec == "pcm":
                pcm_i16 = np.clip(
                    np.round(stereo_f32 * 32768.0), -32768.0, 32767.0
                ).astype("<i2")
                return [pack_pcm_packet(seq, ts_us, pcm_i16.tobytes())]

            if self._opus_ctx is None:
                self._init_opus()
            assert self._opus_ctx is not None

            frame = av.AudioFrame.from_ndarray(
                np.ascontiguousarray(stereo_f32, dtype=np.float32).reshape(1, -1),
                format="flt",
                layout="stereo",
            )
            frame.sample_rate = TARGET_SAMPLE_RATE
            packets = self._opus_ctx.encode(frame)
            out: list[bytes] = []
            for idx, pkt in enumerate(packets):
                raw = bytes(pkt)
                wire = pack_opus_packet(
                    seq if idx == 0 else ((seq + idx) & 0xFFFFFFFF),
                    ts_us,
                    raw,
                    prev_payload=self._prev_opus_packet,
                )
                self._prev_opus_packet = raw
                out.append(wire)
            return out

    def encode_aac_chunk(self, stereo_f32: np.ndarray) -> list[bytes]:
        """Buffer stereo float32 frames and encode ADTS AAC chunks (1024 samples/frame)."""
        with self._lock:
            if self._aac_container is None or self._aac_stream is None or self._aac_sink is None:
                sink = _ByteChunkSink()
                container = av.open(sink, mode="w", format="adts")
                stream = container.add_stream("aac", rate=TARGET_SAMPLE_RATE, layout="stereo")
                stream.bit_rate = 256_000
                self._aac_sink = sink
                self._aac_container = container
                self._aac_stream = stream
                self._aac_pts = 0

            self._aac_buf = (
                stereo_f32
                if len(self._aac_buf) == 0
                else np.concatenate([self._aac_buf, stereo_f32], axis=0)
            )
            while len(self._aac_buf) >= 1024:
                chunk = self._aac_buf[:1024]
                self._aac_buf = self._aac_buf[1024:]
                planar = np.ascontiguousarray(chunk.T, dtype=np.float32)
                frame = av.AudioFrame.from_ndarray(planar, format="fltp", layout="stereo")
                frame.sample_rate = TARGET_SAMPLE_RATE
                frame.pts = self._aac_pts
                self._aac_pts += 1024
                for pkt in self._aac_stream.encode(frame):
                    self._aac_container.mux(pkt)
            return self._aac_sink.drain()

    async def start(self) -> None:
        if self._running:
            return
        self._running = True
        self._loop = asyncio.get_running_loop()
        self._data_event = asyncio.Event()
        if sys.platform == "win32" and not self._win_timer_enabled:
            try:
                ctypes.WinDLL("winmm").timeBeginPeriod(1)
                self._win_timer_enabled = True
            except Exception:
                pass
        self._init_opus()
        try:
            self._open_stream(None)
        except Exception as exc:
            log.warning("Could not open default loopback stream: %s", exc)
        self._pump_task = asyncio.create_task(self._pump_loop(), name="audio_pump")

    async def stop(self) -> None:
        self._running = False
        if self._pump_task is not None:
            self._pump_task.cancel()
            try:
                await self._pump_task
            except asyncio.CancelledError:
                pass
            self._pump_task = None
        self._data_event = None
        self._loop = None
        if self._stream is not None:
            try:
                self._stream.stop_stream()
                self._stream.close()
            except Exception:
                pass
            self._stream = None
        if self._pa is not None:
            try:
                self._pa.terminate()
            except Exception:
                pass
            self._pa = None
        if sys.platform == "win32" and self._win_timer_enabled:
            try:
                ctypes.WinDLL("winmm").timeEndPeriod(1)
            except Exception:
                pass
            self._win_timer_enabled = False

    @staticmethod
    async def _dispatch(
        listeners: set[Callable[[bytes], Awaitable[None] | None]], payloads: list[bytes]
    ) -> None:
        for item in payloads:
            for cb in list(listeners):
                try:
                    res = cb(item)
                    if asyncio.iscoroutine(res):
                        await res
                except Exception:
                    pass

    async def _emit_pcm_frame(self, pcm: np.ndarray) -> None:
        peak_l = float(np.max(np.abs(pcm[:, 0])))
        peak_r = float(np.max(np.abs(pcm[:, 1])))
        self._levels = (min(1.0, peak_l), min(1.0, peak_r))

        if self._listeners:
            try:
                await self._dispatch(self._listeners, self.encode_frame(pcm))
            except Exception as exc:
                log.warning("Audio encode error: %s", exc)

        if self._aac_listeners:
            try:
                await self._dispatch(self._aac_listeners, self.encode_aac_chunk(pcm))
            except Exception as exc:
                log.warning("AAC encode error: %s", exc)

        if self.hls.is_active:
            try:
                self.hls.push_pcm(pcm)
            except Exception as exc:
                log.warning("HLS mux error: %s", exc)

    async def _pump_loop(self) -> None:
        while self._running:
            frame_ms = self._frame_ms
            frame_samples = (TARGET_SAMPLE_RATE * frame_ms) // 1000
            frame_s = frame_ms / 1000.0

            if not self._streaming:
                self._levels = (0.0, 0.0)
                await asyncio.sleep(frame_s)
                continue

            with self._lock:
                avail = self._ring_samples
            if avail < frame_samples and self._data_event is not None:
                self._data_event.clear()
                with self._lock:
                    avail = self._ring_samples
                if avail < frame_samples:
                    try:
                        await asyncio.wait_for(self._data_event.wait(), timeout=frame_s)
                    except asyncio.TimeoutError:
                        pass

            emitted = 0
            while self._running and self._streaming:
                frame_ms = self._frame_ms
                frame_samples = (TARGET_SAMPLE_RATE * frame_ms) // 1000
                with self._lock:
                    avail = self._ring_samples
                if avail < frame_samples:
                    if emitted == 0:
                        await self._emit_pcm_frame(self._pop_frame(frame_samples))
                    break
                await self._emit_pcm_frame(self._pop_frame(frame_samples))
                emitted += 1
                if emitted >= 2:
                    await asyncio.sleep(0)
                    break
