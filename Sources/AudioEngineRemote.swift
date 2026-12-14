import Foundation
import MediaPlayer
import UIKit

extension AudioEngine {
    func updateNowPlaying() {
        guard let t = current else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artist,
            MPMediaItemPropertyAlbumTitle: t.album ?? "",
            MPNowPlayingInfoPropertyMediaType: 1,
            MPMediaItemPropertyPlaybackDuration: duration > 0 ? duration : t.duration,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
        ]
        if let img = artworkImage {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func setupRemoteCommands() {
        let cc = MPRemoteCommandCenter.shared()
        cc.playCommand.addTarget { [weak self] _ in self?.resumeInternal(); return .success }
        cc.pauseCommand.addTarget { [weak self] _ in self?.pauseInternal(); return .success }
        cc.togglePlayPauseCommand.addTarget { [weak self] _ in self?.togglePlayPause(); return .success }
        cc.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        cc.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
        cc.changePlaybackPositionCommand.addTarget { [weak self] e in
            if let pos = e as? MPChangePlaybackPositionCommandEvent { self?.seek(to: pos.positionTime) }
            return .success
        }
        cc.seekForwardCommand.isEnabled = true
        cc.seekBackwardCommand.isEnabled = true
        cc.changeRepeatModeCommand.addTarget { [weak self] e in
            guard let self, let ev = e as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            self.repeatMode = Int(ev.repeatType.rawValue); return .success
        }
        cc.changeShuffleModeCommand.addTarget { [weak self] e in
            guard let self, let ev = e as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            self.shuffle = ev.shuffleType != .off; return .success
        }
    }
}
