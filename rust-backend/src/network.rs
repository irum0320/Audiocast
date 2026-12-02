use std::net::UdpSocket;

use mdns_sd::{IfKind, ServiceDaemon, ServiceInfo};
use qrcode::render::svg;
use qrcode::{EcLevel, QrCode};
use tracing::warn;

pub fn get_lan_ip() -> String {
    if let Ok(sock) = UdpSocket::bind("0.0.0.0:0") {
        if sock.connect("8.8.8.8:80").is_ok() {
            if let Ok(addr) = sock.local_addr() {
                let ip = addr.ip().to_string();
                if !ip.starts_with("127.") {
                    return ip;
                }
            }
        }
    }
    "127.0.0.1".to_string()
}

pub fn generate_qr_svg(url: &str) -> String {
    match QrCode::with_error_correction_level(url.as_bytes(), EcLevel::M) {
        Ok(code) => code
            .render::<svg::Color>()
            .min_dimensions(200, 200)
            .dark_color(svg::Color("#000000"))
            .light_color(svg::Color("#ffffff"))
            .build(),
        Err(_) => r#"<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200"></svg>"#.to_string(),
    }
}

pub struct MdnsAdvertiser {
    daemon: Option<ServiceDaemon>,
    fullname: Option<String>,
}

impl MdnsAdvertiser {
    pub fn start(host_ip: &str, port: u16, udp_port: u16) -> Self {
        let daemon = match ServiceDaemon::new() {
            Ok(d) => {
                let _ = d.disable_interface(IfKind::IPv6);
                d
            }
            Err(e) => {
                warn!("mDNS daemon unavailable: {e}");
                return Self {
                    daemon: None,
                    fullname: None,
                };
            }
        };

        let hostname = std::env::var("COMPUTERNAME").unwrap_or_else(|_| "MyAudioCast".to_string());
        let host_label = format!("{hostname}.local.");
        let udp_str = udp_port.to_string();
        let props = [
            ("version", "2"),
            ("codecs", "opus,pcm"),
            ("transports", "udp,tcp"),
            ("ws", "/ws/receiver"),
            ("udp_port", udp_str.as_str()),
        ];

        match ServiceInfo::new(
            "_myaudiocast._tcp.local.",
            &hostname,
            &host_label,
            host_ip,
            port,
            &props[..],
        ) {
            Ok(info) => {
                let fullname = info.get_fullname().to_string();
                if let Err(e) = daemon.register(info) {
                    warn!("mDNS register failed: {e}");
                    let _ = daemon.shutdown();
                    return Self {
                        daemon: None,
                        fullname: None,
                    };
                }
                tracing::info!(
                    "mDNS registered {} at {}:{} (UDP:{})",
                    fullname,
                    host_ip,
                    port,
                    udp_port
                );
                Self {
                    daemon: Some(daemon),
                    fullname: Some(fullname),
                }
            }
            Err(e) => {
                warn!("mDNS ServiceInfo failed: {e}");
                let _ = daemon.shutdown();
                Self {
                    daemon: None,
                    fullname: None,
                }
            }
        }
    }

    pub fn stop(&mut self) {
        if let Some(daemon) = self.daemon.take() {
            if let Some(name) = self.fullname.take() {
                if let Ok(rx) = daemon.unregister(&name) {
                    let _ = rx.recv_timeout(std::time::Duration::from_millis(200));
                }
            }
            let _ = daemon.shutdown();
        }
    }
}

impl Drop for MdnsAdvertiser {
    fn drop(&mut self) {
        self.stop();
    }
}
