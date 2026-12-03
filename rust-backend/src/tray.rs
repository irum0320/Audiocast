use std::path::PathBuf;
use std::process::Command;

/// Opens the PC Dashboard in a clean standalone app window (Edge/Chrome --app mode)
/// with automatic fallback to the user's default browser.
pub fn open_dashboard_window(url: &str) {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;

        let app_browsers = [
            PathBuf::from(r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"),
            PathBuf::from(r"C:\Program Files\Microsoft\Edge\Application\msedge.exe"),
            PathBuf::from(r"C:\Program Files\Google\Chrome\Application\chrome.exe"),
            PathBuf::from(r"C:\Program Files (x86)\Google\Chrome\Application\chrome.exe"),
        ];
        for browser in app_browsers {
            if browser.is_file() {
                let mut cmd = Command::new(browser);
                cmd.args([
                    &format!("--app={url}"),
                    "--window-size=980,780",
                ])
                .creation_flags(CREATE_NO_WINDOW);
                if cmd.spawn().is_ok() {
                    return;
                }
            }
        }
        let _ = Command::new("cmd")
            .args(["/C", "start", "", url])
            .creation_flags(CREATE_NO_WINDOW)
            .spawn();
    }
    #[cfg(not(windows))]
    {
        let _ = url;
    }
}

#[cfg(windows)]
mod win {
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use std::sync::Arc;

    use tokio::sync::oneshot;
    use tracing::info;
    use windows::core::{w, PCWSTR};
    use windows::Win32::Foundation::{
        CloseHandle, GetLastError, ERROR_ALREADY_EXISTS, HANDLE, HINSTANCE, HWND, LPARAM,
        LRESULT, POINT, WPARAM,
    };
    use windows::Win32::Graphics::Gdi::{
        CreateBitmap, CreateDIBSection, DeleteObject, BITMAPINFO, BITMAPINFOHEADER, BI_RGB,
        DIB_RGB_COLORS, HBITMAP, HDC,
    };
    use windows::Win32::System::DataExchange::{
        CloseClipboard, EmptyClipboard, OpenClipboard, SetClipboardData,
    };
    use windows::Win32::System::LibraryLoader::GetModuleHandleW;
    use windows::Win32::System::Memory::{GlobalAlloc, GlobalLock, GlobalUnlock, GMEM_MOVEABLE};
    use windows::Win32::System::Registry::{
        RegCloseKey, RegDeleteValueW, RegOpenKeyExW, RegQueryValueExW, RegSetValueExW, HKEY,
        HKEY_CURRENT_USER, KEY_READ, KEY_WRITE, REG_SZ,
    };
    use windows::Win32::System::Threading::CreateMutexW;
    use windows::Win32::UI::Shell::{
        Shell_NotifyIconW, NIF_ICON, NIF_MESSAGE, NIF_TIP, NIM_ADD, NIM_DELETE, NIM_MODIFY,
        NOTIFYICONDATAW,
    };
    use windows::Win32::UI::WindowsAndMessaging::{
        AppendMenuW, CreateIconIndirect, CreatePopupMenu, CreateWindowExW, DefWindowProcW,
        DestroyIcon, DestroyMenu, DestroyWindow, DispatchMessageW, GetCursorPos, GetMessageW,
        GetWindowLongPtrW, KillTimer, PostQuitMessage, RegisterClassExW, SetForegroundWindow,
        SetMenuDefaultItem, SetTimer, SetWindowLongPtrW, TrackPopupMenuEx, TranslateMessage,
        CS_HREDRAW, CS_VREDRAW, GWLP_USERDATA, HICON, ICONINFO, MF_CHECKED, MF_GRAYED,
        MF_SEPARATOR, MF_STRING, MSG, TPM_BOTTOMALIGN, TPM_NONOTIFY, TPM_RETURNCMD, TPM_RIGHTALIGN,
        WM_DESTROY, WM_LBUTTONDBLCLK, WM_LBUTTONUP, WM_RBUTTONUP, WM_TIMER, WM_USER, WNDCLASSEXW,
        WS_OVERLAPPEDWINDOW,
    };

    use super::open_dashboard_window;
    use crate::server::AppState;

    const WM_TRAY_ICON: u32 = WM_USER + 1;
    const TRAY_ICON_ID: u32 = 1001;
    const TIMER_TIP_UPDATE: usize = 1;

    const IDM_OPEN_DASHBOARD: u32 = 101;
    const IDM_TOGGLE_STREAM: u32 = 102;
    const IDM_TOGGLE_AUTOSTART: u32 = 103;
    const IDM_COPY_REMOTE_URL: u32 = 104;
    const IDM_EXIT: u32 = 105;

    const RUN_SUBKEY: PCWSTR = w!(r"Software\Microsoft\Windows\CurrentVersion\Run");
    const RUN_VALUE: PCWSTR = w!("MyAudioCast");
    const CF_UNICODETEXT_FMT: u32 = 13;

    pub struct SingleInstanceGuard(HANDLE);

    impl Drop for SingleInstanceGuard {
        fn drop(&mut self) {
            if !self.0.is_invalid() {
                unsafe {
                    let _ = CloseHandle(self.0);
                }
            }
        }
    }

    /// Acquires a per-user named mutex. Returns None if another instance is already running.
    pub fn acquire_single_instance() -> Option<SingleInstanceGuard> {
        unsafe {
            let handle = CreateMutexW(None, false, w!("Local\\MyAudioCast_SingleInstance_v1")).ok()?;
            if GetLastError() == ERROR_ALREADY_EXISTS {
                let _ = CloseHandle(handle);
                return None;
            }
            Some(SingleInstanceGuard(handle))
        }
    }

    fn to_wide_null(s: &str) -> Vec<u16> {
        OsStr::new(s).encode_wide().chain(std::iter::once(0)).collect()
    }

    pub fn is_autostart_enabled() -> bool {
        unsafe {
            let mut hkey = HKEY::default();
            if RegOpenKeyExW(HKEY_CURRENT_USER, RUN_SUBKEY, 0, KEY_READ, &mut hkey).is_err() {
                return false;
            }
            let mut data_len = 0u32;
            let exists = RegQueryValueExW(hkey, RUN_VALUE, None, None, None, Some(&mut data_len))
                .is_ok()
                && data_len > 2;
            let _ = RegCloseKey(hkey);
            exists
        }
    }

    pub fn set_autostart_enabled(enabled: bool) -> Result<(), String> {
        unsafe {
            let mut hkey = HKEY::default();
            RegOpenKeyExW(HKEY_CURRENT_USER, RUN_SUBKEY, 0, KEY_WRITE, &mut hkey)
                .ok()
                .map_err(|e| format!("Failed to open Run registry key: {e}"))?;

            let res = if enabled {
                let exe = std::env::current_exe()
                    .map_err(|e| format!("Cannot resolve current exe path: {e}"))?;
                let cmd_val = format!("\"{}\" --minimized", exe.display());
                let wide = to_wide_null(&cmd_val);
                let bytes = std::slice::from_raw_parts(
                    wide.as_ptr() as *const u8,
                    wide.len() * std::mem::size_of::<u16>(),
                );
                RegSetValueExW(hkey, RUN_VALUE, 0, REG_SZ, Some(bytes))
                    .ok()
                    .map_err(|e| format!("Failed to write autostart value: {e}"))
            } else {
                let _ = RegDeleteValueW(hkey, RUN_VALUE);
                Ok(())
            };

            let _ = RegCloseKey(hkey);
            res
        }
    }

    fn copy_text_to_clipboard(hwnd: HWND, text: &str) {
        let wide = to_wide_null(text);
        let byte_len = wide.len() * std::mem::size_of::<u16>();
        unsafe {
            if OpenClipboard(hwnd).is_err() {
                return;
            }
            let _ = EmptyClipboard();
            if let Ok(hmem) = GlobalAlloc(GMEM_MOVEABLE, byte_len) {
                let ptr = GlobalLock(hmem) as *mut u16;
                if !ptr.is_null() {
                    std::ptr::copy_nonoverlapping(wide.as_ptr(), ptr, wide.len());
                    let _ = GlobalUnlock(hmem);
                    let _ = SetClipboardData(CF_UNICODETEXT_FMT, HANDLE(hmem.0));
                }
            }
            let _ = CloseClipboard();
        }
    }

    /// Generates a crisp 32x32 RGBA system tray icon (Apple blue rounded tile + white waveform bars).
    fn create_tray_icon() -> Option<HICON> {
        const SIZE: i32 = 32;
        unsafe {
            let bmi = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: SIZE,
                    biHeight: -SIZE, // top-down
                    biPlanes: 1,
                    biBitCount: 32,
                    biCompression: BI_RGB.0,
                    ..Default::default()
                },
                ..Default::default()
            };
            let mut bits: *mut core::ffi::c_void = std::ptr::null_mut();
            let color_bmp: HBITMAP =
                CreateDIBSection(HDC::default(), &bmi, DIB_RGB_COLORS, &mut bits, None, 0).ok()?;
            if bits.is_null() {
                let _ = DeleteObject(color_bmp);
                return None;
            }

            let pixels = std::slice::from_raw_parts_mut(bits as *mut u8, (SIZE * SIZE * 4) as usize);
            let r_outer = 7.0f32;

            for y in 0..SIZE {
                for x in 0..SIZE {
                    let fx = x as f32 + 0.5;
                    let fy = y as f32 + 0.5;
                    // Signed distance to rounded rectangle [2..30, 2..30]
                    let cx = (fx - 16.0).abs() - (14.0 - r_outer);
                    let cy = (fy - 16.0).abs() - (14.0 - r_outer);
                    let dist = cx.max(0.0).hypot(cy.max(0.0)) + cx.max(cy).min(0.0) - r_outer;
                    let alpha_f = (0.5 - dist).clamp(0.0, 1.0);

                    // Three vertical white waveform bars (left, center tall, right)
                    let in_bar = (fx >= 8.5 && fx <= 11.5 && fy >= 12.0 && fy <= 20.0)
                        || (fx >= 14.5 && fx <= 17.5 && fy >= 7.5 && fy <= 24.5)
                        || (fx >= 20.5 && fx <= 23.5 && fy >= 11.0 && fy <= 21.0);

                    let idx = ((y * SIZE + x) * 4) as usize;
                    if alpha_f > 0.01 {
                        let a = (alpha_f * 255.0).round() as u8;
                        let (r, g, b) = if in_bar {
                            (255u8, 255u8, 255u8)
                        } else {
                            // Subtle vertical gradient (#0A84FF -> #0066DD)
                            let t = (fy / 32.0).clamp(0.0, 1.0);
                            (
                                (10.0 * (1.0 - t)) as u8,
                                (132.0 * (1.0 - t) + 102.0 * t) as u8,
                                (255.0 * (1.0 - t) + 221.0 * t) as u8,
                            )
                        };
                        // BGRA premultiplied alpha
                        let af = a as f32 / 255.0;
                        pixels[idx] = (b as f32 * af) as u8;
                        pixels[idx + 1] = (g as f32 * af) as u8;
                        pixels[idx + 2] = (r as f32 * af) as u8;
                        pixels[idx + 3] = a;
                    } else {
                        pixels[idx] = 0;
                        pixels[idx + 1] = 0;
                        pixels[idx + 2] = 0;
                        pixels[idx + 3] = 0;
                    }
                }
            }

            let mask_bmp = CreateBitmap(SIZE, SIZE, 1, 1, None);
            let icon_info = ICONINFO {
                fIcon: true.into(),
                xHotspot: 0,
                yHotspot: 0,
                hbmMask: mask_bmp,
                hbmColor: color_bmp,
            };
            let icon = CreateIconIndirect(&icon_info).ok();
            let _ = DeleteObject(color_bmp);
            let _ = DeleteObject(mask_bmp);
            icon
        }
    }

    struct TrayContext {
        state: Arc<AppState>,
        shutdown_tx: Option<oneshot::Sender<()>>,
        icon: HICON,
    }

    fn write_tip(nid: &mut NOTIFYICONDATAW, text: &str) {
        let wide = to_wide_null(text);
        let max_len = nid.szTip.len() - 1;
        let count = wide.len().min(max_len);
        nid.szTip.fill(0);
        nid.szTip[..count].copy_from_slice(&wide[..count]);
        nid.szTip[max_len] = 0;
    }

    fn build_tooltip_text(state: &AppState) -> String {
        let kbps = state.audio.actual_kbps().round() as u32;
        let codec = state.audio.codec().as_str().to_uppercase();
        let streaming = state.audio.streaming();
        if streaming {
            format!("MyAudioCast · {} {} kbps · {}", codec, kbps, state.lan_ip)
        } else {
            format!("MyAudioCast · 일시정지됨 · {}", state.lan_ip)
        }
    }

    unsafe fn update_tray_tooltip(hwnd: HWND, ctx: &TrayContext) {
        let mut nid = NOTIFYICONDATAW {
            cbSize: std::mem::size_of::<NOTIFYICONDATAW>() as u32,
            hWnd: hwnd,
            uID: TRAY_ICON_ID,
            uFlags: NIF_TIP,
            ..Default::default()
        };
        write_tip(&mut nid, &build_tooltip_text(&ctx.state));
        let _ = Shell_NotifyIconW(NIM_MODIFY, &nid);
    }

    unsafe fn show_context_menu(hwnd: HWND, ctx: &mut TrayContext) {
        let Ok(hmenu) = CreatePopupMenu() else { return };

        let kbps = ctx.state.audio.actual_kbps().round() as u32;
        let codec = ctx.state.audio.codec().as_str().to_uppercase();
        let clients = ctx.state.receivers.lock().len();
        let status_label = format!("전송 상태: {codec} · {kbps} kbps (수신기 {clients}대)");
        let streaming = ctx.state.audio.streaming();
        let autostart = is_autostart_enabled();
        let remote_url = ctx
            .state
            .public_receiver_url()
            .or_else(|| ctx.state.tailscale_url());
        let copy_label = if ctx.state.public_receiver_url().is_some() {
            "외부 5G 주소 복사"
        } else if ctx.state.tailscale_url().is_some() {
            "Tailscale 주소 복사"
        } else {
            "Wi-Fi 주소 복사"
        };

        let w_open = to_wide_null("대시보드 열기");
        let w_status = to_wide_null(&status_label);
        let w_stream = to_wide_null("스트리밍 송출");
        let w_auto = to_wide_null("Windows 시작 시 자동 실행");
        let w_copy = to_wide_null(copy_label);
        let w_exit = to_wide_null("종료");

        let _ = AppendMenuW(hmenu, MF_STRING, IDM_OPEN_DASHBOARD as usize, PCWSTR(w_open.as_ptr()));
        let _ = SetMenuDefaultItem(hmenu, IDM_OPEN_DASHBOARD, 0);
        let _ = AppendMenuW(hmenu, MF_STRING | MF_GRAYED, 0, PCWSTR(w_status.as_ptr()));
        let _ = AppendMenuW(hmenu, MF_SEPARATOR, 0, PCWSTR::null());

        let stream_flags = if streaming { MF_STRING | MF_CHECKED } else { MF_STRING };
        let _ = AppendMenuW(hmenu, stream_flags, IDM_TOGGLE_STREAM as usize, PCWSTR(w_stream.as_ptr()));

        let auto_flags = if autostart { MF_STRING | MF_CHECKED } else { MF_STRING };
        let _ = AppendMenuW(hmenu, auto_flags, IDM_TOGGLE_AUTOSTART as usize, PCWSTR(w_auto.as_ptr()));

        let _ = AppendMenuW(hmenu, MF_STRING, IDM_COPY_REMOTE_URL as usize, PCWSTR(w_copy.as_ptr()));
        let _ = AppendMenuW(hmenu, MF_SEPARATOR, 0, PCWSTR::null());
        let _ = AppendMenuW(hmenu, MF_STRING, IDM_EXIT as usize, PCWSTR(w_exit.as_ptr()));

        let mut pt = POINT::default();
        let _ = GetCursorPos(&mut pt);
        let _ = SetForegroundWindow(hwnd);

        let cmd = TrackPopupMenuEx(
            hmenu,
            (TPM_RIGHTALIGN | TPM_BOTTOMALIGN | TPM_RETURNCMD | TPM_NONOTIFY).0,
            pt.x,
            pt.y,
            hwnd,
            None,
        )
        .0 as u32;
        let _ = DestroyMenu(hmenu);

        match cmd {
            IDM_OPEN_DASHBOARD => {
                open_dashboard_window(&format!("http://127.0.0.1:{}/", ctx.state.port));
            }
            IDM_TOGGLE_STREAM => {
                ctx.state.audio.set_streaming(!streaming);
                update_tray_tooltip(hwnd, ctx);
            }
            IDM_TOGGLE_AUTOSTART => {
                let _ = set_autostart_enabled(!autostart);
            }
            IDM_COPY_REMOTE_URL => {
                let url = remote_url.unwrap_or_else(|| ctx.state.receiver_url());
                copy_text_to_clipboard(hwnd, &url);
            }
            IDM_EXIT => {
                info!("Exit selected from system tray");
                if let Some(tx) = ctx.shutdown_tx.take() {
                    let _ = tx.send(());
                }
                let _ = DestroyWindow(hwnd);
            }
            _ => {}
        }
    }

    unsafe extern "system" fn tray_wnd_proc(
        hwnd: HWND,
        msg: u32,
        wparam: WPARAM,
        lparam: LPARAM,
    ) -> LRESULT {
        let ptr = GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *mut TrayContext;
        if ptr.is_null() {
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        }
        let ctx = &mut *ptr;

        match msg {
            WM_TRAY_ICON => {
                let event = (lparam.0 & 0xFFFF) as u32;
                if event == WM_LBUTTONUP || event == WM_LBUTTONDBLCLK {
                    open_dashboard_window(&format!("http://127.0.0.1:{}/", ctx.state.port));
                    return LRESULT(0);
                } else if event == WM_RBUTTONUP {
                    show_context_menu(hwnd, ctx);
                    return LRESULT(0);
                }
            }
            WM_TIMER => {
                if wparam.0 == TIMER_TIP_UPDATE {
                    update_tray_tooltip(hwnd, ctx);
                    return LRESULT(0);
                }
            }
            WM_DESTROY => {
                let _ = KillTimer(hwnd, TIMER_TIP_UPDATE);
                let nid = NOTIFYICONDATAW {
                    cbSize: std::mem::size_of::<NOTIFYICONDATAW>() as u32,
                    hWnd: hwnd,
                    uID: TRAY_ICON_ID,
                    ..Default::default()
                };
                let _ = Shell_NotifyIconW(NIM_DELETE, &nid);
                if !ctx.icon.is_invalid() {
                    let _ = DestroyIcon(ctx.icon);
                }
                PostQuitMessage(0);
                return LRESULT(0);
            }
            _ => {}
        }
        DefWindowProcW(hwnd, msg, wparam, lparam)
    }

    pub fn run_tray_loop(state: Arc<AppState>, shutdown_tx: oneshot::Sender<()>) {
        unsafe {
            let hinst: HINSTANCE = GetModuleHandleW(None).unwrap_or_default().into();
            let class_name = w!("MyAudioCastTrayWindowClass");
            let wc = WNDCLASSEXW {
                cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                style: CS_HREDRAW | CS_VREDRAW,
                lpfnWndProc: Some(tray_wnd_proc),
                hInstance: hinst,
                lpszClassName: class_name,
                ..Default::default()
            };
            let _ = RegisterClassExW(&wc);

            let Ok(hwnd) = CreateWindowExW(
                Default::default(),
                class_name,
                w!("MyAudioCast"),
                WS_OVERLAPPEDWINDOW,
                0,
                0,
                0,
                0,
                None,
                None,
                hinst,
                None,
            ) else {
                let _ = shutdown_tx.send(());
                return;
            };

            let icon = create_tray_icon().unwrap_or_default();
            let mut ctx = Box::new(TrayContext {
                state: Arc::clone(&state),
                shutdown_tx: Some(shutdown_tx),
                icon,
            });
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, &mut *ctx as *mut TrayContext as isize);

            let mut nid = NOTIFYICONDATAW {
                cbSize: std::mem::size_of::<NOTIFYICONDATAW>() as u32,
                hWnd: hwnd,
                uID: TRAY_ICON_ID,
                uFlags: NIF_MESSAGE | NIF_ICON | NIF_TIP,
                uCallbackMessage: WM_TRAY_ICON,
                hIcon: icon,
                ..Default::default()
            };
            write_tip(&mut nid, &build_tooltip_text(&state));
            let _ = Shell_NotifyIconW(NIM_ADD, &nid);

            let _ = SetTimer(hwnd, TIMER_TIP_UPDATE, 2000, None);

            let mut msg = MSG::default();
            while GetMessageW(&mut msg, None, 0, 0).as_bool() {
                let _ = TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }

            SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
            if let Some(tx) = ctx.shutdown_tx.take() {
                let _ = tx.send(());
            }
        }
    }
}

#[cfg(windows)]
pub use win::{
    acquire_single_instance, is_autostart_enabled, run_tray_loop, set_autostart_enabled,
};

#[cfg(not(windows))]
pub fn is_autostart_enabled() -> bool {
    false
}

#[cfg(not(windows))]
pub fn set_autostart_enabled(_enabled: bool) -> Result<(), String> {
    Ok(())
}
