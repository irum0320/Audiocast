use serde::{Deserialize, Serialize};

pub const MAGIC: u8 = 0xAC;
pub const PKT_OPUS: u8 = 0x01;
pub const PKT_PCM: u8 = 0x02;
pub const PKT_PCM24: u8 = 0x03;
pub const UDP_HELLO: u8 = 0xAD;
pub const UDP_ACK: u8 = 0xAE;

pub const HEADER_SIZE: usize = 16;
pub const MAX_FEC_DATAGRAM_BYTES: usize = 1400;

pub const TARGET_SAMPLE_RATE: u32 = 48_000;
pub const TARGET_CHANNELS: u16 = 2;

pub const MIN_BITRATE: i32 = 32_000;
pub const MAX_BITRATE: i32 = 510_000;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Codec {
    Opus,
    Pcm,
    Pcm24,
}

impl Codec {
    pub fn as_str(&self) -> &'static str {
        match self {
            Codec::Opus => "opus",
            Codec::Pcm => "pcm",
            Codec::Pcm24 => "pcm24",
        }
    }

    pub fn bit_depth(&self) -> u16 {
        match self {
            Codec::Pcm24 => 24,
            _ => 16,
        }
    }

    pub fn parse(s: &str) -> Option<Self> {
        match s.trim().to_ascii_lowercase().as_str() {
            "opus" => Some(Codec::Opus),
            "pcm" => Some(Codec::Pcm),
            "pcm24" | "hires" => Some(Codec::Pcm24),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum LatencyMode {
    Game,
    Auto,
    Music,
}

impl LatencyMode {
    pub fn as_str(&self) -> &'static str {
        match self {
            LatencyMode::Game => "game",
            LatencyMode::Auto => "auto",
            LatencyMode::Music => "music",
        }
    }

    pub fn parse(s: &str) -> Option<Self> {
        match s.trim().to_ascii_lowercase().as_str() {
            "game" => Some(LatencyMode::Game),
            "auto" => Some(LatencyMode::Auto),
            "music" => Some(LatencyMode::Music),
            _ => None,
        }
    }

    pub fn frame_ms(&self) -> u32 {
        match self {
            LatencyMode::Game => 5,
            LatencyMode::Auto => 10,
            LatencyMode::Music => 20,
        }
    }

    #[allow(dead_code)]
    pub fn target_buffer_ms(&self) -> u32 {
        match self {
            LatencyMode::Game => 8,
            LatencyMode::Auto => 20,
            LatencyMode::Music => 70,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DecodedPacket {
    pub pkt_type: u8,
    pub seq: u32,
    pub timestamp_us: u64,
    pub payload: Vec<u8>,
    pub fec_payload: Option<Vec<u8>>,
}

pub fn clamp_bitrate(bitrate: i32) -> i32 {
    bitrate.clamp(MIN_BITRATE, MAX_BITRATE)
}

fn write_header(out: &mut Vec<u8>, pkt_type: u8, seq: u32, timestamp_us: u64, payload_len: u16) {
    out.push(MAGIC);
    out.push(pkt_type);
    out.extend_from_slice(&seq.to_le_bytes());
    out.extend_from_slice(&timestamp_us.to_le_bytes());
    out.extend_from_slice(&payload_len.to_le_bytes());
}

pub fn pack_opus_packet(
    seq: u32,
    timestamp_us: u64,
    payload: &[u8],
    prev_payload: Option<&[u8]>,
) -> Vec<u8> {
    let fec_total = prev_payload
        .map(|prev| HEADER_SIZE + payload.len() + 3 + prev.len())
        .unwrap_or(usize::MAX);

    let include_fec = prev_payload
        .filter(|prev| !prev.is_empty() && fec_total <= MAX_FEC_DATAGRAM_BYTES);

    let cap = HEADER_SIZE
        + payload.len()
        + include_fec.map(|p| 3 + p.len()).unwrap_or(0);
    let mut out = Vec::with_capacity(cap);
    write_header(&mut out, PKT_OPUS, seq, timestamp_us, payload.len() as u16);
    out.extend_from_slice(payload);

    if let Some(prev) = include_fec {
        out.push(1);
        out.extend_from_slice(&(prev.len() as u16).to_le_bytes());
        out.extend_from_slice(prev);
    }
    out
}

pub fn pack_pcm_packet(seq: u32, timestamp_us: u64, pcm_i16le: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(HEADER_SIZE + pcm_i16le.len());
    write_header(&mut out, PKT_PCM, seq, timestamp_us, pcm_i16le.len() as u16);
    out.extend_from_slice(pcm_i16le);
    out
}

/// Packs a Hi-Res 24-bit signed LE stereo PCM chunk with a 4-byte LE sample_rate sub-header.
pub fn pack_pcm24_packet(
    seq: u32,
    timestamp_us: u64,
    sample_rate: u32,
    pcm_i24le: &[u8],
) -> Vec<u8> {
    let payload_len = (4 + pcm_i24le.len()) as u16;
    let mut out = Vec::with_capacity(HEADER_SIZE + payload_len as usize);
    write_header(&mut out, PKT_PCM24, seq, timestamp_us, payload_len);
    out.extend_from_slice(&sample_rate.to_le_bytes());
    out.extend_from_slice(pcm_i24le);
    out
}

pub fn unpack_audio_packet(data: &[u8]) -> Result<DecodedPacket, String> {
    if data.len() < HEADER_SIZE {
        return Err(format!("Packet too short ({} < {})", data.len(), HEADER_SIZE));
    }
    if data[0] != MAGIC {
        return Err(format!("Invalid magic byte: 0x{:02X}", data[0]));
    }
    let pkt_type = data[1];
    let seq = u32::from_le_bytes(data[2..6].try_into().unwrap());
    let timestamp_us = u64::from_le_bytes(data[6..14].try_into().unwrap());
    let payload_len = u16::from_le_bytes(data[14..16].try_into().unwrap()) as usize;
    let payload_end = HEADER_SIZE + payload_len;
    if data.len() < payload_end {
        return Err(format!(
            "Truncated payload: expected {} bytes, got {}",
            payload_end,
            data.len()
        ));
    }

    let payload = data[HEADER_SIZE..payload_end].to_vec();
    let mut fec_payload = None;
    if pkt_type == PKT_OPUS && data.len() >= payload_end + 3 {
        let has_fec = data[payload_end];
        let fec_len = u16::from_le_bytes(data[payload_end + 1..payload_end + 3].try_into().unwrap()) as usize;
        let fec_start = payload_end + 3;
        if has_fec == 1 && fec_len > 0 && data.len() >= fec_start + fec_len {
            fec_payload = Some(data[fec_start..fec_start + fec_len].to_vec());
        }
    }

    Ok(DecodedPacket {
        pkt_type,
        seq,
        timestamp_us,
        payload,
        fec_payload,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn opus_packet_without_fec_roundtrip() {
        let pkt = pack_opus_packet(42, 123_456_789, &[1, 2, 3], None);
        assert_eq!(pkt.len(), HEADER_SIZE + 3);
        let decoded = unpack_audio_packet(&pkt).unwrap();
        assert_eq!(decoded.pkt_type, PKT_OPUS);
        assert_eq!(decoded.seq, 42);
        assert_eq!(decoded.timestamp_us, 123_456_789);
        assert_eq!(decoded.payload, vec![1, 2, 3]);
        assert_eq!(decoded.fec_payload, None);
    }

    #[test]
    fn opus_packet_with_fec_and_mtu_guard() {
        let cur = vec![b'A'; 200];
        let prev = vec![b'B'; 180];
        let pkt = pack_opus_packet(7, 999, &cur, Some(&prev));
        assert!(pkt.len() <= MAX_FEC_DATAGRAM_BYTES);
        let decoded = unpack_audio_packet(&pkt).unwrap();
        assert_eq!(decoded.payload, cur);
        assert_eq!(decoded.fec_payload, Some(prev.clone()));

        let huge = vec![b'C'; 1390];
        let pkt2 = pack_opus_packet(8, 1000, &huge, Some(&prev));
        let decoded2 = unpack_audio_packet(&pkt2).unwrap();
        assert_eq!(decoded2.payload, huge);
        assert_eq!(decoded2.fec_payload, None);
    }

    #[test]
    fn pcm_packet_roundtrip() {
        let pcm = vec![0x12u8, 0x34, 0x56, 0x78, 0x9A, 0xBC, 0xDE, 0xF0];
        let pkt = pack_pcm_packet(99, 5555, &pcm);
        let decoded = unpack_audio_packet(&pkt).unwrap();
        assert_eq!(decoded.pkt_type, PKT_PCM);
        assert_eq!(decoded.seq, 99);
        assert_eq!(decoded.payload, pcm);
        assert_eq!(decoded.fec_payload, None);
    }

    #[test]
    fn pcm24_hires_packet_roundtrip() {
        let pcm24 = vec![0x01u8, 0x02, 0x03, 0xFF, 0xFF, 0x7F];
        let pkt = pack_pcm24_packet(120, 7777, 192_000, &pcm24);
        let decoded = unpack_audio_packet(&pkt).unwrap();
        assert_eq!(decoded.pkt_type, PKT_PCM24);
        assert_eq!(decoded.seq, 120);
        let sr = u32::from_le_bytes(decoded.payload[0..4].try_into().unwrap());
        assert_eq!(sr, 192_000);
        assert_eq!(&decoded.payload[4..], pcm24.as_slice());
    }
}
