#![cfg_attr(all(windows, not(test)), windows_subsystem = "windows")]

mod audio;
mod hls;
mod media;
mod network;
mod process_audio;
mod protocol;
mod server;
mod tray;

use std::fs::OpenOptions;
use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::{mpsc as std_mpsc, Arc};

use tokio::net::{TcpListener, UdpSocket};
use tokio::sync::oneshot;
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
    minimized: bool,
    no_mdns: bool,
    no_tunnel: bool,
    no_tray: bool,
}

fn parse_args() -> CliArgs {
    let mut host = "0.0.0.0".to_string();
    let mut port = 8765u16;
    let mut udp_port = None;
    let mut minimized = false;
    let mut no_mdns = false;
    let mut no_tunnel = false;
    let mut no_tray = false;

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
            "--no-browser" | "--minimized" => minimized = true,
            "--no-mdns" => no_mdns = true,
            "--no-tunnel" => no_tunnel = true,
            "--no-tray" => no_tray = true,
            _ => {}
        }
    }

    CliArgs {
        host,
        port,
        udp_port,
        minimized,
        no_mdns,
        no_tunnel,
        no_tray,
    }
}

fn init_logging() {
    let filter = EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info"));
    let log_path = std::env::var("LOCALAPPDATA")
        .map(|d| PathBuf::from(d).join("MyAudioCast").join("myaudiocast.log"))
        .unwrap_or_else(|_| PathBuf::from("myaudiocast.log"));

    if let Some(parent) = log_path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }

    if let Ok(file) = OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(true)
        .open(&log_path)
    {
        let _ = tracing_subscriber::fmt()
            .with_env_filter(filter)
            .with_ansi(false)
            .with_writer(std::sync::Mutex::new(file))
            .try_init();
    } else {
        let _ = tracing_subscriber::fmt().with_env_filter(filter).try_init();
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
        .unwrap_or_else(|| PathBuf::from("__embedded__"))
}

fn main() {
    init_logging();
    let cli = parse_args();

    // Prevent duplicate instances: if already running in tray, pop open its dashboard and exit.
    #[cfg(windows)]
    let _single_instance = {
        match tray::acquire_single_instance() {
            Some(guard) => guard,
            None => {
                if !cli.minimized {
                    tray::open_dashboard_window(&format!("http://127.0.0.1:{}/", cli.port));
                }
                return;
            }
        }
    };

    let (ready_tx, ready_rx) = std_mpsc::channel::<Result<Arc<AppState>, String>>();
    let (shutdown_tx, shutdown_rx) = oneshot::channel::<()>();

    let host = cli.host.clone();
    let port = cli.port;
    let udp_port_opt = cli.udp_port;
    let no_mdns = cli.no_mdns;
    let no_tunnel = cli.no_tunnel;

    let server_thread = std::thread::Builder::new()
        .name("audiocast-runtime".to_string())
        .spawn(move || {
            let rt = tokio::runtime::Builder::new_multi_thread()
                .enable_all()
                .build()
                .expect("Failed to create Tokio runtime");

            rt.block_on(async move {
                let lan_ip = get_lan_ip();
                let ts_ip = get_tailscale_ip();
                let udp_port = udp_port_opt.unwrap_or(port);
                let frontend_dir = locate_frontend_dir();

                let tcp_addr: SocketAddr = match format!("{host}:{port}").parse() {
                    Ok(a) => a,
                    Err(e) => {
                        let _ = ready_tx.send(Err(format!("Invalid TCP address: {e}")));
                        return;
                    }
                };
                let udp_addr: SocketAddr = match format!("{host}:{udp_port}").parse() {
                    Ok(a) => a,
                    Err(e) => {
                        let _ = ready_tx.send(Err(format!("Invalid UDP address: {e}")));
                        return;
                    }
                };

                let tcp_listener = match TcpListener::bind(tcp_addr).await {
                    Ok(l) => l,
                    Err(e) => {
                        let _ = ready_tx.send(Err(format!("Failed to bind TCP {tcp_addr}: {e}")));
                        return;
                    }
                };
                let actual_port = tcp_listener.local_addr().unwrap().port();
                let udp_socket = match UdpSocket::bind(udp_addr).await {
                    Ok(s) => Arc::new(s),
                    Err(e) => {
                        let _ = ready_tx.send(Err(format!("Failed to bind UDP {udp_addr}: {e}")));
                        return;
                    }
                };
                let actual_udp_port = udp_socket.local_addr().unwrap().port();

                let audio = AudioEngine::new();
                audio.start();
                let media = Arc::new(MediaController::new());
                let tunnel = PublicTunnel::new(actual_port);
                if !no_tunnel && PublicTunnel::is_available() {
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

                let mut mdns = if no_mdns {
                    None
                } else {
                    Some(MdnsAdvertiser::start(&lan_ip, actual_port, actual_udp_port))
                };

                run_background_tasks(Arc::clone(&state), Arc::clone(&udp_socket)).await;

                info!(
                    "MyAudioCast ready | Dashboard: http://127.0.0.1:{actual_port}/ | LAN: {lan_ip} | TS: {:?} | UDP: {actual_udp_port}",
                    ts_ip
                );

                let _ = ready_tx.send(Ok(Arc::clone(&state)));

                let router = build_router(Arc::clone(&state));
                let shutdown = async {
                    tokio::select! {
                        _ = shutdown_rx => {}
                        _ = tokio::signal::ctrl_c() => {}
                    }
                    info!("Shutting down MyAudioCast...");
                };

                if let Err(e) = axum::serve(
                    tcp_listener,
                    router.into_make_service_with_connect_info::<SocketAddr>(),
                )
                .tcp_nodelay(true)
                .with_graceful_shutdown(shutdown)
                .await
                {
                    warn!("HTTP server exited with error: {e}");
                }

                tunnel.stop();
                if let Some(ref mut adv) = mdns {
                    adv.stop();
                }
                audio.stop();
            });
        })
        .expect("Failed to spawn server thread");

    let state = match ready_rx.recv() {
        Ok(Ok(st)) => st,
        Ok(Err(err)) => {
            warn!("MyAudioCast startup failed: {err}");
            let _ = server_thread.join();
            return;
        }
        Err(_) => {
            let _ = server_thread.join();
            return;
        }
    };

    if !cli.minimized {
        tray::open_dashboard_window(&format!("http://127.0.0.1:{}/", state.port));
    }

    #[cfg(windows)]
    if !cli.no_tray {
        tray::run_tray_loop(state, shutdown_tx);
    } else {
        let _ = server_thread.join();
        return;
    }

    #[cfg(not(windows))]
    let _ = shutdown_tx;

    let _ = server_thread.join();
}
