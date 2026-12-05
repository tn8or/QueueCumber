// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CarPlay
import Storage
import UIKit

/// Queuecumber in the car: Up Next, Latest and the shows, as CarPlay list
/// templates, and the system Now Playing screen. It drives the same
/// AppModel as the phone, so the queue, positions and history are shared.
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var upNext = CPListTemplate(title: String(localized: "Up Next"), sections: [])
    private var latest = CPListTemplate(title: String(localized: "Latest"), sections: [])
    private var library = CPListTemplate(title: String(localized: "Library"), sections: [])
    private var watching = false

    private var model: AppModel? { AppModel.current }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        upNext.tabImage = UIImage(systemName: "list.bullet")
        latest.tabImage = UIImage(systemName: "clock")
        library.tabImage = UIImage(systemName: "square.stack")
        upNext.emptyViewTitleVariants = [String(localized: "Nothing in Up Next")]
        latest.emptyViewTitleVariants = [String(localized: "No episodes yet")]
        library.emptyViewTitleVariants = [String(localized: "Add shows on your iPhone")]

        let tabs = CPTabBarTemplate(templates: [upNext, latest, library])
        interfaceController.setRootTemplate(tabs, animated: false, completion: nil)
        configureNowPlaying()
        reload()
        watchModel()
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        self.interfaceController = nil
        watching = false
    }

    // MARK: Lists

    private func reload() {
        guard let model else { return }
        upNext.updateSections([CPListSection(items: items(for: Array(model.queue.prefix(limit))))])
        latest.updateSections([CPListSection(items: items(for: Array(model.latestEpisodes().prefix(limit))))])
        library.updateSections([CPListSection(items: model.subscriptions().prefix(limit).map(showItem))])
    }

    /// CarPlay caps how many rows a list may hold.
    private var limit: Int { max(1, min(CPListTemplate.maximumItemCount, 100)) }

    private func items(for episodes: [Episode]) -> [CPListItem] {
        guard let model else { return [] }
        return episodes.map { episode in
            let item = CPListItem(
                text: episode.title,
                detailText: model.showTitle(episode.podcastKey),
                image: artwork(model.artworkURL(for: episode))
            )
            item.isPlaying = model.playback.current?.key == episode.key
            item.handler = { [weak self] _, completion in
                self?.play(episode.key)
                completion()
            }
            return item
        }
    }

    private func showItem(_ show: Podcast) -> CPListItem {
        let item = CPListItem(text: show.title, detailText: show.author, image: artwork(show.artworkURL))
        item.accessoryType = .disclosureIndicator
        item.handler = { [weak self] _, completion in
            self?.openShow(show)
            completion()
        }
        return item
    }

    private func openShow(_ show: Podcast) {
        guard let model else { return }
        let episodes = Array(model.episodes(of: show.key).prefix(limit))
        let list = CPListTemplate(title: show.title, sections: [CPListSection(items: items(for: episodes))])
        interfaceController?.pushTemplate(list, animated: true, completion: nil)
    }

    /// Artwork already on the device; nothing is fetched for the car list.
    private func artwork(_ url: URL?) -> UIImage? {
        guard let url, let file = model?.artwork.cachedFile(for: url) else {
            return UIImage(systemName: "waveform")
        }
        return UIImage(contentsOfFile: file.path)
    }

    private func play(_ episodeKey: String) {
        model?.play(episodeKey, from: .carPlay)
        showNowPlaying()
    }

    // MARK: Now Playing

    private func configureNowPlaying() {
        let nowPlaying = CPNowPlayingTemplate.shared
        nowPlaying.isUpNextButtonEnabled = true
        nowPlaying.upNextTitle = String(localized: "Up Next")
        nowPlaying.add(self)
        let rate = CPNowPlayingPlaybackRateButton { [weak self] _ in
            self?.cycleSpeed()
        }
        nowPlaying.updateNowPlayingButtons([rate])
    }

    private func showNowPlaying() {
        guard let interfaceController,
              interfaceController.topTemplate !== CPNowPlayingTemplate.shared
        else { return }
        interfaceController.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
    }

    /// The rate button steps through the player's speeds.
    private func cycleSpeed() {
        guard let model else { return }
        let speeds = NowPlayingView.speeds
        let current = model.playback.speed
        let next = speeds.first { $0 > current + 0.01 } ?? speeds[0]
        model.setSpeed(next)
    }

    // MARK: Keeping up with the phone

    /// Rebuilds the lists whenever the library or the playing episode
    /// changes.
    private func watchModel() {
        guard !watching else { return }
        watching = true
        observe()
    }

    private func observe() {
        guard watching, let model else { return }
        withObservationTracking {
            _ = model.revision
            _ = model.queue
            _ = model.playback.current
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.watching else { return }
                self.reload()
                self.observe()
            }
        }
    }
}

extension CarPlaySceneDelegate: CPNowPlayingTemplateObserver {
    nonisolated func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        Task { @MainActor in
            self.interfaceController?.popToRootTemplate(animated: true, completion: nil)
        }
    }
}
