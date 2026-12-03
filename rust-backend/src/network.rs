use std::net::{IpAddr, Ipv4Addr, UdpSocket};
use std::path::PathBuf;
use std::process::Stdio;
use std::sync::Arc;

use mdns_sd::{IfKind, ServiceDaemon, ServiceInfo};
use parking_lot::Mutex;
use qrcode::render::svg;
use qrcode::{EcLevel, QrCode};
use tokio::io::{AsyncBufReadExt, BufReader};
use tokio::process::Command;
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
    let mut candidates = Vec::new();
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            candidates.push(dir.join("cloudflared.exe"));
        }
    }
    candidates.push(PathBuf::from(r"C:\Program Files (x86)\cloudflared\cloudflared.exe"));
    candidates.push(PathBuf::from(r"C:\Program Files\cloudflared\cloudflared.exe"));
    if let Ok(local) = std::env::var("LOCALAPPDATA") {
        candidates.push(PathBuf::from(&local).join(r"MyAudioCast\cloudflared.exe"));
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
    status: String,
    supervisor: Option<JoinHandle<()>>,
}

pub struct PublicTunnel {
    port: u16,
    inner: Arc<Mutex<TunnelInner>>,
}

#[cfg(windows)]
mod job {
    use std::sync::OnceLock;
    use windows::Win32::Foundation::HANDLE;
    use windows::Win32::System::JobObjects::{
        AssignProcessToJobObject, CreateJobObjectW, JobObjectExtendedLimitInformation,
        SetInformationJobObject, JOBOBJECT_EXTENDED_LIMIT_INFORMATION,
        JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
    };

    struct JobHandle(HANDLE);
    unsafe impl Send for JobHandle {}
    unsafe impl Sync for JobHandle {}

    static JOB: OnceLock<Option<JobHandle>> = OnceLock::new();

    fn job() -> Option<HANDLE> {
        JOB.get_or_init(|| unsafe {
            let h = CreateJobObjectW(None, None).ok()?;
            let mut info = JOBOBJECT_EXTENDED_LIMIT_INFORMATION::default();
            info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            SetInformationJobObject(
                h,
                JobObjectExtendedLimitInformation,
                &info as *const _ as *const core::ffi::c_void,
                std::mem::size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>() as u32,
            )
            .ok()?;
            Some(JobHandle(h))
        })
        .as_ref()
        .map(|j| j.0)
    }

    /// Ties the child to this process: when myaudiocast exits for any reason
    /// (Ctrl+C, closing the console window, crash) Windows kills cloudflared too.
    pub fn bind_child(raw: std::os::windows::io::RawHandle) {
        if let Some(j) = job() {
            unsafe {
                let _ = AssignProcessToJobObject(j, HANDLE(raw));
            }
        }
    }
}

/// Kill cloudflared processes left over from a previous run that still point at our port.
fn kill_stale_cloudflared(port: u16) {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        let script = format!(
            "Get-CimInstance Win32_Process -Filter \"Name='cloudflared.exe'\" | Where-Object {{ $_.CommandLine -like '*127.0.0.1:{port}*' }} | ForEach-Object {{ Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }}"
        );
        let _ = std::process::Command::new("powershell")
            .args(["-NoProfile", "-NonInteractive", "-Command", &script])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .creation_flags(CREATE_NO_WINDOW)
            .status();
    }
    #[cfg(not(windows))]
    let _ = port;
}

impl PublicTunnel {
    pub fn new(port: u16) -> Arc<Self> {
        Arc::new(Self {
            port,
            inner: Arc::new(Mutex::new(TunnelInner {
                enabled: false,
                base_url: None,
                status: "off".to_string(),
                supervisor: None,
            })),
        })
    }

    pub fn base_url(&self) -> Option<String> {
        self.inner.lock().base_url.clone()
    }

    pub fn is_enabled(&self) -> bool {
        self.inner.lock().enabled
    }

    pub fn status(&self) -> String {
        self.inner.lock().status.clone()
    }

    pub fn is_available() -> bool {
        find_cloudflared_binary().is_some()
    }

    pub fn start(self: &Arc<Self>) -> Result<(), String> {
        let bin = find_cloudflared_binary()
            .ok_or_else(|| "cloudflared.exe not found on system".to_string())?;
        let mut guard = self.inner.lock();
        if guard.enabled {
            return Ok(());
        }
        guard.enabled = true;
        guard.base_url = None;
        guard.status = "starting".to_string();

        let port = self.port;
        let inner_ref = Arc::clone(&self.inner);
        let task = tokio::spawn(async move {
            let _ = tokio::task::spawn_blocking(move || kill_stale_cloudflared(port)).await;
            let mut backoff_secs: u64 = 8;
            loop {
                if !inner_ref.lock().enabled {
                    break;
                }
                let mut cmd = Command::new(&bin);
                cmd.args([
                    "tunnel",
                    "--url",
                    &format!("http://127.0.0.1:{port}"),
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

                let mut child = match cmd.spawn() {
                    Ok(c) => c,
                    Err(e) => {
                        warn!("Failed to launch cloudflared: {e}");
                        inner_ref.lock().status = format!("error: {e}");
                        break;
                    }
                };
                #[cfg(windows)]
                if let Some(raw) = child.raw_handle() {
                    job::bind_child(raw);
                }

                let mut rate_limited = false;
                let mut got_url = false;
                if let Some(stderr) = child.stderr.take() {
                    let mut lines = BufReader::new(stderr).lines();
                    while let Ok(Some(line)) = lines.next_line().await {
                        if line.contains("429") {
                            rate_limited = true;
                        }
                        if let Some(url) = extract_trycloudflare_url(&line) {
                            info!("Public 5G Tunnel ready: {url}/receiver");
                            let mut g = inner_ref.lock();
                            g.base_url = Some(url);
                            g.status = "ready".to_string();
                            got_url = true;
                            backoff_secs = 8;
                        }
                    }
                }
                let _ = child.wait().await;

                {
                    let mut g = inner_ref.lock();
                    g.base_url = None;
                    if !g.enabled {
                        g.status = "off".to_string();
                        break;
                    }
                    g.status = if rate_limited {
                        format!("rate_limited:{backoff_secs}")
                    } else {
                        format!("retrying:{backoff_secs}")
                    };
                }
                warn!(
                    "cloudflared exited ({}), retrying in {backoff_secs}s",
                    if rate_limited { "Cloudflare 429 rate limit" } else if got_url { "tunnel dropped" } else { "no URL" }
                );
                tokio::time::sleep(std::time::Duration::from_secs(backoff_secs)).await;
                backoff_secs = (backoff_secs * 2).min(60);
            }
        });
        guard.supervisor = Some(task);
        Ok(())
    }

    pub fn stop(&self) {
        let mut guard = self.inner.lock();
        guard.enabled = false;
        guard.base_url = None;
        guard.status = "off".to_string();
        // Aborting the supervisor drops the Child, and kill_on_drop terminates cloudflared.
        if let Some(task) = guard.supervisor.take() {
            task.abort();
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
