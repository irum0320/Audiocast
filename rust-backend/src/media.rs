use std::time::Duration;

use serde::{Deserialize, Serialize};
use tracing::debug;
use windows::Media::Control::{
    GlobalSystemMediaTransportControlsSessionManager,
    GlobalSystemMediaTransportControlsSessionPlaybackStatus,
};
use windows::Win32::Media::Audio::Endpoints::IAudioEndpointVolume;
use windows::Win32::Media::Audio::{eConsole, eRender, IMMDeviceEnumerator, MMDeviceEnumerator};
use windows::Win32::System::Com::{
    CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_ALL, COINIT_MULTITHREADED,
};
use windows::Win32::UI::Input::KeyboardAndMouse::{
    keybd_event, KEYEVENTF_KEYUP, VK_MEDIA_NEXT_TRACK, VK_MEDIA_PLAY_PAUSE, VK_MEDIA_PREV_TRACK,
    VK_MEDIA_STOP,
};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct NowPlayingInfo {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub playing: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct VolumeState {
    pub volume: f32,
    pub muted: bool,
}

pub(crate) struct ComGuard(bool);

impl ComGuard {
    pub fn init_mta() -> Self {
        unsafe {
            let hr = CoInitializeEx(None, COINIT_MULTITHREADED);
            Self(hr.is_ok())
        }
    }
}

impl Drop for ComGuard {
    fn drop(&mut self) {
        if self.0 {
            unsafe { CoUninitialize() };
        }
    }
}

#[derive(Default)]
pub struct MediaController;

impl MediaController {
    pub fn new() -> Self {
        Self
    }

    fn with_endpoint<T, F: FnOnce(&IAudioEndpointVolume) -> windows::core::Result<T>>(
        f: F,
    ) -> windows::core::Result<T> {
        let _com = ComGuard::init_mta();
        unsafe {
            let enumerator: IMMDeviceEnumerator =
                CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)?;
            let device = enumerator.GetDefaultAudioEndpoint(eRender, eConsole)?;
            let volume: IAudioEndpointVolume = device.Activate(CLSCTX_ALL, None)?;
            f(&volume)
        }
    }

    pub fn get_volume_state(&self) -> VolumeState {
        match Self::with_endpoint(|ep| unsafe {
            let level = ep.GetMasterVolumeLevelScalar()?;
            let muted = ep.GetMute()?.as_bool();
            Ok(VolumeState {
                volume: (level * 1000.0).round() / 1000.0,
                muted,
            })
        }) {
            Ok(v) => v,
            Err(e) => {
                debug!("get_volume_state failed: {e}");
                VolumeState {
                    volume: 1.0,
                    muted: false,
                }
            }
        }
    }

    pub fn set_volume(&self, level: Option<f32>, muted: Option<bool>) -> VolumeState {
        let _ = Self::with_endpoint(|ep| unsafe {
            if let Some(lvl) = level {
                let clamped = lvl.clamp(0.0, 1.0);
                ep.SetMasterVolumeLevelScalar(clamped, std::ptr::null())?;
            }
            if let Some(m) = muted {
                ep.SetMute(m, std::ptr::null())?;
            }
            Ok(())
        });
        self.get_volume_state()
    }

    pub async fn get_now_playing(&self) -> Option<NowPlayingInfo> {
        #[cfg(test)]
        {
            return None;
        }
        #[cfg(not(test))]
        {
            tokio::time::timeout(
                Duration::from_millis(600),
                tokio::task::spawn_blocking(Self::get_now_playing_sync),
            )
            .await
            .ok()
            .and_then(|r| r.ok())
            .flatten()
        }
    }

    #[cfg_attr(test, allow(dead_code))]
    fn get_now_playing_sync() -> Option<NowPlayingInfo> {
        let _com = ComGuard::init_mta();
        let mgr = GlobalSystemMediaTransportControlsSessionManager::RequestAsync()
            .ok()?
            .get()
            .ok()?;
        let session = mgr.GetCurrentSession().ok()?;
        let props = session.TryGetMediaPropertiesAsync().ok()?.get().ok()?;
        let pb_info = session.GetPlaybackInfo().ok()?;
        let status = pb_info.PlaybackStatus().ok()?;

        let playing = status == GlobalSystemMediaTransportControlsSessionPlaybackStatus::Playing;
        let title = props.Title().map(|s| s.to_string_lossy().trim().to_string()).unwrap_or_default();
        let artist = props.Artist().map(|s| s.to_string_lossy().trim().to_string()).unwrap_or_default();
        let album = props.AlbumTitle().map(|s| s.to_string_lossy().trim().to_string()).unwrap_or_default();

        if title.is_empty() && artist.is_empty() {
            return None;
        }
        Some(NowPlayingInfo {
            title,
            artist,
            album,
            playing,
        })
    }

    pub async fn send_media_action(&self, action: &str) -> bool {
        let action_owned = action.trim().to_ascii_lowercase();
        let winrt_ok = tokio::time::timeout(
            Duration::from_millis(600),
            tokio::task::spawn_blocking({
                let act = action_owned.clone();
                move || Self::try_winrt_media_action(&act)
            }),
        )
        .await
        .ok()
        .and_then(|r| r.ok())
        .unwrap_or(false);

        if winrt_ok {
            return true;
        }

        let vk = match action_owned.as_str() {
            "play_pause" | "play" | "pause" => VK_MEDIA_PLAY_PAUSE.0 as u8,
            "next" => VK_MEDIA_NEXT_TRACK.0 as u8,
            "prev" => VK_MEDIA_PREV_TRACK.0 as u8,
            "stop" => VK_MEDIA_STOP.0 as u8,
            _ => return false,
        };

        unsafe {
            keybd_event(vk, 0, Default::default(), 0);
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
        unsafe {
            keybd_event(vk, 0, KEYEVENTF_KEYUP, 0);
        }
        true
    }

    fn try_winrt_media_action(action: &str) -> bool {
        let _com = ComGuard::init_mta();
        let Ok(op) = GlobalSystemMediaTransportControlsSessionManager::RequestAsync() else {
            return false;
        };
        let Ok(mgr) = op.get() else {
            return false;
        };
        let Ok(session) = mgr.GetCurrentSession() else {
            return false;
        };
        let op = match action {
            "play_pause" => session.TryTogglePlayPauseAsync(),
            "play" => session.TryPlayAsync(),
            "pause" => session.TryPauseAsync(),
            "next" => session.TrySkipNextAsync(),
            "prev" => session.TrySkipPreviousAsync(),
            "stop" => session.TryStopAsync(),
            _ => return false,
        };
        op.and_then(|o| o.get()).unwrap_or(false)
    }
}
