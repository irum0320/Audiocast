"""Windows master volume (pycaw) and media transport controls (WinRT + keybd_event fallback)."""

from __future__ import annotations

import asyncio
import ctypes
import logging
from typing import Any

log = logging.getLogger("myaudiocast.media")

VK_MEDIA_NEXT_TRACK = 0xB0
VK_MEDIA_PREV_TRACK = 0xB1
VK_MEDIA_STOP = 0xB2
VK_MEDIA_PLAY_PAUSE = 0xB3
KEYEVENTF_KEYUP = 0x0002

_ACTION_TO_VK = {
    "play_pause": VK_MEDIA_PLAY_PAUSE,
    "play": VK_MEDIA_PLAY_PAUSE,
    "pause": VK_MEDIA_PLAY_PAUSE,
    "next": VK_MEDIA_NEXT_TRACK,
    "prev": VK_MEDIA_PREV_TRACK,
    "stop": VK_MEDIA_STOP,
}


class MediaController:
    """Controls Windows master volume and global media playback sessions."""

    def _get_endpoint(self):
        import comtypes
        from pycaw.pycaw import AudioUtilities

        comtypes.CoInitialize()
        device = AudioUtilities.GetSpeakers()
        return device.EndpointVolume

    def get_volume_state(self) -> dict[str, Any]:
        """Return current Windows master volume [0.0..1.0] and mute state."""
        try:
            ep = self._get_endpoint()
            level = float(ep.GetMasterVolumeLevelScalar())
            muted = bool(ep.GetMute())
            return {"volume": round(level, 3), "muted": muted}
        except Exception as exc:
            log.debug("get_volume_state failed: %s", exc)
            return {"volume": 1.0, "muted": False}

    def set_volume(self, level: float | None = None, muted: bool | None = None) -> dict[str, Any]:
        """Set Windows master volume [0.0..1.0] and/or mute flag."""
        try:
            ep = self._get_endpoint()
            if level is not None:
                clamped = max(0.0, min(1.0, float(level)))
                ep.SetMasterVolumeLevelScalar(clamped, None)
            if muted is not None:
                ep.SetMute(1 if muted else 0, None)
        except Exception as exc:
            log.warning("set_volume failed: %s", exc)
        return self.get_volume_state()

    async def get_now_playing(self) -> dict[str, Any] | None:
        """Query Windows GSMTC for currently playing track metadata."""
        try:
            from winrt.windows.media.control import (
                GlobalSystemMediaTransportControlsSessionManager as SessionManager,
                GlobalSystemMediaTransportControlsSessionPlaybackStatus as PlaybackStatus,
            )

            mgr = await SessionManager.request_async()
            session = mgr.get_current_session()
            if session is None:
                return None
            props = await session.try_get_media_properties_async()
            pb_info = session.get_playback_info()
            playing = pb_info.playback_status == PlaybackStatus.PLAYING
            title = (props.title or "").strip() if props else ""
            artist = (props.artist or "").strip() if props else ""
            album = (props.album_title or "").strip() if props else ""
            if not title and not artist:
                return None
            return {
                "title": title,
                "artist": artist,
                "album": album,
                "playing": bool(playing),
            }
        except Exception as exc:
            log.debug("get_now_playing unavailable: %s", exc)
            return None

    async def send_media_action(self, action: str) -> bool:
        """Trigger play/pause/next/prev on Windows active media session."""
        action = action.lower().strip()
        if action not in _ACTION_TO_VK:
            return False

        # Prefer targeted WinRT session control when available
        try:
            from winrt.windows.media.control import (
                GlobalSystemMediaTransportControlsSessionManager as SessionManager,
            )

            mgr = await SessionManager.request_async()
            session = mgr.get_current_session()
            if session is not None:
                if action == "play_pause":
                    if await session.try_toggle_play_pause_async():
                        return True
                elif action == "play":
                    if await session.try_play_async():
                        return True
                elif action == "pause":
                    if await session.try_pause_async():
                        return True
                elif action == "next":
                    if await session.try_skip_next_async():
                        return True
                elif action == "prev":
                    if await session.try_skip_previous_async():
                        return True
                elif action == "stop":
                    if await session.try_stop_async():
                        return True
        except Exception as exc:
            log.debug("WinRT media action fallback to keybd_event: %s", exc)

        # Fallback: synthesize Windows hardware media key press
        vk = _ACTION_TO_VK[action]
        try:
            user32 = ctypes.windll.user32
            user32.keybd_event(vk, 0, 0, 0)
            await asyncio.sleep(0.01)
            user32.keybd_event(vk, 0, KEYEVENTF_KEYUP, 0)
            return True
        except Exception as exc:
            log.warning("keybd_event failed for %s: %s", action, exc)
            return False
