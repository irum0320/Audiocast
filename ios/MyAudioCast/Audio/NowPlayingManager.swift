import Foundation
import MediaPlayer

/// Exposes Lock Screen & AirPods playback controls and mirrors Windows Now Playing metadata.
final class NowPlayingManager {
    private var onAction: ((String) -> Void)?
    private var configured = false

    func configure(onAction: @escaping (String) -> Void) {
        self.onAction = onAction
        guard !configured else { return }
        configured = true

        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true

        center.playCommand.addTarget { [weak self] _ in
            self?.onAction?("play")
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            self?.onAction?("pause")
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.onAction?("play_pause")
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            self?.onAction?("next")
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            self?.onAction?("prev")
            return .success
        }
    }

    func update(nowPlaying: NowPlayingInfo?, isListening: Bool) {
        guard isListening else {
            clear()
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: (nowPlaying?.title.isEmpty == false ? nowPlaying?.title : nil) ?? "MyAudioCast",
            MPMediaItemPropertyArtist: (nowPlaying?.artist.isEmpty == false ? nowPlaying?.artist : nil) ?? "PC 오디오 스트리밍 중",
            MPNowPlayingInfoPropertyPlaybackRate: (nowPlaying?.playing ?? true) ? 1.0 : 0.0,
        ]
        if let album = nowPlaying?.album, !album.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
