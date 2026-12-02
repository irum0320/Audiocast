"""In-memory Live HLS (MPEG-TS + AAC) muxer for iOS Safari background playback."""

from __future__ import annotations

import collections
import io
import threading
import time

import av
import numpy as np

SAMPLE_RATE = 48_000
CHANNELS = 2
AAC_FRAME_SAMPLES = 1024
FRAMES_PER_SEGMENT = 48  # 48 * 1024 = 49,152 samples (~1.024s per segment)
SEGMENT_SAMPLES = AAC_FRAME_SAMPLES * FRAMES_PER_SEGMENT
SEGMENT_DURATION = SEGMENT_SAMPLES / SAMPLE_RATE  # 1.024s
ACTIVE_TTL_SEC = 20.0


class LiveHlsMuxer:
    """Produces rolling in-memory MPEG-TS AAC segments and an RFC 8216 live playlist."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._segments: collections.deque[tuple[int, float, bytes]] = collections.deque(maxlen=8)
        self._seg_map: dict[int, bytes] = {}
        self._buf: np.ndarray = np.zeros((0, CHANNELS), dtype=np.float32)
        self._seq = 1
        self._base_pts = 0
        self._last_access = 0.0

    @property
    def is_active(self) -> bool:
        return (time.monotonic() - self._last_access) < ACTIVE_TTL_SEC

    def touch(self) -> None:
        with self._lock:
            self._last_access = time.monotonic()
            if len(self._segments) < 2:
                silence = np.zeros((SEGMENT_SAMPLES, CHANNELS), dtype=np.float32)
                while len(self._segments) < 2:
                    self._append_segment_locked(silence)

    def push_pcm(self, stereo_f32: np.ndarray) -> None:
        """Accumulate stereo float32 samples and emit 1.024s MPEG-TS AAC segments when active."""
        with self._lock:
            if (time.monotonic() - self._last_access) >= ACTIVE_TTL_SEC:
                return
            self._buf = (
                stereo_f32
                if len(self._buf) == 0
                else np.concatenate([self._buf, stereo_f32], axis=0)
            )
            while len(self._buf) >= SEGMENT_SAMPLES:
                chunk = self._buf[:SEGMENT_SAMPLES]
                self._buf = self._buf[SEGMENT_SAMPLES:]
                self._append_segment_locked(chunk)

    def _append_segment_locked(self, samples: np.ndarray) -> None:
        ts_bytes = self._encode_segment(samples, self._base_pts)
        seq = self._seq
        self._seq += 1
        self._base_pts += SEGMENT_SAMPLES
        if len(self._segments) == self._segments.maxlen:
            old_seq, _, _ = self._segments[0]
            self._seg_map.pop(old_seq, None)
        self._segments.append((seq, SEGMENT_DURATION, ts_bytes))
        self._seg_map[seq] = ts_bytes

    def _encode_segment(self, samples: np.ndarray, base_pts: int) -> bytes:
        buf = io.BytesIO()
        container = av.open(buf, mode="w", format="mpegts")
        stream = container.add_stream("aac", rate=SAMPLE_RATE, layout="stereo")
        stream.bit_rate = 256_000
        for i in range(FRAMES_PER_SEGMENT):
            start = i * AAC_FRAME_SAMPLES
            frame_arr = samples[start : start + AAC_FRAME_SAMPLES]
            planar = np.ascontiguousarray(frame_arr.T, dtype=np.float32)
            frame = av.AudioFrame.from_ndarray(planar, format="fltp", layout="stereo")
            frame.sample_rate = SAMPLE_RATE
            frame.pts = base_pts + i * AAC_FRAME_SAMPLES
            for pkt in stream.encode(frame):
                container.mux(pkt)
        for pkt in stream.encode(None):
            container.mux(pkt)
        container.close()
        return buf.getvalue()

    def render_playlist(self) -> str:
        self.touch()
        with self._lock:
            window = list(self._segments)[-4:]
            first_seq = window[0][0] if window else 1
            lines = [
                "#EXTM3U",
                "#EXT-X-VERSION:3",
                "#EXT-X-TARGETDURATION:2",
                f"#EXT-X-MEDIA-SEQUENCE:{first_seq}",
            ]
            for seq, dur, _ in window:
                lines.append(f"#EXTINF:{dur:.3f},")
                lines.append(f"/hls/seg_{seq}.ts")
            return "\n".join(lines) + "\n"

    def get_segment(self, seq_id: int) -> bytes | None:
        with self._lock:
            self._last_access = time.monotonic()
            return self._seg_map.get(seq_id)
