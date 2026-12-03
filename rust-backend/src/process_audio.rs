use std::collections::HashMap;
use std::path::Path;
use std::sync::{mpsc, Mutex};
use std::time::Duration;

use serde::{Deserialize, Serialize};
use tracing::info;
use windows::core::{implement, w, Interface, PROPVARIANT, PWSTR};
use windows::Win32::Foundation::{CloseHandle, HANDLE, S_OK};
use windows::Win32::Media::Audio::{
    eRender, ActivateAudioInterfaceAsync, AudioSessionStateActive,
    IActivateAudioInterfaceAsyncOperation, IActivateAudioInterfaceCompletionHandler,
    IActivateAudioInterfaceCompletionHandler_Impl, IAudioCaptureClient, IAudioClient,
    IAudioSessionControl2, IAudioSessionManager2, IMMDeviceEnumerator, MMDeviceEnumerator,
    AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_EVENTCALLBACK, AUDCLNT_STREAMFLAGS_LOOPBACK,
    AUDIOCLIENT_ACTIVATION_PARAMS, AUDIOCLIENT_ACTIVATION_PARAMS_0,
    AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK, AUDIOCLIENT_PROCESS_LOOPBACK_PARAMS,
    DEVICE_STATE_ACTIVE, PROCESS_LOOPBACK_MODE_EXCLUDE_TARGET_PROCESS_TREE,
    PROCESS_LOOPBACK_MODE_INCLUDE_TARGET_PROCESS_TREE, VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK,
    WAVEFORMATEX,
};
use windows::Win32::System::Com::{CoCreateInstance, BLOB, CLSCTX_ALL};
use windows::Win32::System::Diagnostics::ToolHelp::{
    CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W, TH32CS_SNAPPROCESS,
};
use windows::Win32::System::Threading::{
    AvRevertMmThreadCharacteristics, AvSetMmThreadCharacteristicsW, CreateEventW, OpenProcess,
    QueryFullProcessImageNameW, PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION,
};
use windows::Win32::System::Variant::VT_BLOB;

const WAVE_FORMAT_IEEE_FLOAT_TAG: u16 = 3;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum AudioSourceMode {
    All,
    Include,
    Exclude,
}

impl AudioSourceMode {
    pub fn as_str(&self) -> &'static str {
        match self {
            AudioSourceMode::All => "all",
            AudioSourceMode::Include => "include",
            AudioSourceMode::Exclude => "exclude",
        }
    }

    pub fn parse(s: &str) -> Self {
        match s.trim().to_ascii_lowercase().as_str() {
            "include" => AudioSourceMode::Include,
            "exclude" => AudioSourceMode::Exclude,
            _ => AudioSourceMode::All,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AudioSourceSelection {
    pub mode: AudioSourceMode,
    pub exe: Option<String>,
    pub name: Option<String>,
}

impl Default for AudioSourceSelection {
    fn default() -> Self {
        Self {
            mode: AudioSourceMode::All,
            exe: None,
            name: None,
        }
    }
}

#[derive(Debug, Clone, Serialize)]
pub struct AudioAppInfo {
    pub exe: String,
    pub name: String,
    pub pid: u32,
    pub active: bool,
}

/// RAII guard boosting the audio capture thread into Windows MMCSS "Pro Audio" real-time class.
pub struct MmcssGuard(Option<HANDLE>);

impl MmcssGuard {
    pub fn acquire() -> Self {
        unsafe {
            let mut task_idx = 0u32;
            match AvSetMmThreadCharacteristicsW(w!("Pro Audio"), &mut task_idx) {
                Ok(h) if !h.is_invalid() => Self(Some(h)),
                _ => Self(None),
            }
        }
    }
}

impl Drop for MmcssGuard {
    fn drop(&mut self) {
        if let Some(h) = self.0.take() {
            unsafe {
                let _ = AvRevertMmThreadCharacteristics(h);
            }
        }
    }
}

fn friendly_app_name(exe_name: &str) -> String {
    let stem = Path::new(exe_name)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or(exe_name);
    match stem.to_ascii_lowercase().as_str() {
        "chrome" => "Google Chrome".to_string(),
        "msedge" => "Microsoft Edge".to_string(),
        "firefox" => "Firefox".to_string(),
        "brave" => "Brave".to_string(),
        "spotify" => "Spotify".to_string(),
        "discord" => "Discord".to_string(),
        "foobar2000" => "foobar2000".to_string(),
        "tidal" => "TIDAL".to_string(),
        "applemusic" => "Apple Music".to_string(),
        "vlc" => "VLC".to_string(),
        "kakaotalk" | "kakaotalkui" => "KakaoTalk".to_string(),
        _ => {
            let mut chars = stem.chars();
            match chars.next() {
                Some(first) => first.to_uppercase().collect::<String>() + chars.as_str(),
                None => stem.to_string(),
            }
        }
    }
}

fn query_process_exe_name(pid: u32) -> Option<String> {
    if pid == 0 {
        return None;
    }
    unsafe {
        let handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid).ok()?;
        let mut buf = [0u16; 512];
        let mut len = buf.len() as u32;
        let ok = QueryFullProcessImageNameW(
            handle,
            PROCESS_NAME_WIN32,
            PWSTR(buf.as_mut_ptr()),
            &mut len,
        )
        .is_ok();
        let _ = CloseHandle(handle);
        if !ok || len == 0 {
            return None;
        }
        let full = String::from_utf16_lossy(&buf[..len as usize]);
        Path::new(&full)
            .file_name()
            .and_then(|n| n.to_str())
            .map(|s| s.to_string())
    }
}

/// Snapshot of (pid -> (parent_pid, exe_lowercase)) to find topmost root PID for multi-process apps (Chrome/Spotify/Discord).
fn snapshot_process_tree() -> HashMap<u32, (u32, String)> {
    let mut map = HashMap::new();
    unsafe {
        let Ok(snap) = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0) else {
            return map;
        };
        let mut entry = PROCESSENTRY32W {
            dwSize: std::mem::size_of::<PROCESSENTRY32W>() as u32,
            ..Default::default()
        };
        if Process32FirstW(snap, &mut entry).is_ok() {
            loop {
                let end = entry
                    .szExeFile
                    .iter()
                    .position(|&c| c == 0)
                    .unwrap_or(entry.szExeFile.len());
                let exe = String::from_utf16_lossy(&entry.szExeFile[..end]).to_ascii_lowercase();
                map.insert(entry.th32ProcessID, (entry.th32ParentProcessID, exe));
                if Process32NextW(snap, &mut entry).is_err() {
                    break;
                }
            }
        }
        let _ = CloseHandle(snap);
    }
    map
}

fn resolve_root_pid(pid: u32, tree: &HashMap<u32, (u32, String)>) -> u32 {
    let Some((_, target_exe)) = tree.get(&pid) else {
        return pid;
    };
    let mut cur = pid;
    for _ in 0..12 {
        let Some(&(ppid, _)) = tree.get(&cur) else {
            break;
        };
        if ppid == 0 || ppid == cur {
            break;
        }
        match tree.get(&ppid) {
            Some((_, p_exe)) if p_exe == target_exe => cur = ppid,
            _ => break,
        }
    }
    cur
}

/// Resolves the topmost PID currently running for a given lowercase exe name (e.g. "spotify.exe").
pub fn find_root_pid_for_exe(exe_lower: &str) -> Option<u32> {
    let target = exe_lower.to_ascii_lowercase();
    let tree = snapshot_process_tree();
    // Prefer an active audio session PID for this exe first, then walk to its root PID.
    let apps = enumerate_audio_apps();
    if let Some(app) = apps.into_iter().find(|a| a.exe.eq_ignore_ascii_case(&target)) {
        return Some(app.pid);
    }
    for (&pid, (_, exe)) in &tree {
        if exe == &target {
            return Some(resolve_root_pid(pid, &tree));
        }
    }
    None
}

/// Lists apps that currently have a Windows WASAPI audio session across active playback devices.
pub fn enumerate_audio_apps() -> Vec<AudioAppInfo> {
    let tree = snapshot_process_tree();
    let my_pid = std::process::id();
    let mut by_exe: HashMap<String, AudioAppInfo> = HashMap::new();

    unsafe {
        let Ok(enumerator): Result<IMMDeviceEnumerator, _> =
            CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)
        else {
            return Vec::new();
        };
        let Ok(collection) = enumerator.EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE) else {
            return Vec::new();
        };
        let dev_count = collection.GetCount().unwrap_or(0);
        for d_idx in 0..dev_count {
            let Ok(dev) = collection.Item(d_idx) else {
                continue;
            };
            let Ok(mgr): Result<IAudioSessionManager2, _> = dev.Activate(CLSCTX_ALL, None) else {
                continue;
            };
            let Ok(sessions) = mgr.GetSessionEnumerator() else {
                continue;
            };
            let count = sessions.GetCount().unwrap_or(0);
            for i in 0..count {
                let Ok(ctrl) = sessions.GetSession(i) else {
                    continue;
                };
                let Ok(ctrl2): Result<IAudioSessionControl2, _> = ctrl.cast() else {
                    continue;
                };
                if ctrl2.IsSystemSoundsSession() == S_OK {
                    continue;
                }
                let pid = ctrl2.GetProcessId().unwrap_or(0);
                if pid == 0 || pid == my_pid {
                    continue;
                }
                let exe_raw = tree
                    .get(&pid)
                    .map(|(_, e)| e.clone())
                    .or_else(|| query_process_exe_name(pid))
                    .unwrap_or_default();
                if exe_raw.is_empty() {
                    continue;
                }
                let exe_lower = exe_raw.to_ascii_lowercase();
                if exe_lower == "myaudiocast.exe" || exe_lower == "audiodg.exe" {
                    continue;
                }
                let active = ctrl.GetState().map(|s| s == AudioSessionStateActive).unwrap_or(false);
                let root_pid = resolve_root_pid(pid, &tree);
                by_exe
                    .entry(exe_lower.clone())
                    .and_modify(|e| {
                        if active {
                            e.active = true;
                            e.pid = root_pid;
                        }
                    })
                    .or_insert_with(|| AudioAppInfo {
                        name: friendly_app_name(&exe_lower),
                        exe: exe_lower,
                        pid: root_pid,
                        active,
                    });
            }
        }
    }

    let mut list: Vec<AudioAppInfo> = by_exe.into_values().collect();
    list.sort_by(|a, b| b.active.cmp(&a.active).then_with(|| a.name.cmp(&b.name)));
    list
}

#[implement(IActivateAudioInterfaceCompletionHandler)]
struct ActivationCompletionHandler {
    tx: Mutex<Option<mpsc::Sender<Result<IAudioClient, String>>>>,
}

impl IActivateAudioInterfaceCompletionHandler_Impl for ActivationCompletionHandler_Impl {
    fn ActivateCompleted(
        &self,
        activateoperation: Option<&IActivateAudioInterfaceAsyncOperation>,
    ) -> windows::core::Result<()> {
        let res = (|| -> Result<IAudioClient, String> {
            let op = activateoperation.ok_or_else(|| "Missing async activation op".to_string())?;
            let mut hr = windows::core::HRESULT(0);
            let mut unknown = None;
            unsafe {
                op.GetActivateResult(&mut hr, &mut unknown)
                    .map_err(|e| format!("GetActivateResult failed: {e}"))?;
            }
            if hr.is_err() {
                return Err(format!("Process loopback activation HRESULT: 0x{:08X}", hr.0 as u32));
            }
            let unk = unknown.ok_or_else(|| "Null activated audio interface".to_string())?;
            unk.cast::<IAudioClient>()
                .map_err(|e| format!("Cast to IAudioClient failed: {e}"))
        })();
        if let Some(tx) = self.tx.lock().unwrap().take() {
            let _ = tx.send(res);
        }
        Ok(())
    }
}

/// Opens a Windows 10/11 Process Loopback IAudioClient (include or exclude target process tree).
pub fn open_process_loopback_raw(
    target_pid: u32,
    exclude: bool,
    sample_rate: u32,
) -> Result<(IAudioClient, IAudioCaptureClient, Option<HANDLE>), String> {
    let sr = sample_rate.clamp(44_100, 192_000);
    let mode = if exclude {
        PROCESS_LOOPBACK_MODE_EXCLUDE_TARGET_PROCESS_TREE
    } else {
        PROCESS_LOOPBACK_MODE_INCLUDE_TARGET_PROCESS_TREE
    };

    let mut params = AUDIOCLIENT_ACTIVATION_PARAMS {
        ActivationType: AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK,
        Anonymous: AUDIOCLIENT_ACTIVATION_PARAMS_0 {
            ProcessLoopbackParams: AUDIOCLIENT_PROCESS_LOOPBACK_PARAMS {
                TargetProcessId: target_pid,
                ProcessLoopbackMode: mode,
            },
        },
    };

    let (tx, rx) = mpsc::channel();
    let handler: IActivateAudioInterfaceCompletionHandler = ActivationCompletionHandler {
        tx: Mutex::new(Some(tx)),
    }
    .into();

    #[repr(C)]
    struct RawBlobPropVariant {
        vt: u16,
        reserved1: u16,
        reserved2: u16,
        reserved3: u16,
        blob: BLOB,
    }

    let client = unsafe {
        let mut raw_pv = RawBlobPropVariant {
            vt: VT_BLOB.0,
            reserved1: 0,
            reserved2: 0,
            reserved3: 0,
            blob: BLOB {
                cbSize: std::mem::size_of::<AUDIOCLIENT_ACTIVATION_PARAMS>() as u32,
                pBlobData: &mut params as *mut _ as *mut u8,
            },
        };
        let pv_ptr = &raw_pv as *const RawBlobPropVariant as *const PROPVARIANT;
        let _op = ActivateAudioInterfaceAsync(
            VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK,
            &IAudioClient::IID,
            Some(pv_ptr),
            &handler,
        );
        // Keep raw_pv alive through ActivateAudioInterfaceAsync; no PropVariantClear on stack memory.
        let _ = &mut raw_pv;

        _op.map_err(|e| format!("ActivateAudioInterfaceAsync failed: {e}"))?;
        rx.recv_timeout(Duration::from_secs(3))
            .map_err(|_| "Timed out waiting for Process Loopback activation".to_string())??
    };

    let wfx = WAVEFORMATEX {
        wFormatTag: WAVE_FORMAT_IEEE_FLOAT_TAG,
        nChannels: 2,
        nSamplesPerSec: sr,
        nAvgBytesPerSec: sr * 8,
        nBlockAlign: 8,
        wBitsPerSample: 32,
        cbSize: 0,
    };

    unsafe {
        let mut ev_handle: Option<HANDLE> = None;
        let event_init = client.Initialize(
            AUDCLNT_SHAREMODE_SHARED,
            AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK,
            0,
            0,
            &wfx,
            None,
        );

        if event_init.is_ok() {
            if let Ok(ev) = CreateEventW(None, false, false, None) {
                if client.SetEventHandle(ev).is_ok() {
                    ev_handle = Some(ev);
                } else {
                    let _ = CloseHandle(ev);
                }
            }
        } else {
            client
                .Initialize(
                    AUDCLNT_SHAREMODE_SHARED,
                    AUDCLNT_STREAMFLAGS_LOOPBACK,
                    100_000,
                    0,
                    &wfx,
                    None,
                )
                .map_err(|e| format!("Process Loopback Initialize failed: {e}"))?;
        }

        let capture: IAudioCaptureClient = client
            .GetService()
            .map_err(|e| format!("Process Loopback GetService failed: {e}"))?;
        client
            .Start()
            .map_err(|e| format!("Process Loopback Start failed: {e}"))?;

        info!(
            "Opened WASAPI Process Loopback (pid={}, exclude={}, {}Hz, 2ch, float32, event={})",
            target_pid,
            exclude,
            sr,
            ev_handle.is_some()
        );
        Ok((client, capture, ev_handle))
    }
}
