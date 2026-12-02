use std::net::{IpAddr, Ipv4Addr, UdpSocket};
use std::path::PathBuf;
use std::process::Stdio;
use std::sync::Arc;

use mdns_sd::{IfKind, ServiceDaemon, ServiceInfo};
use parking_lot::Mutex;
use qrcode::render::svg;
use qrcode::{EcLevel, QrCode};
use tokio::io::{AsyncBufReadExt, BufReader};
use tokio::process::{Child, Command};
use tokio::task::JoinHandle;
use tracing::{info, warn};

fn is_cgnat_tailscale(ip: Ipv4Addr) -> bool {
    let o = ip.octets();
    o[0] == 100 && (64..=127).contains(&o[1])
}

pub fn get_lan_ip() -> String {
    if let Ok(sock) = UdpSocket::bind("0.0.0.0:0") {
        if sock.connect("8.8.8.8:80").is_ok() {
            if let Ok(addr) = sock.local_addr() {
                if let IpAddr::V4(v4) = addr.ip() {
                    if !v4.is_loopback() && !v4.is_link_local() && !is_cgnat_tailscale(v4) {
                        return v4.to_string();
                    }
                }
            }
        }
    }
    if let Ok(ifaces) = if_addrs::get_if_addrs() {
        for iface in &ifaces {
            let name_lc = iface.name.to_ascii_lowercase();
            if name_lc.contains("vethernet") || name_lc.contains("wsl") || name_lc.contains("tailscale") {
                continue;
            }
            if let IpAddr::V4(v4) = iface.ip() {
                if v4.is_private() {
                    return v4.to_string();
                }
            }
        }
    }
    "127.0.0.1".to_string()
}

pub fn get_tailscale_ip() -> Option<String> {
    if let Ok(sock) = UdpSocket::bind("0.0.0.0:0") {
        if sock.connect("100.100.100.100:80").is_ok() {
            if let Ok(addr) = sock.local_addr() {
                if let IpAddr::V4(v4) = addr.ip() {
                    if is_cgnat_tailscale(v4) {
                        return Some(v4.to_string());
                    }
                }
            }
        }
    }
    if let Ok(ifaces) = if_addrs::get_if_addrs() {
        for iface in ifaces {
            if let IpAddr::V4(v4) = iface.ip() {
                if is_cgnat_tailscale(v4) {
                    return Some(v4.to_string());
                }
            }
        }
    }
    None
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

fn find_cloudflared_binary() -> Option<PathBuf> {
    let mut candidates = vec![
        PathBuf::from(r"C:\Program Files (x86)\cloudflared\cloudflared.exe"),
        PathBuf::from(r"C:\Program Files\cloudflared\cloudflared.exe"),
    ];
    if let Ok(local) = std::env::var("LOCALAPPDATA") {
        candidates.push(PathBuf::from(&local).join(r"Microsoft\WinGet\Links\cloudflared.exe"));
    }
    for c in candidates {
        if c.is_file() {
            return Some(c);
        }
    }
    if std::process::Command::new("cloudflared")
        .arg("--version")
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok()
    {
        return Some(PathBuf::from("cloudflared"));
    }
    None
}

fn extract_trycloudflare_url(line: &str) -> Option<String> {
    let start = line.find("https://")?;
    let rest = &line[start..];
    let end = rest
        .find(|c: char| c.is_whitespace() || c == '"' || c == '\'' || c == '|')
        .unwrap_or(rest.len());
    let candidate = rest[..end].trim_end_matches('/');
    if candidate.ends_with(".trycloudflare.com") && candidate.len() > "https://a.trycloudflare.com".len() {
        Some(candidate.to_string())
    } else {
        None
    }
}

struct TunnelInner {
    enabled: bool,
    base_url: Option<String>,
    child: Option<Child>,
    reader_task: Option<JoinHandle<()>>,
}

pub struct PublicTunnel {
    port: u16,
    inner: Arc<Mutex<TunnelInner>>,
}

impl PublicTunnel {
    pub fn new(port: u16) -> Arc<Self> {
        Arc::new(Self {
            port,
            inner: Arc::new(Mutex::new(TunnelInner {
                enabled: false,
                base_url: None,
                child: None,
                reader_task: None,
            })),
        })
    }

    pub fn base_url(&self) -> Option<String> {
        self.inner.lock().base_url.clone()
    }

    pub fn is_enabled(&self) -> bool {
        self.inner.lock().enabled
    }

    pub fn is_available() -> bool {
        find_cloudflared_binary().is_some()
    }

    pub fn start(self: &Arc<Self>) -> Result<(), String> {
        let mut guard = self.inner.lock();
        if guard.enabled {
            return Ok(());
        }
        let bin = find_cloudflared_binary()
            .ok_or_else(|| "cloudflared.exe not found on system".to_string())?;

        let mut cmd = Command::new(bin);
        cmd.args([
            "tunnel",
            "--url",
            &format!("http://127.0.0.1:{}", self.port),
            "--no-autoupdate",
        ])
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .kill_on_drop(true);

        #[cfg(windows)]
        {
            const CREATE_NO_WINDOW: u32 = 0x0800_0000;
            cmd.creation_flags(CREATE_NO_WINDOW);
        }

        let mut child = cmd
            .spawn()
            .map_err(|e| format!("Failed to launch cloudflared: {e}"))?;
        let stderr = child
            .stderr
            .take()
            .ok_or_else(|| "Failed to capture cloudflared stderr".to_string())?;

        guard.enabled = true;
        guard.base_url = None;
        guard.child = Some(child);

        let inner_ref = Arc::clone(&self.inner);
        let task = tokio::spawn(async move {
            let mut lines = BufReader::new(stderr).lines();
            while let Ok(Some(line)) = lines.next_line().await {
                if let Some(url) = extract_trycloudflare_url(&line) {
                    info!("Public 5G Tunnel ready: {url}/receiver");
                    inner_ref.lock().base_url = Some(url);
                }
            }
        });
        guard.reader_task = Some(task);
        Ok(())
    }

    pub fn stop(&self) {
        let mut guard = self.inner.lock();
        guard.enabled = false;
        guard.base_url = None;
        if let Some(task) = guard.reader_task.take() {
            task.abort();
        }
        if let Some(mut child) = guard.child.take() {
            let _ = child.start_kill();
        }
    }
}

impl Drop for PublicTunnel {
    fn drop(&mut self) {
        self.stop();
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_trycloudflare_url_from_log_line() {
        let line = "2026-12-02T11:00:00Z INF |  https://cool-sound-1234.trycloudflare.com  |";
        assert_eq!(
            extract_trycloudflare_url(line),
            Some("https://cool-sound-1234.trycloudflare.com".to_string())
        );
    }
}
