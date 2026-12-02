"""Binary audio packet framing and protocol constants for MyAudioCast."""

from __future__ import annotations

import struct
from typing import Any

MAGIC = 0xAC
PKT_OPUS = 0x01
PKT_PCM = 0x02

MAX_FEC_DATAGRAM_BYTES = 1400
HEADER_STRUCT = struct.Struct("<BBIQH")
HEADER_SIZE = HEADER_STRUCT.size  # 16 bytes
FEC_PREFIX_STRUCT = struct.Struct("<BH")

LATENCY_PRESETS: dict[str, dict[str, int | float | str]] = {
    "game": {"label": "Game (초저지연)", "frame_ms": 10, "target_buffer_ms": 25},
    "auto": {"label": "Auto (균형)", "frame_ms": 20, "target_buffer_ms": 55},
    "music": {"label": "Music (안정)", "frame_ms": 20, "target_buffer_ms": 110},
}

VALID_CODECS = ("opus", "pcm")
MIN_BITRATE = 32_000
MAX_BITRATE = 510_000


def clamp_bitrate(bitrate: int) -> int:
    """Clamp Opus bitrate to the supported [32000, 510000] bps range."""
    return max(MIN_BITRATE, min(MAX_BITRATE, int(bitrate)))


def pack_opus_packet(
    seq: int,
    timestamp_us: int,
    payload: bytes,
    prev_payload: bytes | None = None,
) -> bytes:
    """Pack an Opus audio frame with optional piggybacked previous-frame FEC."""
    header = HEADER_STRUCT.pack(
        MAGIC,
        PKT_OPUS,
        seq & 0xFFFFFFFF,
        timestamp_us & 0xFFFFFFFFFFFFFFFF,
        len(payload) & 0xFFFF,
    )
    if (
        prev_payload
        and HEADER_SIZE + len(payload) + FEC_PREFIX_STRUCT.size + len(prev_payload)
        <= MAX_FEC_DATAGRAM_BYTES
    ):
        fec_block = FEC_PREFIX_STRUCT.pack(1, len(prev_payload)) + prev_payload
        return header + payload + fec_block
    return header + payload


def pack_pcm_packet(seq: int, timestamp_us: int, pcm_i16le: bytes) -> bytes:
    """Pack a lossless interleaved 16-bit LE PCM audio frame."""
    header = HEADER_STRUCT.pack(
        MAGIC,
        PKT_PCM,
        seq & 0xFFFFFFFF,
        timestamp_us & 0xFFFFFFFFFFFFFFFF,
        len(pcm_i16le) & 0xFFFF,
    )
    return header + pcm_i16le


def unpack_audio_packet(data: bytes) -> dict[str, Any]:
    """Decode a packed 0xAC binary audio packet into its header fields and payloads."""
    if len(data) < HEADER_SIZE:
        raise ValueError(f"Packet too short ({len(data)} < {HEADER_SIZE})")
    magic, pkt_type, seq, timestamp_us, payload_len = HEADER_STRUCT.unpack_from(data, 0)
    if magic != MAGIC:
        raise ValueError(f"Invalid magic byte: 0x{magic:02X}")
    end_payload = HEADER_SIZE + payload_len
    if len(data) < end_payload:
        raise ValueError(
            f"Truncated payload: expected {end_payload} bytes, got {len(data)}"
        )
    payload = data[HEADER_SIZE:end_payload]
    fec_payload: bytes | None = None
    if pkt_type == PKT_OPUS and len(data) >= end_payload + FEC_PREFIX_STRUCT.size:
        has_fec, fec_len = FEC_PREFIX_STRUCT.unpack_from(data, end_payload)
        fec_start = end_payload + FEC_PREFIX_STRUCT.size
        if has_fec == 1 and len(data) >= fec_start + fec_len:
            fec_payload = data[fec_start : fec_start + fec_len]
    return {
        "magic": magic,
        "pkt_type": pkt_type,
        "seq": seq,
        "timestamp_us": timestamp_us,
        "payload": payload,
        "fec_payload": fec_payload,
    }
