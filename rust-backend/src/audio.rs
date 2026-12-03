use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use bytes::Bytes;
use opus_rs::{Application, OpusEncoder};
use parking_lot::Mutex;
use serde::Serialize;
use tokio::sync::broadcast;
use tracing::{info, warn};
use windows::core::GUID;
use windows::Win32::Devices::FunctionDiscovery::PKEY_Device_FriendlyName;
use windows::Win32::Foundation::{CloseHandle, HANDLE, WAIT_OBJECT_0};
use windows::Win32::Media::Audio::{
    eConsole, eRender, IAudioCaptureClient, IAudioClient, IMMDevice, IMMDeviceEnumerator,
    MMDeviceEnumerator, AUDCLNT_BUFFERFLAGS_SILENT, AUDCLNT_SHAREMODE_SHARED,
    AUDCLNT_STREAMFLAGS_EVENTCALLBACK, AUDCLNT_STREAMFLAGS_LOOPBACK, DEVICE_STATE_ACTIVE,
    WAVEFORMATEX, WAVEFORMATEXTENSIBLE,
};
use windows::Win32::Media::KernelStreaming::KSDATAFORMAT_SUBTYPE_PCM;
use windows::Win32::Media::{timeBeginPeriod, timeEndPeriod};
use windows::Win32::System::Com::StructuredStorage::{PropVariantClear, PropVariantToBSTR};
use windows::Win32::System::Com::{
    CoCreateInstance, CoTaskMemFree, CLSCTX_ALL, STGM_READ,
};
use windows::Win32::System::Threading::{CreateEventW, WaitForSingleObject};

use crate::hls::{AacStreamEncoder, LiveHlsMuxer};
use crate::media::ComGuard;
use crate::protocol::{
    clamp_bitrate, pack_opus_packet, pack_pcm24_packet, pack_pcm_packet, Codec, LatencyMode,
    TARGET_CHANNELS, TARGET_SAMPLE_RATE,
};

const KSDATAFORMAT_SUBTYPE_IEEE_FLOAT: GUID =
    GUID::from_u128(0x00000003_0000_0010_8000_00aa00389b71);
const WAVE_FORMAT_PCM_TAG: u16 = 1;
const WAVE_FORMAT_IEEE_FLOAT_TAG: u16 = 3;
const WAVE_FORMAT_EXTENSIBLE_TAG: u16 = 0xFFFE;

#[derive(Debug, Clone, Serialize)]
pub struct AudioDeviceInfo {
    pub index: usize,
    pub name: String,
    pub sample_rate: u32,
    pub channels: u16,
    pub is_default: bool,
}

#[derive(Debug, Clone)]
struct EngineConfig {
    codec: Codec,
    bitrate: i32,
    latency_mode: LatencyMode,
    device_index: Option<usize>,
    active_device_index: usize,
    active_device_name: String,
    active_sample_rate: u32,
}

#[derive(Debug, Clone, Copy)]
struct CaptureFormat {
    sample_rate: u32,
    channels: u16,
    bits_per_sample: u16,
    is_float: bool,
}

struct WinTimerGuard(bool);
impl WinTimerGuard {
    fn acquire() -> Self {
        unsafe { Self(timeBeginPeriod(1) == 0) }
    }
}
impl Drop for WinTimerGuard {
    fn drop(&mut self) {
        if self.0 {
            unsafe {
                timeEndPeriod(1);
            }
        }
    }
}

struct EventHandleGuard(HANDLE);
impl Drop for EventHandleGuard {
    fn drop(&mut self) {
        if !self.0.is_invalid() {
            unsafe {
                let _ = CloseHandle(self.0);
            }
        }
    }
}

pub struct AudioEngine {
    config: Arc<Mutex<EngineConfig>>,
    config_version: Arc<AtomicU64>,
    device_switch_version: Arc<AtomicU64>,
    streaming: Arc<AtomicBool>,
    running: Arc<AtomicBool>,
    tx_bytes_window: Arc<AtomicU64>,
    actual_kbps_x10: Arc<AtomicU64>,
    levels: Arc<Mutex<(f32, f32)>>,
    wire_tx: broadcast::Sender<Bytes>,
    aac_tx: broadcast::Sender<Bytes>,
    pub hls: Arc<LiveHlsMuxer>,
    capture_thread: Mutex<Option<JoinHandle<()>>>,
}

impl AudioEngine {
    pub fn new() -> Arc<Self> {
        let (wire_tx, _) = broadcast::channel(512);
        let (aac_tx, _) = broadcast::channel(128);
        Arc::new(Self {
            config: Arc::new(Mutex::new(EngineConfig {
                codec: Codec::Opus,
                bitrate: 128_000,
                latency_mode: LatencyMode::Auto,
                device_index: None,
                active_device_index: 0,
                active_device_name: "No Device".to_string(),
                active_sample_rate: TARGET_SAMPLE_RATE,
            })),
            config_version: Arc::new(AtomicU64::new(1)),
            device_switch_version: Arc::new(AtomicU64::new(1)),
            streaming: Arc::new(AtomicBool::new(true)),
            running: Arc::new(AtomicBool::new(false)),
            tx_bytes_window: Arc::new(AtomicU64::new(0)),
            actual_kbps_x10: Arc::new(AtomicU64::new(0)),
            levels: Arc::new(Mutex::new((0.0, 0.0))),
            wire_tx,
            aac_tx,
            hls: Arc::new(LiveHlsMuxer::new()),
            capture_thread: Mutex::new(None),
        })
    }

    pub fn subscribe_wire(&self) -> broadcast::Receiver<Bytes> {
        self.wire_tx.subscribe()
    }

    pub fn subscribe_aac(&self) -> broadcast::Receiver<Bytes> {
        self.aac_tx.subscribe()
    }

    pub fn codec(&self) -> Codec {
        self.config.lock().codec
    }

    pub fn bitrate(&self) -> i32 {
        self.config.lock().bitrate
    }

    pub fn latency_mode(&self) -> LatencyMode {
        self.config.lock().latency_mode
    }

    pub fn frame_ms(&self) -> u32 {
        self.config.lock().latency_mode.frame_ms()
    }

    pub fn stream_sample_rate(&self) -> u32 {
        let cfg = self.config.lock();
        if cfg.codec == Codec::Pcm24 {
            cfg.active_sample_rate.clamp(44_100, 192_000)
        } else {
            TARGET_SAMPLE_RATE
        }
    }

    pub fn streaming(&self) -> bool {
        self.streaming.load(Ordering::Relaxed)
    }

    pub fn device_info(&self) -> (usize, String) {
        let cfg = self.config.lock();
        (cfg.active_device_index, cfg.active_device_name.clone())
    }

    pub fn levels(&self) -> (f32, f32) {
        *self.levels.lock()
    }

    /// Measured real-time encoded stream bitrate in kbps (0.0ms latency overhead).
    pub fn actual_kbps(&self) -> f32 {
        (self.actual_kbps_x10.load(Ordering::Relaxed) as f32) / 10.0
    }

    pub fn set_codec(&self, codec_str: &str) -> Result<Codec, String> {
        let codec = Codec::parse(codec_str).ok_or_else(|| format!("Unsupported codec: {codec_str}"))?;
        let mut cfg = self.config.lock();
        if cfg.codec != codec {
            cfg.codec = codec;
            self.config_version.fetch_add(1, Ordering::Release);
        }
        Ok(codec)
    }

    pub fn set_bitrate(&self, bitrate: i32) -> i32 {
        let clamped = clamp_bitrate(bitrate);
        let mut cfg = self.config.lock();
        if cfg.bitrate != clamped {
            cfg.bitrate = clamped;
            self.config_version.fetch_add(1, Ordering::Release);
        }
        clamped
    }

    pub fn set_latency_mode(&self, mode_str: &str) -> Result<LatencyMode, String> {
        let mode =
            LatencyMode::parse(mode_str).ok_or_else(|| format!("Unknown latency mode: {mode_str}"))?;
        let mut cfg = self.config.lock();
        if cfg.latency_mode != mode {
            cfg.latency_mode = mode;
            self.config_version.fetch_add(1, Ordering::Release);
        }
        Ok(mode)
    }

    pub fn set_streaming(&self, enabled: bool) {
        self.streaming.store(enabled, Ordering::Release);
    }

    pub fn switch_device(&self, index: usize) {
        {
            let mut cfg = self.config.lock();
            cfg.device_index = Some(index);
        }
        self.device_switch_version.fetch_add(1, Ordering::Release);
    }

    pub fn start(&self) {
        if self.running.swap(true, Ordering::AcqRel) {
            return;
        }
        let config = Arc::clone(&self.config);
        let config_version = Arc::clone(&self.config_version);
        let device_switch_version = Arc::clone(&self.device_switch_version);
        let streaming = Arc::clone(&self.streaming);
        let running = Arc::clone(&self.running);
        let tx_bytes_window = Arc::clone(&self.tx_bytes_window);
        let actual_kbps_x10 = Arc::clone(&self.actual_kbps_x10);
        let levels = Arc::clone(&self.levels);
        let wire_tx = self.wire_tx.clone();
        let aac_tx = self.aac_tx.clone();
        let hls = Arc::clone(&self.hls);

        let handle = thread::Builder::new()
            .name("wasapi-capture".to_string())
            .spawn(move || {
                capture_worker(
                    config,
                    config_version,
                    device_switch_version,
                    streaming,
                    running,
                    tx_bytes_window,
                    actual_kbps_x10,
                    levels,
                    wire_tx,
                    aac_tx,
                    hls,
                );
            })
            .expect("Failed to spawn WASAPI capture thread");

        *self.capture_thread.lock() = Some(handle);
    }

    pub fn stop(&self) {
        self.running.store(false, Ordering::Release);
        if let Some(handle) = self.capture_thread.lock().take() {
            let _ = handle.join();
        }
    }

    pub fn list_loopback_devices(&self) -> Vec<AudioDeviceInfo> {
        let _com = ComGuard::init_mta();
        enumerate_render_devices().into_iter().map(|(info, _)| info).collect()
    }
}

impl Drop for AudioEngine {
    fn drop(&mut self) {
        self.stop();
    }
}

fn read_device_name(device: &IMMDevice) -> String {
    unsafe {
        if let Ok(store) = device.OpenPropertyStore(STGM_READ) {
            if let Ok(mut pv) = store.GetValue(&PKEY_Device_FriendlyName) {
                let s = PropVariantToBSTR(&pv)
                    .map(|b| b.to_string())
                    .unwrap_or_default();
                let _ = PropVariantClear(&mut pv);
                if !s.is_empty() {
                    return s;
                }
            }
        }
        device
            .GetId()
            .map(|id| id.to_string().unwrap_or_else(|_| "Audio Device".to_string()))
            .unwrap_or_else(|_| "Audio Device".to_string())
    }
}

fn parse_wave_format(fmt_ptr: *const WAVEFORMATEX) -> CaptureFormat {
    unsafe {
        let wfx = &*fmt_ptr;
        let tag = wfx.wFormatTag;
        let channels = wfx.nChannels.max(1);
        let sample_rate = wfx.nSamplesPerSec.max(8000);
        let bits = wfx.wBitsPerSample.max(16);

        let is_float = if tag == WAVE_FORMAT_IEEE_FLOAT_TAG {
            true
        } else if tag == WAVE_FORMAT_PCM_TAG {
            false
        } else if tag == WAVE_FORMAT_EXTENSIBLE_TAG {
            let ext = &*(fmt_ptr as *const WAVEFORMATEXTENSIBLE);
            let sub = ext.SubFormat;
            if sub == KSDATAFORMAT_SUBTYPE_IEEE_FLOAT {
                true
            } else if sub == KSDATAFORMAT_SUBTYPE_PCM {
                false
            } else {
                bits == 32
            }
        } else {
            bits == 32
        };

        CaptureFormat {
            sample_rate,
            channels,
            bits_per_sample: bits,
            is_float,
        }
    }
}

fn inspect_device_format(device: &IMMDevice) -> (u32, u16) {
    unsafe {
        if let Ok(client) = device.Activate::<IAudioClient>(CLSCTX_ALL, None) {
            if let Ok(fmt_ptr) = client.GetMixFormat() {
                let fmt = parse_wave_format(fmt_ptr);
                CoTaskMemFree(Some(fmt_ptr as *const _));
                return (fmt.sample_rate, fmt.channels);
            }
        }
        (TARGET_SAMPLE_RATE, TARGET_CHANNELS)
    }
}

fn enumerate_render_devices() -> Vec<(AudioDeviceInfo, IMMDevice)> {
    let mut result = Vec::new();
    unsafe {
        let Ok(enumerator): Result<IMMDeviceEnumerator, _> =
            CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)
        else {
            return result;
        };

        let default_id = enumerator
            .GetDefaultAudioEndpoint(eRender, eConsole)
            .ok()
            .and_then(|d| d.GetId().ok())
            .and_then(|p| p.to_string().ok());

        let Ok(collection) = enumerator.EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE) else {
            return result;
        };
        let count = collection.GetCount().unwrap_or(0);
        for i in 0..count {
            if let Ok(dev) = collection.Item(i) {
                let dev_id = dev
                    .GetId()
                    .ok()
                    .and_then(|p| p.to_string().ok())
                    .unwrap_or_default();
                let is_default = default_id.as_deref() == Some(dev_id.as_str());
                let name = format!("{} [Loopback]", read_device_name(&dev));
                let (sample_rate, channels) = inspect_device_format(&dev);
                result.push((
                    AudioDeviceInfo {
                        index: i as usize,
                        name,
                        sample_rate,
                        channels,
                        is_default,
                    },
                    dev,
                ));
            }
        }
    }
    result
}

struct OpenedLoopback {
    client: IAudioClient,
    capture: IAudioCaptureClient,
    format: CaptureFormat,
    event: Option<EventHandleGuard>,
    index: usize,
    device_id: String,
    name: String,
}

fn get_default_render_device_id() -> Option<String> {
    unsafe {
        let enumerator: IMMDeviceEnumerator =
            CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL).ok()?;
        let dev = enumerator
            .GetDefaultAudioEndpoint(eRender, eConsole)
            .ok()?;
        dev.GetId().ok()?.to_string().ok()
    }
}

fn open_loopback(requested_index: Option<usize>) -> Result<OpenedLoopback, String> {
    let devices = enumerate_render_devices();
    let (info, device) = if let Some(idx) = requested_index {
        devices
            .into_iter()
            .find(|(d, _)| d.index == idx)
            .ok_or_else(|| format!("Loopback device index {idx} not found"))?
    } else {
        devices
            .iter()
            .find(|(d, _)| d.is_default)
            .cloned()
            .or_else(|| devices.into_iter().next())
            .ok_or_else(|| "No active WASAPI render endpoint found".to_string())?
    };

    let device_id = unsafe {
        device
            .GetId()
            .ok()
            .and_then(|p| p.to_string().ok())
            .unwrap_or_default()
    };

    unsafe {
        let mut client: IAudioClient = device
            .Activate(CLSCTX_ALL, None)
            .map_err(|e| format!("Activate IAudioClient failed: {e}"))?;

        let fmt_ptr = client
            .GetMixFormat()
            .map_err(|e| format!("GetMixFormat failed: {e}"))?;
        let cap_fmt = parse_wave_format(fmt_ptr);

        // Try minimum-period event-driven loopback (hns_duration = 0, fallback 10ms)
        let mut event_guard: Option<EventHandleGuard> = None;
        let hns_default = 100_000i64;
        let mut event_init = client.Initialize(
            AUDCLNT_SHAREMODE_SHARED,
            AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK,
            0,
            0,
            fmt_ptr,
            None,
        );
        if event_init.is_err() {
            client = device
                .Activate(CLSCTX_ALL, None)
                .map_err(|e| format!("Reactivate IAudioClient failed: {e}"))?;
            event_init = client.Initialize(
                AUDCLNT_SHAREMODE_SHARED,
                AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK,
                hns_default,
                0,
                fmt_ptr,
                None,
            );
        }

        if event_init.is_ok() {
            if let Ok(ev) = CreateEventW(None, false, false, None) {
                if client.SetEventHandle(ev).is_ok() {
                    event_guard = Some(EventHandleGuard(ev));
                } else {
                    let _ = CloseHandle(ev);
                }
            }
        }

        if event_guard.is_none() && event_init.is_err() {
            // Reactivate cleanly for standard loopback polling fallback
            client = device
                .Activate(CLSCTX_ALL, None)
                .map_err(|e| format!("Reactivate IAudioClient failed: {e}"))?;
            client
                .Initialize(
                    AUDCLNT_SHAREMODE_SHARED,
                    AUDCLNT_STREAMFLAGS_LOOPBACK,
                    hns_default,
                    0,
                    fmt_ptr,
                    None,
                )
                .map_err(|e| format!("Loopback Initialize failed: {e}"))?;
        }

        CoTaskMemFree(Some(fmt_ptr as *const _));

        let capture: IAudioCaptureClient = client
            .GetService()
            .map_err(|e| format!("GetService IAudioCaptureClient failed: {e}"))?;

        client
            .Start()
            .map_err(|e| format!("IAudioClient Start failed: {e}"))?;

        info!(
            "Opened WASAPI loopback [{}] {} ({}Hz, {}ch, {}bit, float={}, event={})",
            info.index,
            info.name,
            cap_fmt.sample_rate,
            cap_fmt.channels,
            cap_fmt.bits_per_sample,
            cap_fmt.is_float,
            event_guard.is_some()
        );

        Ok(OpenedLoopback {
            client,
            capture,
            format: cap_fmt,
            event: event_guard,
            index: info.index,
            device_id,
            name: info.name,
        })
    }
}

fn convert_to_stereo_f32(raw: &[u8], frames: usize, fmt: CaptureFormat) -> Vec<f32> {
    let ch = fmt.channels as usize;
    let bytes_per_sample = (fmt.bits_per_sample / 8).max(1) as usize;
    let total_samples = frames * ch;
    let mut multi = Vec::with_capacity(total_samples);

    if fmt.is_float && bytes_per_sample == 4 {
        for chunk in raw.chunks_exact(4).take(total_samples) {
            multi.push(f32::from_le_bytes(chunk.try_into().unwrap()));
        }
    } else if !fmt.is_float && bytes_per_sample == 2 {
        for chunk in raw.chunks_exact(2).take(total_samples) {
            let v = i16::from_le_bytes(chunk.try_into().unwrap());
            multi.push(v as f32 / 32768.0);
        }
    } else if !fmt.is_float && bytes_per_sample == 3 {
        for chunk in raw.chunks_exact(3).take(total_samples) {
            let sign = if chunk[2] & 0x80 != 0 { 0xFFu8 } else { 0x00u8 };
            let v = i32::from_le_bytes([chunk[0], chunk[1], chunk[2], sign]);
            multi.push(v as f32 / 8_388_608.0);
        }
    } else if !fmt.is_float && bytes_per_sample == 4 {
        for chunk in raw.chunks_exact(4).take(total_samples) {
            let v = i32::from_le_bytes(chunk.try_into().unwrap());
            multi.push(v as f32 / 2_147_483_648.0);
        }
    }

    let actual_frames = multi.len() / ch;
    let mut stereo = Vec::with_capacity(actual_frames * 2);

    for f in 0..actual_frames {
        let base = f * ch;
        match ch {
            1 => {
                let s = multi[base];
                stereo.push(s);
                stereo.push(s);
            }
            2 => {
                stereo.push(multi[base]);
                stereo.push(multi[base + 1]);
            }
            _ => {
                let mut l = multi[base];
                let mut r = multi[base + 1];
                if ch >= 3 {
                    let c = 0.7071 * multi[base + 2];
                    l += c;
                    r += c;
                }
                if ch >= 6 {
                    l += 0.5 * multi[base + 4];
                    r += 0.5 * multi[base + 5];
                } else if ch >= 5 {
                    l += 0.5 * multi[base + 3];
                    r += 0.5 * multi[base + 4];
                }
                if ch >= 8 {
                    l += 0.5 * multi[base + 6];
                    r += 0.5 * multi[base + 7];
                }
                stereo.push(l.clamp(-1.0, 1.0));
                stereo.push(r.clamp(-1.0, 1.0));
            }
        }
    }
    stereo
}

struct LinearResampler {
    in_rate: u32,
    phase: f64,
    prev_l: f32,
    prev_r: f32,
    initialized: bool,
}

impl LinearResampler {
    fn new(in_rate: u32) -> Self {
        Self {
            in_rate,
            phase: 0.0,
            prev_l: 0.0,
            prev_r: 0.0,
            initialized: false,
        }
    }

    fn push(&mut self, stereo_in: &[f32], out: &mut VecDeque<f32>) {
        if self.in_rate == TARGET_SAMPLE_RATE || stereo_in.len() < 2 {
            out.extend(stereo_in.iter().copied());
            return;
        }
        let in_frames = stereo_in.len() / 2;
        if !self.initialized {
            self.prev_l = stereo_in[0];
            self.prev_r = stereo_in[1];
            self.initialized = true;
        }
        let step = self.in_rate as f64 / TARGET_SAMPLE_RATE as f64;
        while self.phase < in_frames as f64 {
            let idx = self.phase.floor() as isize;
            let frac = (self.phase - (idx as f64)) as f32;
            let (l0, r0) = if idx <= 0 {
                (self.prev_l, self.prev_r)
            } else {
                let u = (idx - 1) as usize;
                (stereo_in[u * 2], stereo_in[u * 2 + 1])
            };
            let u1 = (idx.max(0) as usize).min(in_frames - 1);
            let (l1, r1) = (stereo_in[u1 * 2], stereo_in[u1 * 2 + 1]);
            out.push_back(l0 + (l1 - l0) * frac);
            out.push_back(r0 + (r1 - r0) * frac);
            self.phase += step;
        }
        self.phase -= in_frames as f64;
        self.prev_l = stereo_in[(in_frames - 1) * 2];
        self.prev_r = stereo_in[(in_frames - 1) * 2 + 1];
    }
}

fn new_opus_encoder(bitrate: i32) -> OpusEncoder {
    let mut enc = OpusEncoder::new(
        TARGET_SAMPLE_RATE as i32,
        TARGET_CHANNELS as usize,
        Application::RestrictedLowDelay,
    )
    .expect("Failed to create pure-Rust OpusEncoder");
    enc.bitrate_bps = clamp_bitrate(bitrate);
    enc.complexity = 6;
    enc
}

#[allow(clippy::too_many_arguments)]
fn capture_worker(
    config: Arc<Mutex<EngineConfig>>,
    config_version: Arc<AtomicU64>,
    device_switch_version: Arc<AtomicU64>,
    streaming: Arc<AtomicBool>,
    running: Arc<AtomicBool>,
    tx_bytes_window: Arc<AtomicU64>,
    actual_kbps_x10: Arc<AtomicU64>,
    levels: Arc<Mutex<(f32, f32)>>,
    wire_tx: broadcast::Sender<Bytes>,
    aac_tx: broadcast::Sender<Bytes>,
    hls: Arc<LiveHlsMuxer>,
) {
    let _com = ComGuard::init_mta();
    let _timer = WinTimerGuard::acquire();

    let mut cur_cfg = config.lock().clone();
    let mut last_cfg_ver = config_version.load(Ordering::Acquire);
    let mut last_dev_ver = device_switch_version.load(Ordering::Acquire);

    let mut loopback = match open_loopback(cur_cfg.device_index) {
        Ok(lb) => {
            let mut guard = config.lock();
            guard.active_device_index = lb.index;
            guard.active_device_name = lb.name.clone();
            guard.active_sample_rate = lb.format.sample_rate;
            Some(lb)
        }
        Err(e) => {
            warn!("Could not open default loopback stream: {e}");
            None
        }
    };

    let mut resampler = LinearResampler::new(
        loopback
            .as_ref()
            .map(|l| l.format.sample_rate)
            .unwrap_or(TARGET_SAMPLE_RATE),
    );
    let mut ring: VecDeque<f32> = VecDeque::with_capacity(TARGET_SAMPLE_RATE as usize / 10 * 2);
    let mut opus_enc = new_opus_encoder(cur_cfg.bitrate);
    let mut aac_enc: Option<AacStreamEncoder> = None;
    let mut prev_opus_payload: Option<Vec<u8>> = None;
    let mut seq: u32 = 0;
    let start_instant = Instant::now();
    let mut last_emit = Instant::now();
    let mut last_reopen_attempt = Instant::now();
    let mut last_default_check = Instant::now();
    let mut last_bps_sample = Instant::now();
    let mut opus_out_buf = [0u8; 4000];

    while running.load(Ordering::Acquire) {
        let ver = config_version.load(Ordering::Acquire);
        if ver != last_cfg_ver {
            last_cfg_ver = ver;
            let new_cfg = config.lock().clone();
            if new_cfg.codec != cur_cfg.codec || new_cfg.latency_mode != cur_cfg.latency_mode {
                // Reset Opus encoder and ring cleanly when switching codec/Hi-Res or frame size
                opus_enc = new_opus_encoder(new_cfg.bitrate);
                prev_opus_payload = None;
                if new_cfg.codec != cur_cfg.codec {
                    ring.clear();
                    resampler = LinearResampler::new(
                        loopback
                            .as_ref()
                            .map(|l| l.format.sample_rate)
                            .unwrap_or(TARGET_SAMPLE_RATE),
                    );
                }
            } else if new_cfg.bitrate != cur_cfg.bitrate {
                opus_enc.bitrate_bps = clamp_bitrate(new_cfg.bitrate);
                prev_opus_payload = None;
            }
            cur_cfg = new_cfg;
        }

        let mut need_reopen = false;
        let dev_ver = device_switch_version.load(Ordering::Acquire);
        if dev_ver != last_dev_ver {
            last_dev_ver = dev_ver;
            need_reopen = true;
        }

        // Auto-recover if loopback is None (device unplugged / RDP disconnect / wake from sleep)
        if loopback.is_none() && last_reopen_attempt.elapsed() >= Duration::from_secs(1) {
            need_reopen = true;
        }

        // When following Windows default output device, hot-switch if the system default changes
        if !need_reopen && last_default_check.elapsed() >= Duration::from_secs(2) {
            last_default_check = Instant::now();
            let req_idx = config.lock().device_index;
            if req_idx.is_none() {
                if let (Some(ref lb), Some(def_id)) = (&loopback, get_default_render_device_id()) {
                    if !def_id.is_empty() && def_id != lb.device_id {
                        info!("Default Windows audio output changed; hot-switching WASAPI loopback");
                        need_reopen = true;
                    }
                }
            }
        }

        if need_reopen {
            last_reopen_attempt = Instant::now();
            let req_idx = config.lock().device_index;
            if let Some(old) = loopback.take() {
                unsafe {
                    let _ = old.client.Stop();
                }
            }
            ring.clear();
            match open_loopback(req_idx).or_else(|_| open_loopback(None)) {
                Ok(lb) => {
                    resampler = LinearResampler::new(lb.format.sample_rate);
                    let mut guard = config.lock();
                    guard.active_device_index = lb.index;
                    guard.active_device_name = lb.name.clone();
                    guard.active_sample_rate = lb.format.sample_rate;
                    loopback = Some(lb);
                }
                Err(e) => warn!("Loopback open/reopen failed: {e}"),
            }
        }

        let is_hires = cur_cfg.codec == Codec::Pcm24;
        let native_sr = loopback
            .as_ref()
            .map(|l| l.format.sample_rate)
            .unwrap_or(TARGET_SAMPLE_RATE);
        let stream_sr = if is_hires {
            native_sr.clamp(44_100, 192_000)
        } else {
            TARGET_SAMPLE_RATE
        };
        let frame_ms = cur_cfg.latency_mode.frame_ms();
        let frame_samples = ((stream_sr * frame_ms) / 1000).max(64) as usize;
        let frame_floats = frame_samples * 2;

        let mut device_invalidated = false;
        if let Some(ref lb) = loopback {
            if let Some(ref ev) = lb.event {
                let wait_res = unsafe { WaitForSingleObject(ev.0, frame_ms) };
                let _ = wait_res == WAIT_OBJECT_0;
            } else {
                thread::sleep(Duration::from_millis(2));
            }

            unsafe {
                loop {
                    let next_len = match lb.capture.GetNextPacketSize() {
                        Ok(n) => n,
                        Err(e) => {
                            warn!("WASAPI GetNextPacketSize error ({e}); reopening loopback");
                            device_invalidated = true;
                            break;
                        }
                    };
                    if next_len == 0 {
                        break;
                    }
                    let mut data_ptr: *mut u8 = std::ptr::null_mut();
                    let mut num_frames = 0u32;
                    let mut flags = 0u32;
                    if let Err(e) = lb
                        .capture
                        .GetBuffer(&mut data_ptr, &mut num_frames, &mut flags, None, None)
                    {
                        warn!("WASAPI GetBuffer error ({e}); reopening loopback");
                        device_invalidated = true;
                        break;
                    }
                    if num_frames > 0 {
                        if (flags & AUDCLNT_BUFFERFLAGS_SILENT.0 as u32) != 0 || data_ptr.is_null() {
                            let silent = vec![0.0f32; num_frames as usize * 2];
                            if is_hires {
                                ring.extend(silent);
                            } else {
                                resampler.push(&silent, &mut ring);
                            }
                        } else {
                            let byte_len = num_frames as usize
                                * lb.format.channels as usize
                                * (lb.format.bits_per_sample / 8).max(1) as usize;
                            let raw_slice = std::slice::from_raw_parts(data_ptr, byte_len);
                            let stereo =
                                convert_to_stereo_f32(raw_slice, num_frames as usize, lb.format);
                            if is_hires {
                                // Bypass resampling in Hi-Res 24-bit mode to preserve native WASAPI sample rate
                                ring.extend(stereo);
                            } else {
                                resampler.push(&stereo, &mut ring);
                            }
                        }
                    }
                    let _ = lb.capture.ReleaseBuffer(num_frames);
                }
            }
        } else {
            thread::sleep(Duration::from_millis(frame_ms as u64));
        }

        if device_invalidated {
            if let Some(old) = loopback.take() {
                unsafe {
                    let _ = old.client.Stop();
                }
            }
            ring.clear();
            last_reopen_attempt = Instant::now() - Duration::from_secs(2);
            continue;
        }

        // Trim stale backlog above 25ms (or 2x frame) so latency never accumulates
        let max_keep_floats = (frame_floats * 2).max((stream_sr as usize * 25 / 1000) * 2);
        if ring.len() > max_keep_floats {
            let drop_floats = (ring.len() - max_keep_floats) & !1;
            ring.drain(..drop_floats);
        }

        let is_streaming = streaming.load(Ordering::Acquire);
        if !is_streaming {
            ring.clear();
            tx_bytes_window.store(0, Ordering::Relaxed);
            actual_kbps_x10.store(0, Ordering::Relaxed);
            *levels.lock() = (0.0, 0.0);
            continue;
        }

        let mut emitted = false;
        while ring.len() >= frame_floats {
            let frame: Vec<f32> = ring.drain(..frame_floats).collect();
            emit_encoded_frame(
                &frame,
                frame_samples,
                stream_sr,
                cur_cfg.codec,
                &mut opus_enc,
                &mut opus_out_buf,
                &mut prev_opus_payload,
                &mut seq,
                start_instant,
                &tx_bytes_window,
                &levels,
                &wire_tx,
                &aac_tx,
                &mut aac_enc,
                &hls,
            );
            last_emit = Instant::now();
            emitted = true;
        }

        // Keep pipeline/HLS ticking smoothly during total desktop silence
        if !emitted && last_emit.elapsed() >= Duration::from_millis(frame_ms as u64) {
            let mut frame = Vec::with_capacity(frame_floats);
            while !ring.is_empty() && frame.len() < frame_floats {
                if let Some(v) = ring.pop_front() {
                    frame.push(v);
                }
            }
            frame.resize(frame_floats, 0.0);
            emit_encoded_frame(
                &frame,
                frame_samples,
                stream_sr,
                cur_cfg.codec,
                &mut opus_enc,
                &mut opus_out_buf,
                &mut prev_opus_payload,
                &mut seq,
                start_instant,
                &tx_bytes_window,
                &levels,
                &wire_tx,
                &aac_tx,
                &mut aac_enc,
                &hls,
            );
            last_emit = Instant::now();
        }

        let bps_elapsed = last_bps_sample.elapsed();
        if bps_elapsed >= Duration::from_millis(500) {
            let bytes = tx_bytes_window.swap(0, Ordering::Relaxed);
            let ms = bps_elapsed.as_millis().max(1) as u64;
            // (bytes * 8 bits) / (ms / 1000 s) / 1000 kbps * 10 = (bytes * 80) / ms
            let kbps_x10 = (bytes.saturating_mul(80)) / ms;
            actual_kbps_x10.store(kbps_x10, Ordering::Relaxed);
            last_bps_sample = Instant::now();
        }
    }

    if let Some(lb) = loopback {
        unsafe {
            let _ = lb.client.Stop();
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn emit_encoded_frame(
    frame: &[f32],
    frame_samples: usize,
    stream_sr: u32,
    codec: Codec,
    opus_enc: &mut OpusEncoder,
    opus_out_buf: &mut [u8],
    prev_opus_payload: &mut Option<Vec<u8>>,
    seq: &mut u32,
    start_instant: Instant,
    tx_bytes_window: &AtomicU64,
    levels: &Mutex<(f32, f32)>,
    wire_tx: &broadcast::Sender<Bytes>,
    aac_tx: &broadcast::Sender<Bytes>,
    aac_enc: &mut Option<AacStreamEncoder>,
    hls: &LiveHlsMuxer,
) {
    let mut peak_l = 0.0f32;
    let mut peak_r = 0.0f32;
    for lr in frame.chunks_exact(2) {
        peak_l = peak_l.max(lr[0].abs());
        peak_r = peak_r.max(lr[1].abs());
    }
    *levels.lock() = (peak_l.min(1.0), peak_r.min(1.0));

    if wire_tx.receiver_count() > 0 {
        let ts_us = start_instant.elapsed().as_micros() as u64;

        match codec {
            Codec::Pcm24 => {
                // Chunk Hi-Res 24-bit stereo into <= 200 frames (1200B + 4B + 16B = 1220B <= 1280B MTU)
                for sub in frame.chunks(400) {
                    *seq = seq.wrapping_add(1);
                    let mut pcm24 = Vec::with_capacity(sub.len() * 3);
                    for &s in sub {
                        let sample =
                            (s * 8_388_608.0).round().clamp(-8_388_608.0, 8_388_607.0) as i32;
                        let b = sample.to_le_bytes();
                        pcm24.extend_from_slice(&b[0..3]);
                    }
                    let wire = pack_pcm24_packet(*seq, ts_us, stream_sr, &pcm24);
                    tx_bytes_window.fetch_add(wire.len() as u64, Ordering::Relaxed);
                    let _ = wire_tx.send(Bytes::from(wire));
                }
            }
            Codec::Pcm => {
                // Chunk PCM into <= 240 stereo samples (960B + 16B = 976B <= 1280B Tailscale/5G MTU)
                for sub in frame.chunks(480) {
                    *seq = seq.wrapping_add(1);
                    let mut pcm = Vec::with_capacity(sub.len() * 2);
                    for &s in sub {
                        let sample = (s * 32768.0).round().clamp(-32768.0, 32767.0) as i16;
                        pcm.extend_from_slice(&sample.to_le_bytes());
                    }
                    let wire = pack_pcm_packet(*seq, ts_us, &pcm);
                    tx_bytes_window.fetch_add(wire.len() as u64, Ordering::Relaxed);
                    let _ = wire_tx.send(Bytes::from(wire));
                }
            }
            Codec::Opus => {
                if let Ok(n) = opus_enc.encode(frame, frame_samples, opus_out_buf) {
                    if n > 0 {
                        *seq = seq.wrapping_add(1);
                        let payload = &opus_out_buf[..n];
                        let wire = pack_opus_packet(
                            *seq,
                            ts_us,
                            payload,
                            prev_opus_payload.as_deref(),
                        );
                        *prev_opus_payload = Some(payload.to_vec());
                        tx_bytes_window.fetch_add(wire.len() as u64, Ordering::Relaxed);
                        let _ = wire_tx.send(Bytes::from(wire));
                    }
                }
            }
        }
    }

    // Feed 48kHz AAC/HLS web receivers only when frame is 48kHz
    if stream_sr == TARGET_SAMPLE_RATE {
        if aac_tx.receiver_count() > 0 {
            if aac_enc.is_none() {
                *aac_enc = AacStreamEncoder::new().ok();
            }
            if let Some(enc) = aac_enc.as_mut() {
                for chunk in enc.push_stereo_f32(frame) {
                    let _ = aac_tx.send(Bytes::from(chunk));
                }
            }
        } else if aac_enc.is_some() {
            *aac_enc = None;
        }

        if hls.is_active() {
            hls.push_pcm(frame);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn opus_5ms_and_10ms_lowdelay_encode_cleanly() {
        let mut enc = new_opus_encoder(128_000);
        let mut out = [0u8; 4000];
        // 5ms = 240 stereo frames (480 floats)
        let mut frame_5ms = Vec::with_capacity(480);
        for i in 0..240 {
            let s = (2.0 * std::f32::consts::PI * 440.0 * (i as f32) / 48000.0).sin() * 0.25;
            frame_5ms.push(s);
            frame_5ms.push(s);
        }
        let n5 = enc.encode(&frame_5ms, 240, &mut out).unwrap();
        assert!(n5 > 0);
        // Verify CELT 5ms TOC config (bits 7..3 >= 16, config & 3 == 1)
        let config = out[0] >> 3;
        assert!(config >= 16);
        assert_eq!(config & 3, 1);

        // 10ms = 480 stereo frames (960 floats)
        let frame_10ms = vec![0.05f32; 960];
        let n10 = enc.encode(&frame_10ms, 480, &mut out).unwrap();
        assert!(n10 > 0);
    }
}
