use std::collections::{HashMap, VecDeque};
use std::time::Instant;

use fdk_aac::enc::{AudioObjectType, BitRate, ChannelMode, Encoder, EncoderParams, Transport};
use parking_lot::Mutex;

pub const HLS_SAMPLE_RATE: u32 = 48_000;
pub const HLS_CHANNELS: usize = 2;
pub const AAC_FRAME_SAMPLES: usize = 1024;
pub const FRAMES_PER_SEGMENT: usize = 48; // ~1.024s per segment
pub const SEGMENT_SAMPLES: usize = AAC_FRAME_SAMPLES * FRAMES_PER_SEGMENT;
pub const SEGMENT_DURATION_SEC: f64 = SEGMENT_SAMPLES as f64 / HLS_SAMPLE_RATE as f64;
pub const ACTIVE_TTL_SEC: f64 = 20.0;

const PID_PAT: u16 = 0x0000;
const PID_PMT: u16 = 0x1000;
const PID_AUDIO: u16 = 0x0100;

fn create_aac_encoder() -> Result<Encoder, String> {
    Encoder::new(EncoderParams {
        bit_rate: BitRate::Cbr(256_000),
        sample_rate: HLS_SAMPLE_RATE,
        transport: Transport::Adts,
        channels: ChannelMode::Stereo,
        audio_object_type: AudioObjectType::Mpeg4LowComplexity,
    })
    .map_err(|e| format!("FDK-AAC init error: {e}"))
}

fn f32_to_i16_interleaved(stereo_f32: &[f32]) -> Vec<i16> {
    stereo_f32
        .iter()
        .map(|&s| (s * 32768.0).round().clamp(-32768.0, 32767.0) as i16)
        .collect()
}

pub struct AacStreamEncoder {
    encoder: Encoder,
    pending_i16: Vec<i16>,
}

impl AacStreamEncoder {
    pub fn new() -> Result<Self, String> {
        Ok(Self {
            encoder: create_aac_encoder()?,
            pending_i16: Vec::with_capacity(AAC_FRAME_SAMPLES * HLS_CHANNELS * 2),
        })
    }

    pub fn push_stereo_f32(&mut self, interleaved_f32: &[f32]) -> Vec<Vec<u8>> {
        self.pending_i16
            .extend(f32_to_i16_interleaved(interleaved_f32));
        let frame_i16_len = AAC_FRAME_SAMPLES * HLS_CHANNELS;
        let mut chunks = Vec::new();
        let mut out_buf = [0u8; 4096];

        while self.pending_i16.len() >= frame_i16_len {
            let input_slice: Vec<i16> = self.pending_i16.drain(..frame_i16_len).collect();
            if let Ok(info) = self.encoder.encode(&input_slice, &mut out_buf) {
                if info.output_size > 0 {
                    chunks.push(out_buf[..info.output_size].to_vec());
                }
            }
        }
        chunks
    }
}

fn mpeg_crc32(data: &[u8]) -> u32 {
    let mut crc: u32 = 0xFFFF_FFFF;
    for &byte in data {
        crc ^= (byte as u32) << 24;
        for _ in 0..8 {
            if (crc & 0x8000_0000) != 0 {
                crc = (crc << 1) ^ 0x04C1_1DB7;
            } else {
                crc <<= 1;
            }
        }
    }
    crc
}

fn write_ts_section(pid: u16, cc: &mut u8, section_body: &[u8], out: &mut Vec<u8>) {
    let mut pkt = [0xFFu8; 188];
    pkt[0] = 0x47;
    pkt[1] = 0x40 | ((pid >> 8) as u8 & 0x1F); // PUSI = 1
    pkt[2] = (pid & 0xFF) as u8;
    pkt[3] = 0x10 | (*cc & 0x0F); // payload only
    *cc = (*cc + 1) & 0x0F;

    pkt[4] = 0x00; // pointer_field
    let len = section_body.len();
    pkt[5..5 + len].copy_from_slice(section_body);
    let crc = mpeg_crc32(section_body);
    pkt[5 + len..5 + len + 4].copy_from_slice(&crc.to_be_bytes());
    out.extend_from_slice(&pkt);
}

fn build_pat_section() -> Vec<u8> {
    // section_length = 5 bytes header after length + 4 bytes program entry + 4 bytes CRC = 13
    vec![
        0x00, // table_id = PAT
        0xB0, 0x0D, // section_syntax_indicator=1, length=13
        0x00, 0x01, // transport_stream_id
        0xC1, // version=0, current_next=1
        0x00, // section_number
        0x00, // last_section_number
        0x00, 0x01, // program_number = 1
        0xE0 | ((PID_PMT >> 8) as u8 & 0x1F),
        (PID_PMT & 0xFF) as u8,
    ]
}

fn build_pmt_section() -> Vec<u8> {
    // section_length = 9 bytes after length + 5 bytes ES entry + 4 bytes CRC = 18 (0x12)
    vec![
        0x02, // table_id = PMT
        0xB0, 0x12, // section_syntax_indicator=1, length=18
        0x00, 0x01, // program_number = 1
        0xC1, // version=0, current_next=1
        0x00, 0x00, // section_number, last_section_number
        0xE0 | ((PID_AUDIO >> 8) as u8 & 0x1F),
        (PID_AUDIO & 0xFF) as u8, // PCR_PID = PID_AUDIO
        0xF0, 0x00, // program_info_length = 0
        0x0F, // stream_type = 0x0F (ISO/IEC 13818-7 ADTS AAC)
        0xE0 | ((PID_AUDIO >> 8) as u8 & 0x1F),
        (PID_AUDIO & 0xFF) as u8,
        0xF0, 0x00, // ES_info_length = 0
    ]
}

fn write_pts_bytes(pts_90k: u64, dst: &mut [u8; 5]) {
    let p = pts_90k & 0x1_FFFF_FFFF;
    dst[0] = 0x21 | (((p >> 29) as u8) & 0x0E);
    dst[1] = ((p >> 22) & 0xFF) as u8;
    dst[2] = 0x01 | (((p >> 14) as u8) & 0xFE);
    dst[3] = ((p >> 7) & 0xFF) as u8;
    dst[4] = 0x01 | (((p << 1) as u8) & 0xFE);
}

fn write_pcr_bytes(pcr_base_90k: u64, dst: &mut [u8; 6]) {
    let base = pcr_base_90k & 0x1_FFFF_FFFF;
    dst[0] = ((base >> 25) & 0xFF) as u8;
    dst[1] = ((base >> 17) & 0xFF) as u8;
    dst[2] = ((base >> 9) & 0xFF) as u8;
    dst[3] = ((base >> 1) & 0xFF) as u8;
    dst[4] = (((base & 0x01) as u8) << 7) | 0x7E;
    dst[5] = 0x00;
}

fn build_pes_packet(adts_frame: &[u8], pts_90k: u64) -> Vec<u8> {
    let pes_len = 8 + adts_frame.len();
    let pes_len_u16 = if pes_len <= 0xFFFF { pes_len as u16 } else { 0 };
    let mut pes = Vec::with_capacity(14 + adts_frame.len());
    pes.extend_from_slice(&[0x00, 0x00, 0x01, 0xC0]);
    pes.extend_from_slice(&pes_len_u16.to_be_bytes());
    pes.push(0x84); // '10', data_alignment_indicator=1
    pes.push(0x80); // PTS present
    pes.push(0x05); // PES header data length = 5
    let mut pts_bytes = [0u8; 5];
    write_pts_bytes(pts_90k, &mut pts_bytes);
    pes.extend_from_slice(&pts_bytes);
    pes.extend_from_slice(adts_frame);
    pes
}

fn write_audio_pes_ts(
    pes: &[u8],
    cc: &mut u8,
    include_pcr: Option<u64>,
    out: &mut Vec<u8>,
) {
    let mut offset = 0usize;
    let mut first = true;

    while offset < pes.len() {
        let mut pkt = [0xFFu8; 188];
        pkt[0] = 0x47;
        pkt[1] = (if first { 0x40 } else { 0x00 }) | ((PID_AUDIO >> 8) as u8 & 0x1F);
        pkt[2] = (PID_AUDIO & 0xFF) as u8;

        let pcr_val = if first { include_pcr } else { None };
        first = false;

        let remaining = pes.len() - offset;
        let max_payload = if pcr_val.is_some() { 184 - 8 } else { 184 };

        if remaining >= max_payload && pcr_val.is_none() {
            pkt[3] = 0x10 | (*cc & 0x0F);
            *cc = (*cc + 1) & 0x0F;
            pkt[4..188].copy_from_slice(&pes[offset..offset + 184]);
            offset += 184;
        } else if let Some(pcr_90k) = pcr_val {
            let take = remaining.min(176);
            let stuff_needed = 176 - take;
            let adapt_len = 7 + stuff_needed; // 1 flags byte + 6 PCR bytes + stuffing
            pkt[3] = 0x30 | (*cc & 0x0F);
            *cc = (*cc + 1) & 0x0F;
            pkt[4] = adapt_len as u8;
            pkt[5] = 0x10; // PCR_flag
            let mut pcr = [0u8; 6];
            write_pcr_bytes(pcr_90k, &mut pcr);
            pkt[6..12].copy_from_slice(&pcr);
            // bytes 12..(12 + stuff_needed) stay 0xFF
            let payload_start = 5 + adapt_len;
            pkt[payload_start..188].copy_from_slice(&pes[offset..offset + take]);
            offset += take;
        } else {
            // Adaptation field stuffing for short tail
            let stuff_total = 184 - remaining;
            pkt[3] = 0x30 | (*cc & 0x0F);
            *cc = (*cc + 1) & 0x0F;
            pkt[4] = (stuff_total - 1) as u8;
            if stuff_total >= 2 {
                pkt[5] = 0x00;
            }
            let payload_start = 4 + stuff_total;
            pkt[payload_start..188].copy_from_slice(&pes[offset..]);
            offset = pes.len();
        }
        out.extend_from_slice(&pkt);
    }
}

struct HlsState {
    segments: VecDeque<(u64, f64, Vec<u8>)>,
    seg_map: HashMap<u64, Vec<u8>>,
    pending_f32: Vec<f32>,
    seq: u64,
    base_sample_pts: u64,
    last_access: Option<Instant>,
    encoder: Encoder,
}

pub struct LiveHlsMuxer {
    inner: Mutex<HlsState>,
}

impl LiveHlsMuxer {
    pub fn new() -> Self {
        let encoder = create_aac_encoder().expect("Failed to initialize FDK-AAC encoder");
        Self {
            inner: Mutex::new(HlsState {
                segments: VecDeque::with_capacity(8),
                seg_map: HashMap::new(),
                pending_f32: Vec::with_capacity(SEGMENT_SAMPLES * HLS_CHANNELS * 2),
                seq: 1,
                base_sample_pts: 0,
                last_access: None,
                encoder,
            }),
        }
    }

    pub fn is_active(&self) -> bool {
        let guard = self.inner.lock();
        Self::is_active_locked(&guard)
    }

    fn is_active_locked(state: &HlsState) -> bool {
        match state.last_access {
            Some(t) => t.elapsed().as_secs_f64() < ACTIVE_TTL_SEC,
            None => false,
        }
    }

    pub fn touch(&self) {
        let mut state = self.inner.lock();
        state.last_access = Some(Instant::now());
        if state.segments.len() < 2 {
            let silence = vec![0.0f32; SEGMENT_SAMPLES * HLS_CHANNELS];
            while state.segments.len() < 2 {
                Self::append_segment_locked(&mut state, &silence);
            }
        }
    }

    pub fn push_pcm(&self, stereo_f32_interleaved: &[f32]) {
        let mut state = self.inner.lock();
        if !Self::is_active_locked(&state) {
            return;
        }
        state.pending_f32.extend_from_slice(stereo_f32_interleaved);
        let needed_len = SEGMENT_SAMPLES * HLS_CHANNELS;
        while state.pending_f32.len() >= needed_len {
            let chunk: Vec<f32> = state.pending_f32.drain(..needed_len).collect();
            Self::append_segment_locked(&mut state, &chunk);
        }
    }

    fn append_segment_locked(state: &mut HlsState, stereo_f32: &[f32]) {
        let base_pts = state.base_sample_pts;
        let ts_bytes = Self::encode_segment(&mut state.encoder, stereo_f32, base_pts);
        let seq = state.seq;
        state.seq += 1;
        state.base_sample_pts += SEGMENT_SAMPLES as u64;

        if state.segments.len() >= 8 {
            if let Some((old_seq, _, _)) = state.segments.pop_front() {
                state.seg_map.remove(&old_seq);
            }
        }
        state
            .segments
            .push_back((seq, SEGMENT_DURATION_SEC, ts_bytes.clone()));
        state.seg_map.insert(seq, ts_bytes);
    }

    fn encode_segment(encoder: &mut Encoder, stereo_f32: &[f32], base_sample_pts: u64) -> Vec<u8> {
        let pcm_i16 = f32_to_i16_interleaved(stereo_f32);
        let mut ts = Vec::with_capacity(64 * 1024);
        let mut pat_cc = 0u8;
        let mut pmt_cc = 0u8;
        let mut aud_cc = 0u8;

        write_ts_section(PID_PAT, &mut pat_cc, &build_pat_section(), &mut ts);
        write_ts_section(PID_PMT, &mut pmt_cc, &build_pmt_section(), &mut ts);

        let frame_i16_len = AAC_FRAME_SAMPLES * HLS_CHANNELS;
        let mut aac_buf = [0u8; 4096];

        for i in 0..FRAMES_PER_SEGMENT {
            let start = i * frame_i16_len;
            let frame_slice = &pcm_i16[start..start + frame_i16_len];
            if let Ok(info) = encoder.encode(frame_slice, &mut aac_buf) {
                if info.output_size > 0 {
                    let sample_pts = base_sample_pts + (i * AAC_FRAME_SAMPLES) as u64;
                    let pts_90k = (sample_pts * 90_000) / HLS_SAMPLE_RATE as u64;
                    let pes = build_pes_packet(&aac_buf[..info.output_size], pts_90k);
                    let include_pcr = if i == 0 { Some(pts_90k) } else { None };
                    write_audio_pes_ts(&pes, &mut aud_cc, include_pcr, &mut ts);
                }
            }
        }
        ts
    }

    pub fn render_playlist(&self) -> String {
        self.touch();
        let state = self.inner.lock();
        let len = state.segments.len();
        let skip = len.saturating_sub(4);
        let window: Vec<_> = state.segments.iter().skip(skip).collect();
        let first_seq = window.first().map(|s| s.0).unwrap_or(1);

        let mut lines = vec![
            "#EXTM3U".to_string(),
            "#EXT-X-VERSION:3".to_string(),
            "#EXT-X-TARGETDURATION:2".to_string(),
            format!("#EXT-X-MEDIA-SEQUENCE:{first_seq}"),
        ];
        for (seq, dur, _) in window {
            lines.push(format!("#EXTINF:{dur:.3},"));
            lines.push(format!("/hls/seg_{seq}.ts"));
        }
        lines.join("\n") + "\n"
    }

    pub fn get_segment(&self, seq_id: u64) -> Option<Vec<u8>> {
        let mut state = self.inner.lock();
        state.last_access = Some(Instant::now());
        state.seg_map.get(&seq_id).cloned()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hls_muxer_produces_valid_mpegts_segments() {
        let muxer = LiveHlsMuxer::new();
        let playlist = muxer.render_playlist();
        assert!(playlist.contains("#EXTM3U"));
        let seg_line = playlist
            .lines()
            .find(|l| l.starts_with("/hls/seg_"))
            .expect("missing segment line");
        let seq: u64 = seg_line
            .trim_start_matches("/hls/seg_")
            .trim_end_matches(".ts")
            .parse()
            .unwrap();
        let seg = muxer.get_segment(seq).expect("segment missing");
        assert!(seg.len() > 188);
        assert_eq!(seg.len() % 188, 0);
        assert_eq!(seg[0], 0x47);
        // Check third TS packet (index 2) is audio PID 0x0100 with PES start code
        assert_eq!(seg[376], 0x47);
        assert_eq!(((seg[377] as u16 & 0x1F) << 8) | seg[378] as u16, PID_AUDIO);
    }

    #[test]
    fn aac_stream_encoder_produces_adts_frames() {
        let mut enc = AacStreamEncoder::new().unwrap();
        let mut pcm = Vec::with_capacity(4096 * 2);
        for i in 0..4096 {
            let s = (2.0 * std::f32::consts::PI * 440.0 * (i as f32) / 48000.0).sin() * 0.25;
            pcm.push(s);
            pcm.push(s);
        }
        let chunks = enc.push_stereo_f32(&pcm);
        assert!(!chunks.is_empty());
        assert_eq!(chunks[0][0], 0xFF);
        assert_eq!(chunks[0][1] & 0xF0, 0xF0);
    }
}
