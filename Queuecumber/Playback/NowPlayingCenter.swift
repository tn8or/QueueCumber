// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import MediaPlayer
import Playback
import UIKit

/// Lock screen, Control Centre, headphone and car controls.
@MainActor
final class NowPlayingCenter {
    private weak var model: AppModel?
    /// The lock-screen artwork for the current address, made once.
    private var artwork: (url: URL, item: MPMediaItemArtwork)?
    private var loadingArtwork: URL?

    init(model: AppModel) {
        self.model = model
        let commands = MPRemoteCommandCenter.shared()
        let settings = model.playback.settings

        commands.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.model?.resume() }
            return .success
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.model?.pause() }
            return .success
        }
        commands.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.model?.togglePlayPause() }
            return .success
        }

        commands.skipForwardCommand.preferredIntervals = [NSNumber(value: settings.skipForward)]
        commands.skipForwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.model?.skipForward() }
            return .success
        }
        commands.skipBackwardCommand.preferredIntervals = [NSNumber(value: settings.skipBack)]
        commands.skipBackwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.model?.skipBack() }
            return .success
        }

        // Track buttons (headphones, car): skip time, or episodes as a setting.
        commands.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.model?.nextCommand() }
            return .success
        }
        commands.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.model?.previousCommand() }
            return .success
        }

        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            MainActor.assumeIsolated { self?.model?.seek(to: position) }
            return .success
        }

        // CarPlay's rate button watches this command to label itself (see
        // CPNowPlayingPlaybackRateButton); without it the label stays "0x".
        commands.changePlaybackRateCommand.supportedPlaybackRates = NowPlayingView.speeds.map { NSNumber(value: $0) }
        commands.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            let rate = Double(event.playbackRate)
            MainActor.assumeIsolated { self?.model?.setSpeed(rate) }
            return .success
        }
    }

    /// Picks up changed skip intervals.
    func applySettings() {
        guard let settings = model?.playback.settings else { return }
        let commands = MPRemoteCommandCenter.shared()
        commands.skipForwardCommand.preferredIntervals = [NSNumber(value: settings.skipForward)]
        commands.skipBackwardCommand.preferredIntervals = [NSNumber(value: settings.skipBack)]
    }

    /// Refreshes what the lock screen shows.
    func update() {
        guard let model, let episode = model.playback.current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: episode.title,
            MPMediaItemPropertyArtist: model.showTitle(episode.podcastKey),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: model.engine.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: model.playback.isPlaying ? model.playback.speed : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: model.playback.speed,
            MPNowPlayingInfoPropertyMediaType: episode.isVideo
                ? MPNowPlayingInfoMediaType.video.rawValue
                : MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let duration = model.engine.duration {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let item = artworkItem(for: model.artworkURL(for: episode)) {
            info[MPMediaItemPropertyArtwork] = item
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// The artwork for the lock screen if it's on the device; otherwise
    /// starts fetching it and updates again when it arrives.
    private func artworkItem(for url: URL?) -> MPMediaItemArtwork? {
        guard let url, let model else { return nil }
        if let artwork, artwork.url == url { return artwork.item }
        if let file = model.artwork.cachedFile(for: url), let image = UIImage(contentsOfFile: file.path) {
            // The handler runs on a background queue, so it must not be
            // main-actor isolated.
            let item = MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
            artwork = (url, item)
            return item
        }
        if loadingArtwork != url {
            loadingArtwork = url
            let store = model.artwork
            Task { [weak self] in
                let file = await store.file(for: url)
                // Cleared either way: after a failure the next update asks
                // again, and the store decides when to really retry.
                if self?.loadingArtwork == url { self?.loadingArtwork = nil }
                if file != nil { self?.update() }
            }
        }
        return nil
    }
}
