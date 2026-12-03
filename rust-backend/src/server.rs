use std::collections::HashMap;
use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};

use axum::body::Body;
use axum::extract::ws::{Message, WebSocket};
use axum::extract::{ConnectInfo, Path, Query, State, WebSocketUpgrade};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use bytes::Bytes;
use futures_util::{SinkExt, StreamExt};
use parking_lot::Mutex;
use serde::Serialize;
use serde_json::{json, Value};
use tokio::net::UdpSocket;
use tokio::sync::{broadcast, mpsc};
use tracing::{debug, info};
use uuid::Uuid;

use crate::audio::AudioEngine;
use crate::media::{MediaController, NowPlayingInfo};
use crate::network::{generate_qr_svg, get_tailscale_ip, PublicTunnel};
use crate::process_audio::{AudioSourceMode, AudioSourceSelection};
use crate::protocol::{TARGET_CHANNELS, UDP_ACK, UDP_HELLO};

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum ReceiverTransport {
    Tcp,
    Udp,
}

impl ReceiverTransport {
    pub fn as_str(&self) -> &'static str {
        match self {
            ReceiverTransport::Udp => "udp",
            ReceiverTransport::Tcp => "ws",
        }
    }

    pub fn parse(s: &str) -> Self {
        match s.trim().to_ascii_lowercase().as_str() {
            "udp" => ReceiverTransport::Udp,
            _ => ReceiverTransport::Tcp,
        }
    }
}

pub struct ReceiverClient {
    pub client_id: String,
    pub ip: String,
    pub listening: bool,
    pub transport: ReceiverTransport,
    pub rtt_ms: Option<f64>,
    pub pause_on_disconnect: bool,
    pub ctrl_tx: mpsc::Sender<Message>,
    pub audio_tx: mpsc::Sender<Message>,
}

pub struct HttpClientInfo {
    pub id: String,
    pub ip: String,
}

#[derive(Serialize)]
pub struct ClientSummary {
    pub id: String,
    pub ip: String,
    pub listening: bool,
    pub rtt_ms: Option<f64>,
    pub mode: &'static str,
}

pub struct AppState {
    pub lan_ip: String,
    pub tailscale_ip: Mutex<Option<String>>,
    pub port: u16,
    pub udp_port: u16,
    pub frontend_dir: PathBuf,
    pub audio: Arc<AudioEngine>,
    pub media: Arc<MediaController>,
    pub tunnel: Arc<PublicTunnel>,
    pub receivers: Mutex<HashMap<String, ReceiverClient>>,
    pub udp_peers: Mutex<HashMap<String, (SocketAddr, Instant)>>,
    pub http_clients: Mutex<HashMap<String, HttpClientInfo>>,
    pub hls_clients: Mutex<HashMap<String, Instant>>,
    pub dashboards: Mutex<HashMap<String, mpsc::Sender<Message>>>,
    pub now_playing_cache: Mutex<Option<NowPlayingInfo>>,
}

impl AppState {
    pub fn new(
        lan_ip: String,
        port: u16,
        udp_port: u16,
        frontend_dir: PathBuf,
        audio: Arc<AudioEngine>,
        media: Arc<MediaController>,
        tunnel: Arc<PublicTunnel>,
    ) -> Arc<Self> {
        Arc::new(Self {
            lan_ip,
            tailscale_ip: Mutex::new(get_tailscale_ip()),
            port,
            udp_port,
            frontend_dir,
            audio,
            media,
            tunnel,
            receivers: Mutex::new(HashMap::new()),
            udp_peers: Mutex::new(HashMap::new()),
            http_clients: Mutex::new(HashMap::new()),
            hls_clients: Mutex::new(HashMap::new()),
            dashboards: Mutex::new(HashMap::new()),
            now_playing_cache: Mutex::new(None),
        })
    }

    pub fn receiver_url(&self) -> String {
        format!("http://{}:{}/receiver", self.lan_ip, self.port)
    }

    pub fn tailscale_url(&self) -> Option<String> {
        self.tailscale_ip
            .lock()
            .as_ref()
            .map(|ip| format!("http://{ip}:{}/receiver", self.port))
    }

    pub fn public_receiver_url(&self) -> Option<String> {
        self.tunnel.base_url().map(|b| format!("{b}/receiver"))
    }

    pub fn build_qr_url(&self, mode: &str) -> String {
        let ts = self.tailscale_ip.lock().clone();
        let pub_base = self.tunnel.base_url();
        let base_target = match mode {
            "tailscale" => ts
                .as_ref()
                .map(|ip| format!("http://{ip}:{}/receiver", self.port))
                .unwrap_or_else(|| self.receiver_url()),
            "public" => pub_base
                .as_ref()
                .map(|b| format!("{b}/receiver"))
                .unwrap_or_else(|| self.receiver_url()),
            _ => self.receiver_url(),
        };

        let mut extras = Vec::new();
        extras.push(format!("lan={}:{}", self.lan_ip, self.port));
        if let Some(t) = ts {
            extras.push(format!("ts={t}:{}", self.port));
        }
        if let Some(p) = pub_base {
            extras.push(format!("pub={p}"));
        }
        format!("{base_target}?{}", extras.join("&"))
    }

    pub fn build_state_payload(&self) -> Value {
        let vol = self.media.get_volume_state();
        let (dev_idx, dev_name) = self.audio.device_info();
        let (lvl_l, lvl_r) = self.audio.levels();
        let np = self.now_playing_cache.lock().clone();

        let mut clients: Vec<ClientSummary> = {
            let rx = self.receivers.lock();
            rx.values()
                .map(|c| ClientSummary {
                    id: c.client_id.clone(),
                    ip: c.ip.clone(),
                    listening: c.listening,
                    rtt_ms: c.rtt_ms,
                    mode: c.transport.as_str(),
                })
                .collect()
        };

        {
            let hc = self.http_clients.lock();
            for item in hc.values() {
                clients.push(ClientSummary {
                    id: item.id.clone(),
                    ip: item.ip.clone(),
                    listening: true,
                    rtt_ms: None,
                    mode: "http-aac",
                });
            }
        }

        {
            let mut hls = self.hls_clients.lock();
            hls.retain(|_, ts| ts.elapsed() < Duration::from_secs(15));
            for (idx, ip) in hls.keys().enumerate() {
                clients.push(ClientSummary {
                    id: format!("hls-{}", idx + 1),
                    ip: ip.clone(),
                    listening: true,
                    rtt_ms: None,
                    mode: "hls-aac",
                });
            }
        }

        let ts_ip = self.tailscale_ip.lock().clone();
        let pub_base = self.tunnel.base_url();

        json!({
            "engine": "rust",
            "lan_ip": self.lan_ip,
            "tailscale_ip": ts_ip,
            "port": self.port,
            "udp_port": self.udp_port,
            "receiver_url": self.receiver_url(),
            "tailscale_url": self.tailscale_url(),
            "public_base_url": pub_base,
            "public_url": self.public_receiver_url(),
            "tunnel_enabled": self.tunnel.is_enabled(),
            "tunnel_status": self.tunnel.status(),
            "tunnel_available": PublicTunnel::is_available(),
            "sample_rate": self.audio.stream_sample_rate(),
            "bit_depth": self.audio.codec().bit_depth(),
            "channels": TARGET_CHANNELS,
            "codec": self.audio.codec().as_str(),
            "bitrate": self.audio.bitrate(),
            "actual_kbps": (self.audio.actual_kbps() * 10.0).round() / 10.0,
            "frame_ms": self.audio.frame_ms(),
            "latency_mode": self.audio.latency_mode().as_str(),
            "streaming": self.audio.streaming(),
            "autostart": crate::tray::is_autostart_enabled(),
            "audio_source": self.audio.audio_source(),
            "device": {
                "index": dev_idx,
                "name": dev_name,
            },
            "levels": [
                (lvl_l * 1000.0).round() / 1000.0,
                (lvl_r * 1000.0).round() / 1000.0,
            ],
            "volume": vol.volume,
            "muted": vol.muted,
            "now_playing": np,
            "clients": clients,
        })
    }

    pub fn refresh_active_clients(&self) -> (usize, usize) {
        let listening_rx = self.receivers.lock().values().filter(|c| c.listening).count();
        let http_cnt = self.http_clients.lock().len();
        let hls_cnt = {
            let mut hls = self.hls_clients.lock();
            hls.retain(|_, ts| ts.elapsed() < Duration::from_secs(15));
            hls.len()
        };
        let dash_cnt = self.dashboards.lock().len();
        let total = listening_rx + http_cnt + hls_cnt + dash_cnt;
        self.audio.set_active_clients(total);
        (total, dash_cnt)
    }

    pub fn broadcast_control(&self, message: &Value) {
        let raw = Message::Text(message.to_string().into());
        {
            let rx = self.receivers.lock();
            for c in rx.values() {
                let _ = c.ctrl_tx.try_send(raw.clone());
            }
        }
        {
            let db = self.dashboards.lock();
            for tx in db.values() {
                let _ = tx.try_send(raw.clone());
            }
        }
    }

    pub async fn apply_control_command(&self, data: &Value) -> Result<(), String> {
        let cmd = data.get("type").and_then(|v| v.as_str()).unwrap_or("");
        match cmd {
            "settings" => {
                if let Some(c) = data.get("codec").and_then(|v| v.as_str()) {
                    self.audio.set_codec(c)?;
                }
                if let Some(br) = data.get("bitrate").and_then(|v| v.as_i64()) {
                    self.audio.set_bitrate(br as i32);
                }
                self.broadcast_control(&json!({
                    "type": "settings_updated",
                    "codec": self.audio.codec().as_str(),
                    "bitrate": self.audio.bitrate(),
                    "sample_rate": self.audio.stream_sample_rate(),
                    "bit_depth": self.audio.codec().bit_depth(),
                    "frame_ms": self.audio.frame_ms(),
                }));
            }
            "latency_mode" => {
                let mode = data.get("mode").and_then(|v| v.as_str()).unwrap_or("auto");
                let parsed = self.audio.set_latency_mode(mode)?;
                self.broadcast_control(&json!({
                    "type": "latency_mode_updated",
                    "latency_mode": parsed.as_str(),
                    "frame_ms": parsed.frame_ms(),
                }));
            }
            "streaming" => {
                let enabled = data.get("enabled").and_then(|v| v.as_bool()).unwrap_or(true);
                self.audio.set_streaming(enabled);
                self.broadcast_control(&json!({
                    "type": "streaming_updated",
                    "streaming": self.audio.streaming(),
                }));
            }
            "device" => {
                if let Some(idx) = data.get("index").and_then(|v| v.as_u64()) {
                    self.audio.switch_device(idx as usize);
                    tokio::time::sleep(Duration::from_millis(80)).await;
                    let (dev_idx, dev_name) = self.audio.device_info();
                    self.broadcast_control(&json!({
                        "type": "device_updated",
                        "device": {
                            "index": dev_idx,
                            "name": dev_name,
                        },
                    }));
                }
            }
            "volume" => {
                let level = data.get("level").and_then(|v| v.as_f64()).map(|v| v as f32);
                let muted = data.get("muted").and_then(|v| v.as_bool());
                let vol = self.media.set_volume(level, muted);
                self.broadcast_control(&json!({
                    "type": "volume_updated",
                    "volume": vol.volume,
                    "muted": vol.muted,
                }));
            }
            "media_control" => {
                let action = data
                    .get("action")
                    .and_then(|v| v.as_str())
                    .unwrap_or("play_pause");
                self.media.send_media_action(action).await;
                tokio::time::sleep(Duration::from_millis(220)).await;
                let np = self.media.get_now_playing().await;
                *self.now_playing_cache.lock() = np.clone();
                self.broadcast_control(&json!({
                    "type": "now_playing",
                    "now_playing": np,
                }));
            }
            "tunnel" => {
                let enabled = data.get("enabled").and_then(|v| v.as_bool()).unwrap_or(true);
                if enabled {
                    self.tunnel.start()?;
                } else {
                    self.tunnel.stop();
                }
            }
            "autostart" => {
                let enabled = data.get("enabled").and_then(|v| v.as_bool()).unwrap_or(false);
                crate::tray::set_autostart_enabled(enabled)?;
            }
            "audio_source" => {
                let mode = AudioSourceMode::parse(
                    data.get("mode").and_then(|v| v.as_str()).unwrap_or("all"),
                );
                let exe = data
                    .get("exe")
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string());
                let name = data
                    .get("name")
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string());
                let applied = self.audio.set_audio_source(AudioSourceSelection {
                    mode,
                    exe,
                    name,
                });
                self.broadcast_control(&json!({
                    "type": "audio_source_updated",
                    "audio_source": applied,
                }));
            }
            _ => {}
        }
        Ok(())
    }
}

pub fn build_router(state: Arc<AppState>) -> Router {
    Router::new()
        .route("/", get(handle_dashboard_html))
        .route("/receiver", get(handle_receiver_html))
        .route("/manifest.json", get(handle_manifest))
        .route("/api/status", get(handle_status))
        .route("/api/devices", get(handle_devices))
        .route("/api/apps", get(handle_apps))
        .route("/api/qr.svg", get(handle_qr_svg))
        .route("/stream.aac", get(handle_aac_stream))
        .route("/hls/live.m3u8", get(handle_hls_playlist))
        .route("/hls/:seg", get(handle_hls_segment))
        .route("/ws/receiver", get(handle_ws_receiver))
        .route("/ws/dashboard", get(handle_ws_dashboard))
        .route("/static/*path", get(handle_static))
        .with_state(state)
}

pub async fn run_background_tasks(state: Arc<AppState>, udp_socket: Arc<UdpSocket>) {
    *state.now_playing_cache.lock() = state.media.get_now_playing().await;

    // 1. UDP HELLO / ACK registration task
    {
        let st = Arc::clone(&state);
        let sock = Arc::clone(&udp_socket);
        tokio::spawn(async move {
            let mut buf = [0u8; 256];
            while let Ok((n, peer)) = sock.recv_from(&mut buf).await {
                if n >= 2 && buf[0] == UDP_HELLO {
                    if let Ok(cid) = std::str::from_utf8(&buf[1..n]) {
                        let cid_trim = cid.trim().to_string();
                        if !cid_trim.is_empty() {
                            st.udp_peers.lock().insert(cid_trim, (peer, Instant::now()));
                            let _ = sock.send_to(&[UDP_ACK], peer).await;
                        }
                    }
                }
            }
        });
    }

    // 2. Real-time Audio Fanout Task (reused buffers + periodic peer pruning)
    {
        let st = Arc::clone(&state);
        let sock = Arc::clone(&udp_socket);
        let mut audio_rx = st.audio.subscribe_wire();
        tokio::spawn(async move {
            let mut udp_targets: Vec<SocketAddr> = Vec::with_capacity(8);
            let mut tcp_targets: Vec<mpsc::Sender<Message>> = Vec::with_capacity(8);
            let mut last_prune = Instant::now();

            loop {
                match audio_rx.recv().await {
                    Ok(pkt) => {
                        udp_targets.clear();
                        tcp_targets.clear();

                        {
                            let rx = st.receivers.lock();
                            let mut peers = st.udp_peers.lock();
                            if last_prune.elapsed() >= Duration::from_secs(2) {
                                last_prune = Instant::now();
                                // 22s peer TTL allows iOS background keepalive to relax to 5s
                                peers.retain(|_, (_, seen)| seen.elapsed() < Duration::from_secs(22));
                            }
                            for c in rx.values() {
                                if !c.listening {
                                    continue;
                                }
                                match c.transport {
                                    ReceiverTransport::Udp => {
                                        if let Some((addr, _)) = peers.get(&c.client_id) {
                                            udp_targets.push(*addr);
                                        }
                                    }
                                    ReceiverTransport::Tcp => {
                                        tcp_targets.push(c.audio_tx.clone());
                                    }
                                }
                            }
                        }

                        for &addr in &udp_targets {
                            let _ = sock.send_to(&pkt, addr).await;
                        }
                        if !tcp_targets.is_empty() {
                            let msg = Message::Binary(pkt.to_vec());
                            for tx in &tcp_targets {
                                let _ = tx.try_send(msg.clone());
                            }
                        }
                    }
                    Err(broadcast::error::RecvError::Lagged(_)) => continue,
                    Err(broadcast::error::RecvError::Closed) => break,
                }
            }
        });
    }

    // 3. Adaptive Power-Saving Telemetry & Now-Playing Polling
    //    - Dashboard open: 15 Hz (66ms) for smooth VU meters
    //    - Receiver only: 2 Hz (500ms) for Now Playing
    //    - Completely idle: ~1.2 Hz (800ms) to minimize CPU wakeups
    {
        let st = Arc::clone(&state);
        tokio::spawn(async move {
            let mut last_ts_check = Instant::now();
            let mut last_np_check = Instant::now();

            loop {
                let (total_active, dash_cnt) = st.refresh_active_clients();
                let has_receivers = !st.receivers.lock().is_empty();

                if last_ts_check.elapsed() >= Duration::from_secs(12) {
                    last_ts_check = Instant::now();
                    if let Ok(ts) = tokio::task::spawn_blocking(get_tailscale_ip).await {
                        *st.tailscale_ip.lock() = ts;
                    }
                }

                if (has_receivers || dash_cnt > 0)
                    && last_np_check.elapsed() >= Duration::from_secs(1)
                {
                    last_np_check = Instant::now();
                    let np = st.media.get_now_playing().await;
                    let changed = {
                        let mut cache = st.now_playing_cache.lock();
                        if *cache != np {
                            *cache = np.clone();
                            true
                        } else {
                            false
                        }
                    };
                    if changed {
                        st.broadcast_control(&json!({
                            "type": "now_playing",
                            "now_playing": np,
                        }));
                    }
                }

                if dash_cnt > 0 {
                    let dashboard_txs: Vec<mpsc::Sender<Message>> =
                        st.dashboards.lock().values().cloned().collect();
                    if !dashboard_txs.is_empty() {
                        let msg = Message::Text(
                            json!({
                                "type": "telemetry",
                                "state": st.build_state_payload(),
                            })
                            .to_string()
                            .into(),
                        );
                        for tx in dashboard_txs {
                            let _ = tx.try_send(msg.clone());
                        }
                    }
                    tokio::time::sleep(Duration::from_millis(66)).await;
                } else if total_active > 0 || has_receivers {
                    tokio::time::sleep(Duration::from_millis(500)).await;
                } else {
                    tokio::time::sleep(Duration::from_millis(800)).await;
                }
            }
        });
    }
}

fn embedded_asset(rel_path: &str) -> Option<&'static [u8]> {
    match rel_path {
        "dashboard.html" => Some(include_bytes!("../../frontend/dashboard.html")),
        "receiver.html" => Some(include_bytes!("../../frontend/receiver.html")),
        "manifest.json" => Some(include_bytes!("../../frontend/manifest.json")),
        "static/dashboard.css" => Some(include_bytes!("../../frontend/static/dashboard.css")),
        "static/dashboard.js" => Some(include_bytes!("../../frontend/static/dashboard.js")),
        "static/receiver.css" => Some(include_bytes!("../../frontend/static/receiver.css")),
        "static/receiver.js" => Some(include_bytes!("../../frontend/static/receiver.js")),
        "static/pixel-stage.js" => Some(include_bytes!("../../frontend/static/pixel-stage.js")),
        "static/pixel/goblin_bg.png" => Some(include_bytes!("../../frontend/static/pixel/goblin_bg.png")),
        "static/pixel/bg1.png" => Some(include_bytes!("../../frontend/static/pixel/bg1.png")),
        "static/pixel/bg2.png" => Some(include_bytes!("../../frontend/static/pixel/bg2.png")),
        "static/pixel/bg3.png" => Some(include_bytes!("../../frontend/static/pixel/bg3.png")),
        "static/pixel/bg4.png" => Some(include_bytes!("../../frontend/static/pixel/bg4.png")),
        "static/pixel/char1_sheet.png" => Some(include_bytes!("../../frontend/static/pixel/char1_sheet.png")),
        "static/pixel/char2_sheet.png" => Some(include_bytes!("../../frontend/static/pixel/char2_sheet.png")),
        "static/pixel/char3_sheet.png" => Some(include_bytes!("../../frontend/static/pixel/char3_sheet.png")),
        "static/pixel/char4_sheet.png" => Some(include_bytes!("../../frontend/static/pixel/char4_sheet.png")),
        "static/pixel/bard_sheet.png" => Some(include_bytes!("../../frontend/static/pixel/bard_sheet.png")),
        "static/pixel/char_idle.png" => Some(include_bytes!("../../frontend/static/pixel/char_idle.png")),
        "static/pixel/char_idle2.png" => Some(include_bytes!("../../frontend/static/pixel/char_idle2.png")),
        "static/pixel/char_walk.png" => Some(include_bytes!("../../frontend/static/pixel/char_walk.png")),
        "static/pixel/char_walk1.png" => Some(include_bytes!("../../frontend/static/pixel/char_walk1.png")),
        "static/pixel/char_walk2.png" => Some(include_bytes!("../../frontend/static/pixel/char_walk2.png")),
        "static/pixel/char_walk3.png" => Some(include_bytes!("../../frontend/static/pixel/char_walk3.png")),
        "static/pixel/char_dance.png" => Some(include_bytes!("../../frontend/static/pixel/char_dance.png")),
        "static/pixel/char_cheer.png" => Some(include_bytes!("../../frontend/static/pixel/char_cheer.png")),
        "static/fonts/Galmuri11.woff2" => Some(include_bytes!("../../frontend/static/fonts/Galmuri11.woff2")),
        "static/fonts/Galmuri11-Bold.woff2" => Some(include_bytes!("../../frontend/static/fonts/Galmuri11-Bold.woff2")),
        "static/opus-decoder.min.js" => Some(include_bytes!("../../frontend/static/opus-decoder.min.js")),
        _ => None,
    }
}

async fn serve_frontend_file(
    state: &AppState,
    rel_path: &str,
    content_type: &'static str,
) -> Response {
    let full = state.frontend_dir.join(rel_path);
    if let Ok(bytes) = tokio::fs::read(&full).await {
        return ([(header::CONTENT_TYPE, content_type)], bytes).into_response();
    }
    if let Some(embedded) = embedded_asset(rel_path) {
        return ([(header::CONTENT_TYPE, content_type)], embedded).into_response();
    }
    (StatusCode::NOT_FOUND, format!("Missing asset: {rel_path}")).into_response()
}

async fn handle_dashboard_html(State(state): State<Arc<AppState>>) -> Response {
    serve_frontend_file(&state, "dashboard.html", "text/html; charset=utf-8").await
}

async fn handle_receiver_html(State(state): State<Arc<AppState>>) -> Response {
    serve_frontend_file(&state, "receiver.html", "text/html; charset=utf-8").await
}

async fn handle_manifest(State(state): State<Arc<AppState>>) -> Response {
    serve_frontend_file(&state, "manifest.json", "application/manifest+json").await
}

async fn handle_static(
    State(state): State<Arc<AppState>>,
    Path(path): Path<String>,
) -> Response {
    let clean = path.trim_start_matches('/');
    if clean.contains("..") {
        return (StatusCode::BAD_REQUEST, "Invalid path").into_response();
    }
    let ctype = if clean.ends_with(".js") {
        "application/javascript; charset=utf-8"
    } else if clean.ends_with(".css") {
        "text/css; charset=utf-8"
    } else if clean.ends_with(".svg") {
        "image/svg+xml"
    } else if clean.ends_with(".png") {
        "image/png"
    } else if clean.ends_with(".woff2") {
        "font/woff2"
    } else if clean.ends_with(".json") {
        "application/json"
    } else {
        "application/octet-stream"
    };
    let full = state.frontend_dir.join("static").join(clean);
    if let Ok(bytes) = tokio::fs::read(&full).await {
        return ([(header::CONTENT_TYPE, ctype)], bytes).into_response();
    }
    let rel = format!("static/{clean}");
    if let Some(embedded) = embedded_asset(&rel) {
        return ([(header::CONTENT_TYPE, ctype)], embedded).into_response();
    }
    (StatusCode::NOT_FOUND, "Not found").into_response()
}

async fn handle_status(State(state): State<Arc<AppState>>) -> Json<Value> {
    Json(state.build_state_payload())
}

async fn handle_devices(State(state): State<Arc<AppState>>) -> Json<Value> {
    let devs = tokio::task::spawn_blocking(move || state.audio.list_loopback_devices())
        .await
        .unwrap_or_default();
    Json(json!({ "devices": devs }))
}

async fn handle_apps(State(state): State<Arc<AppState>>) -> Json<Value> {
    let apps = tokio::task::spawn_blocking(move || state.audio.list_audio_apps())
        .await
        .unwrap_or_default();
    Json(json!({ "apps": apps }))
}

async fn handle_qr_svg(
    State(state): State<Arc<AppState>>,
    Query(params): Query<HashMap<String, String>>,
) -> Response {
    let mode = params.get("mode").map(|s| s.as_str()).unwrap_or("lan");
    let svg = generate_qr_svg(&state.build_qr_url(mode));
    (
        [
            (header::CONTENT_TYPE, "image/svg+xml"),
            (header::CACHE_CONTROL, "no-store"),
        ],
        svg,
    )
        .into_response()
}

struct HttpClientGuard {
    state: Arc<AppState>,
    id: String,
}

impl Drop for HttpClientGuard {
    fn drop(&mut self) {
        self.state.http_clients.lock().remove(&self.id);
        debug!("HTTP AAC receiver disconnected: {}", self.id);
    }
}

async fn handle_aac_stream(
    State(state): State<Arc<AppState>>,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
) -> Response {
    let cid = Uuid::new_v4().simple().to_string()[..8].to_string();
    let ip = addr.ip().to_string();
    state
        .http_clients
        .lock()
        .insert(cid.clone(), HttpClientInfo { id: cid.clone(), ip });
    info!("HTTP AAC receiver connected: {} ({})", cid, addr.ip());

    let guard = HttpClientGuard {
        state: Arc::clone(&state),
        id: cid,
    };
    let rx = state.audio.subscribe_aac();

    let stream = futures_util::stream::unfold((guard, rx), |(guard, mut rx)| async move {
        match rx.recv().await {
            Ok(bytes) => Some((Ok::<Bytes, std::io::Error>(bytes), (guard, rx))),
            Err(broadcast::error::RecvError::Lagged(_)) => Some((Ok(Bytes::new()), (guard, rx))),
            Err(broadcast::error::RecvError::Closed) => None,
        }
    });

    Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, "audio/aac")
        .header(
            header::CACHE_CONTROL,
            "no-store, no-cache, must-revalidate",
        )
        .header("Pragma", "no-cache")
        .header("icy-name", "MyAudioCast")
        .body(Body::from_stream(stream))
        .unwrap()
}

async fn handle_hls_playlist(
    State(state): State<Arc<AppState>>,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
) -> Response {
    {
        let mut clients = state.hls_clients.lock();
        clients.retain(|_, ts| ts.elapsed() < Duration::from_secs(15));
        clients.insert(addr.ip().to_string(), Instant::now());
    }
    let playlist = state.audio.hls.render_playlist();
    Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, "application/vnd.apple.mpegurl")
        .header(
            header::CACHE_CONTROL,
            "no-store, no-cache, must-revalidate",
        )
        .body(Body::from(playlist))
        .unwrap()
}

async fn handle_hls_segment(
    State(state): State<Arc<AppState>>,
    Path(seg): Path<String>,
    headers: HeaderMap,
) -> Response {
    let Some(seq) = seg
        .strip_prefix("seg_")
        .and_then(|s| s.strip_suffix(".ts"))
        .and_then(|n| n.parse::<u64>().ok())
    else {
        return (StatusCode::NOT_FOUND, "Invalid segment").into_response();
    };

    let Some(data) = state.audio.hls.get_segment(seq) else {
        return (StatusCode::NOT_FOUND, "Segment expired").into_response();
    };

    let total = data.len();
    if let Some(range_val) = headers.get(header::RANGE).and_then(|v| v.to_str().ok()) {
        if let Some(spec) = range_val.trim().strip_prefix("bytes=") {
            let mut parts = spec.splitn(2, '-');
            if let (Some(s_str), Some(e_str)) = (parts.next(), parts.next()) {
                if let Ok(start) = s_str.parse::<usize>() {
                    let end = if e_str.is_empty() {
                        total.saturating_sub(1)
                    } else {
                        e_str.parse::<usize>().unwrap_or(total - 1).min(total - 1)
                    };
                    if total == 0 || start >= total || start > end {
                        return Response::builder()
                            .status(StatusCode::RANGE_NOT_SATISFIABLE)
                            .header(header::CONTENT_RANGE, format!("bytes */{total}"))
                            .body(Body::empty())
                            .unwrap();
                    }
                    let chunk = data[start..=end].to_vec();
                    return Response::builder()
                        .status(StatusCode::PARTIAL_CONTENT)
                        .header(header::CONTENT_TYPE, "video/mp2t")
                        .header(header::ACCEPT_RANGES, "bytes")
                        .header(
                            header::CONTENT_RANGE,
                            format!("bytes {start}-{end}/{total}"),
                        )
                        .header(header::CONTENT_LENGTH, chunk.len())
                        .header(header::CACHE_CONTROL, "no-store")
                        .body(Body::from(chunk))
                        .unwrap();
                }
            }
        }
    }

    Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, "video/mp2t")
        .header(header::ACCEPT_RANGES, "bytes")
        .header(header::CONTENT_LENGTH, total)
        .header(header::CACHE_CONTROL, "no-store")
        .body(Body::from(data))
        .unwrap()
}

async fn handle_ws_receiver(
    ws: WebSocketUpgrade,
    State(state): State<Arc<AppState>>,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
) -> Response {
    ws.on_upgrade(move |socket| serve_ws_receiver(socket, state, addr))
}

async fn serve_ws_receiver(socket: WebSocket, state: Arc<AppState>, addr: SocketAddr) {
    let cid = Uuid::new_v4().simple().to_string()[..8].to_string();
    let (mut ws_sender, mut ws_receiver) = socket.split();
    let (ctrl_tx, mut ctrl_rx) = mpsc::channel::<Message>(32);
    let (audio_tx, mut audio_rx) = mpsc::channel::<Message>(256);

    {
        state.receivers.lock().insert(
            cid.clone(),
            ReceiverClient {
                client_id: cid.clone(),
                ip: addr.ip().to_string(),
                listening: false,
                transport: ReceiverTransport::Tcp,
                rtt_ms: None,
                pause_on_disconnect: false,
                ctrl_tx: ctrl_tx.clone(),
                audio_tx: audio_tx.clone(),
            },
        );
    }
    info!("Receiver connected: {} ({})", cid, addr.ip());

    let welcome = json!({
        "type": "welcome",
        "client_id": cid,
        "lan_ip": state.lan_ip,
        "tailscale_ip": state.tailscale_ip.lock().clone(),
        "public_base_url": state.tunnel.base_url(),
        "port": state.port,
        "udp_port": state.udp_port,
        "sample_rate": state.audio.stream_sample_rate(),
        "bit_depth": state.audio.codec().bit_depth(),
        "channels": TARGET_CHANNELS,
        "codec": state.audio.codec().as_str(),
        "bitrate": state.audio.bitrate(),
        "frame_ms": state.audio.frame_ms(),
        "latency_mode": state.audio.latency_mode().as_str(),
        "streaming": state.audio.streaming(),
        "audio_source": state.audio.audio_source(),
        "volume": state.media.get_volume_state().volume,
        "muted": state.media.get_volume_state().muted,
        "now_playing": state.now_playing_cache.lock().clone(),
    });
    let _ = ctrl_tx.try_send(Message::Text(welcome.to_string().into()));

    let writer = tokio::spawn(async move {
        loop {
            let next_msg = tokio::select! {
                biased;
                msg = ctrl_rx.recv() => msg,
                msg = audio_rx.recv() => msg,
            };
            let Some(msg) = next_msg else { break };
            match tokio::time::timeout(Duration::from_secs(5), ws_sender.send(msg)).await {
                Ok(Ok(())) => {}
                _ => break,
            }
        }
    });

    while let Some(Ok(msg)) = ws_receiver.next().await {
        match msg {
            Message::Text(txt) => {
                let Ok(data) = serde_json::from_str::<Value>(&txt) else {
                    continue;
                };
                let msg_type = data.get("type").and_then(|v| v.as_str()).unwrap_or("");
                if msg_type == "ping" {
                    if let Some(rtt) = data.get("rtt_ms").and_then(|v| v.as_f64()) {
                        if let Some(client) = state.receivers.lock().get_mut(&cid) {
                            client.rtt_ms = Some((rtt * 10.0).round() / 10.0);
                        }
                    }
                    let ts = data.get("ts").cloned().unwrap_or(Value::Null);
                    let _ = ctrl_tx.try_send(Message::Text(
                        json!({ "type": "pong", "ts": ts }).to_string().into(),
                    ));
                } else if msg_type == "listen" {
                    let enabled = data.get("enabled").and_then(|v| v.as_bool()).unwrap_or(true);
                    let transport_opt = data
                        .get("transport")
                        .and_then(|v| v.as_str())
                        .map(ReceiverTransport::parse);
                    if let Some(client) = state.receivers.lock().get_mut(&cid) {
                        client.listening = enabled;
                        if let Some(t) = transport_opt {
                            client.transport = t;
                        }
                    }
                    // Auto-resume PC streaming if receiver starts listening while PC stream was paused
                    if enabled && !state.audio.streaming() {
                        state.audio.set_streaming(true);
                        state.broadcast_control(&json!({
                            "type": "streaming_updated",
                            "streaming": true,
                        }));
                    }
                    state.refresh_active_clients();
                } else if msg_type == "request_apps" {
                    let st_clone = Arc::clone(&state);
                    let apps = tokio::task::spawn_blocking(move || st_clone.audio.list_audio_apps())
                        .await
                        .unwrap_or_default();
                    let _ = ctrl_tx.try_send(Message::Text(
                        json!({ "type": "audio_apps", "apps": apps }).to_string().into(),
                    ));
                } else if msg_type == "client_prefs" {
                    if let Some(pause) = data.get("pause_on_disconnect").and_then(|v| v.as_bool()) {
                        if let Some(client) = state.receivers.lock().get_mut(&cid) {
                            client.pause_on_disconnect = pause;
                        }
                    }
                } else if let Err(err) = state.apply_control_command(&data).await {
                    let _ = ctrl_tx.try_send(Message::Text(
                        json!({ "type": "error", "message": err }).to_string().into(),
                    ));
                }
            }
            Message::Close(_) => break,
            _ => {}
        }
    }

    let (should_pause, others_listening) = {
        let mut rx = state.receivers.lock();
        let removed = rx.remove(&cid);
        let pause = removed
            .as_ref()
            .map(|c| c.pause_on_disconnect && c.listening)
            .unwrap_or(false);
        let others = rx.values().any(|c| c.listening);
        (pause, others)
    };
    state.udp_peers.lock().remove(&cid);
    writer.abort();
    info!("Receiver disconnected: {}", cid);

    if should_pause && !others_listening {
        let is_playing = state
            .now_playing_cache
            .lock()
            .as_ref()
            .map(|np| np.playing)
            .unwrap_or(false);
        if is_playing {
            info!("Pausing PC media on receiver disconnect (pause_on_disconnect)");
            state.media.send_media_action("pause").await;
        }
    }
}

async fn handle_ws_dashboard(
    ws: WebSocketUpgrade,
    State(state): State<Arc<AppState>>,
) -> Response {
    ws.on_upgrade(move |socket| serve_ws_dashboard(socket, state))
}

async fn serve_ws_dashboard(socket: WebSocket, state: Arc<AppState>) {
    let did = Uuid::new_v4().simple().to_string()[..8].to_string();
    let (mut ws_sender, mut ws_receiver) = socket.split();
    let (tx, mut rx) = mpsc::channel::<Message>(32);

    state.dashboards.lock().insert(did.clone(), tx.clone());
    state.refresh_active_clients();
    let _ = tx
        .send(Message::Text(
            json!({
                "type": "telemetry",
                "state": state.build_state_payload(),
            })
            .to_string()
            .into(),
        ))
        .await;

    let writer = tokio::spawn(async move {
        while let Some(msg) = rx.recv().await {
            if ws_sender.send(msg).await.is_err() {
                break;
            }
        }
    });

    while let Some(Ok(msg)) = ws_receiver.next().await {
        match msg {
            Message::Text(txt) => {
                if let Ok(data) = serde_json::from_str::<Value>(&txt) {
                    match state.apply_control_command(&data).await {
                        Ok(()) => {
                            let _ = tx
                                .send(Message::Text(
                                    json!({
                                        "type": "telemetry",
                                        "state": state.build_state_payload(),
                                    })
                                    .to_string()
                                    .into(),
                                ))
                                .await;
                        }
                        Err(err) => {
                            let _ = tx
                                .send(Message::Text(
                                    json!({ "type": "error", "message": err })
                                        .to_string()
                                        .into(),
                                ))
                                .await;
                        }
                    }
                }
            }
            Message::Close(_) => break,
            _ => {}
        }
    }

    state.dashboards.lock().remove(&did);
    state.refresh_active_clients();
    writer.abort();
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::{TcpListener, TcpStream};
    use tokio_tungstenite::connect_async;
    use tokio_tungstenite::tungstenite::Message as WsMsg;

    async fn http_get(addr: SocketAddr, path: &str, range: Option<&str>) -> (u16, String, Vec<u8>) {
        let mut stream = TcpStream::connect(addr).await.unwrap();
        let mut req = format!("GET {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n");
        if let Some(r) = range {
            req.push_str(&format!("Range: {r}\r\n"));
        }
        req.push_str("\r\n");
        stream.write_all(req.as_bytes()).await.unwrap();

        let mut raw = Vec::new();
        stream.read_to_end(&mut raw).await.unwrap();
        let split = raw
            .windows(4)
            .position(|w| w == b"\r\n\r\n")
            .expect("missing HTTP header terminator");
        let head = String::from_utf8_lossy(&raw[..split]).to_string();
        let body = raw[split + 4..].to_vec();
        let status: u16 = head
            .lines()
            .next()
            .unwrap()
            .split_whitespace()
            .nth(1)
            .unwrap()
            .parse()
            .unwrap();
        (status, head, body)
    }

    #[tokio::test]
    async fn server_routes_hls_ws_and_udp_work() {
        let tcp = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = tcp.local_addr().unwrap();
        let udp = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let udp_port = udp.local_addr().unwrap().port();

        let frontend_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .unwrap()
            .join("frontend");
        let audio = AudioEngine::new();
        let media = Arc::new(MediaController::new());
        let tunnel = PublicTunnel::new(addr.port());
        let state = AppState::new(
            "127.0.0.1".to_string(),
            addr.port(),
            udp_port,
            frontend_dir,
            audio,
            media,
            tunnel,
        );

        run_background_tasks(Arc::clone(&state), Arc::clone(&udp)).await;
        let router = build_router(Arc::clone(&state));
        tokio::spawn(async move {
            axum::serve(tcp, router.into_make_service_with_connect_info::<SocketAddr>())
                .tcp_nodelay(true)
                .await
                .unwrap();
        });

        // 1. HTML, API, QR
        let (st_root, _, _) = http_get(addr, "/", None).await;
        assert_eq!(st_root, 200);
        let (st_recv, _, _) = http_get(addr, "/receiver", None).await;
        assert_eq!(st_recv, 200);
        let (st_api, _, body_api) = http_get(addr, "/api/status", None).await;
        assert_eq!(st_api, 200);
        let json_api: Value = serde_json::from_slice(&body_api).unwrap();
        assert_eq!(json_api["engine"], "rust");
        assert_eq!(json_api["udp_port"], udp_port);
        let (st_qr, head_qr, body_qr) = http_get(addr, "/api/qr.svg", None).await;
        assert_eq!(st_qr, 200);
        assert!(head_qr.contains("image/svg+xml"));
        assert!(String::from_utf8_lossy(&body_qr).contains("<svg"));

        // 2. HLS playlist & segment with Range 206
        let (st_m3u8, _, body_m3u8) = http_get(addr, "/hls/live.m3u8", None).await;
        assert_eq!(st_m3u8, 200);
        let playlist = String::from_utf8(body_m3u8).unwrap();
        let seg_path = playlist
            .lines()
            .find(|l| l.starts_with("/hls/seg_"))
            .unwrap();
        let (st_seg, _, full_seg) = http_get(addr, seg_path, None).await;
        assert_eq!(st_seg, 200);
        assert_eq!(full_seg[0], 0x47);
        let (st_range, head_range, part) = http_get(addr, seg_path, Some("bytes=0-1")).await;
        assert_eq!(st_range, 206);
        assert!(head_range.to_ascii_lowercase().contains("bytes 0-1/"));
        assert_eq!(part, full_seg[..2]);

        // 3. WebSocket handshake + ping + settings + UDP handshake
        let ws_url = format!("ws://{addr}/ws/receiver");
        let (mut ws, _) = connect_async(&ws_url).await.unwrap();
        let welcome_txt = match ws.next().await.unwrap().unwrap() {
            WsMsg::Text(t) => t,
            other => panic!("unexpected msg: {other:?}"),
        };
        let welcome: Value = serde_json::from_str(&welcome_txt).unwrap();
        assert_eq!(welcome["type"], "welcome");
        let cid = welcome["client_id"].as_str().unwrap().to_string();
        assert_eq!(welcome["udp_port"], udp_port);

        ws.send(WsMsg::Text(json!({"type": "ping", "ts": 77}).to_string().into()))
            .await
            .unwrap();
        let pong_txt = match ws.next().await.unwrap().unwrap() {
            WsMsg::Text(t) => t,
            other => panic!("unexpected msg: {other:?}"),
        };
        let pong: Value = serde_json::from_str(&pong_txt).unwrap();
        assert_eq!(pong["type"], "pong");
        assert_eq!(pong["ts"], 77);

        ws.send(WsMsg::Text(
            json!({"type": "latency_mode", "mode": "game"}).to_string().into(),
        ))
        .await
        .unwrap();
        let lat_txt = match ws.next().await.unwrap().unwrap() {
            WsMsg::Text(t) => t,
            other => panic!("unexpected msg: {other:?}"),
        };
        let lat: Value = serde_json::from_str(&lat_txt).unwrap();
        assert_eq!(lat["type"], "latency_mode_updated");
        assert_eq!(lat["frame_ms"], 5);

        // 4. UDP registration ACK
        let cli_udp = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let mut hello = vec![UDP_HELLO];
        hello.extend_from_slice(cid.as_bytes());
        cli_udp
            .send_to(&hello, SocketAddr::from(([127, 0, 0, 1], udp_port)))
            .await
            .unwrap();
        let mut ack = [0u8; 16];
        let (n, _) = tokio::time::timeout(Duration::from_secs(2), cli_udp.recv_from(&mut ack))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(n, 1);
        assert_eq!(ack[0], UDP_ACK);
    }
}
