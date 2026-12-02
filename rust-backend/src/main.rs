mod audio;
mod hls;
mod media;
mod network;
mod protocol;
mod server;

use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::Arc;

use tokio::net::{TcpListener, UdpSocket};
use tracing::{info, warn};
use tracing_subscriber::EnvFilter;

use crate::audio::AudioEngine;
use crate::media::MediaController;
use crate::network::{get_lan_ip, get_tailscale_ip, MdnsAdvertiser, PublicTunnel};
use crate::server::{build_router, run_background_tasks, AppState};

struct CliArgs {
    host: String,
    port: u16,
    udp_port: Option<u16>,
    no_browser: bool,
    no_mdns: bool,
    no_tunnel: bool,
}

fn parse_args() -> CliArgs {
    let mut host = "0.0.0.0".to_string();
    let mut port = 8765u16;
    let mut udp_port = None;
    let mut no_browser = false;
    let mut no_mdns = false;
    let mut no_tunnel = false;

    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--host" => {
                if let Some(v) = args.next() {
                    host = v;
                }
            }
            "--port" => {
                if let Some(v) = args.next() {
                    if let Ok(p) = v.parse::<u16>() {
                        port = p;
                    }
                }
            }
            "--udp-port" => {
                if let Some(v) = args.next() {
                    if let Ok(p) = v.parse::<u16>() {
                        udp_port = Some(p);
                    }
                }
            }
            "--no-browser" => no_browser = true,
            "--no-mdns" => no_mdns = true,
            "--no-tunnel" => no_tunnel = true,
            _ => {}
        }
    }

    CliArgs {
        host,
        port,
        udp_port,
        no_browser,
        no_mdns,
        no_tunnel,
    }
}

fn locate_frontend_dir() -> PathBuf {
    let mut candidates = Vec::new();
    if let Ok(cwd) = std::env::current_dir() {
        candidates.push(cwd.join("frontend"));
        if let Some(p) = cwd.parent() {
            candidates.push(p.join("frontend"));
        }
    }
    if let Ok(exe) = std::env::current_exe() {
        for anc in exe.ancestors().skip(1).take(5) {
            candidates.push(anc.join("frontend"));
        }
    }
    candidates
        .into_iter()
        .find(|p| p.join("dashboard.html").is_file())
        .unwrap_or_else(|| PathBuf::from("frontend"))
}

fn open_browser(url: &str) {
    let _ = std::process::Command::new("cmd")
        .args(["/C", "start", "", url])
        .spawn();
}

#[tokio::main]
async fn main() {
    let filter = EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info"));
    tracing_subscriber::fmt().with_env_filter(filter).init();

    let cli = parse_args();
    let lan_ip = get_lan_ip();
    let ts_ip = get_tailscale_ip();
    let udp_port = cli.udp_port.unwrap_or(cli.port);
    let frontend_dir = locate_frontend_dir();

    let tcp_addr: SocketAddr = format!("{}:{}", cli.host, cli.port)
        .parse()
        .expect("Invalid TCP listen address");
    let udp_addr: SocketAddr = format!("{}:{}", cli.host, udp_port)
        .parse()
        .expect("Invalid UDP listen address");

    let tcp_listener = TcpListener::bind(tcp_addr)
        .await
        .expect("Failed to bind TCP HTTP/WS port");
    let actual_port = tcp_listener.local_addr().unwrap().port();
    let udp_socket = Arc::new(
        UdpSocket::bind(udp_addr)
            .await
            .expect("Failed to bind UDP audio port"),
    );
    let actual_udp_port = udp_socket.local_addr().unwrap().port();

    let audio = AudioEngine::new();
    audio.start();
    let media = Arc::new(MediaController::new());
    let tunnel = PublicTunnel::new(actual_port);
    if !cli.no_tunnel && PublicTunnel::is_available() {
        if let Err(e) = tunnel.start() {
            warn!("External 5G tunnel could not start automatically: {e}");
        }
    }

    let state = AppState::new(
        lan_ip.clone(),
        actual_port,
        actual_udp_port,
        frontend_dir,
        Arc::clone(&audio),
        media,
        Arc::clone(&tunnel),
    );

    let mut mdns = if cli.no_mdns {
        None
    } else {
        Some(MdnsAdvertiser::start(&lan_ip, actual_port, actual_udp_port))
    };

    run_background_tasks(Arc::clone(&state), Arc::clone(&udp_socket)).await;

    let dash_url = format!("http://127.0.0.1:{actual_port}/");
    let recv_url = format!("http://{lan_ip}:{actual_port}/receiver");

    println!();
    println!("============================================================");
    println!("  MyAudioCast Ready (Native Rust + LAN / Tailscale / 5G)");
    println!("  PC Dashboard   : {dash_url}");
    println!("  Wi-Fi Receiver : {recv_url}");
    if let Some(ref ts) = ts_ip {
        println!("  Tailscale IP   : http://{ts}:{actual_port}/receiver (App IP: {ts})");
    }
    if tunnel.is_enabled() {
        println!("  5G Public URL  : Initializing Cloudflare Tunnel (check Dashboard)...");
    }
    println!("  UDP Audio Port : {actual_udp_port}");
    println!("============================================================");
    println!();

    if !cli.no_browser {
        open_browser(&dash_url);
    }

    let router = build_router(Arc::clone(&state));
    let shutdown = async {
        let _ = tokio::signal::ctrl_c().await;
        info!("Shutting down MyAudioCast...");
    };

    axum::serve(
        tcp_listener,
        router.into_make_service_with_connect_info::<SocketAddr>(),
    )
    .tcp_nodelay(true)
    .with_graceful_shutdown(shutdown)
    .await
    .expect("Server error");

    tunnel.stop();
    if let Some(ref mut adv) = mdns {
        adv.stop();
    }
    audio.stop();
}
