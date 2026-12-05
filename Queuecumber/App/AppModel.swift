// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Artwork
import Downloads
import Feeds
import Foundation
import Observation
import Playback
import Refresh
import Storage
import Sync
import UIKit

/// The app's state: the library, the player and the queue on screen.
@MainActor
@Observable
final class AppModel {
    let library: Library
    let playback: PlaybackController
    let engine: AVPlayerEngine
    let artwork: ArtworkStore
    /// Nil in UI tests, whose episodes are local files.
    let downloads: DownloadExecutor?

    /// The queue, as episodes, in order.
    private(set) var queue: [Episode] = []
    private(set) var isRefreshing = false
    /// A message for the user when something went wrong. Never contains a
    /// feed address: private feeds carry their access token in it.
    var problem: String?
    /// What the last play request did; shown to UI tests only.
    private(set) var debugStatus = ""
    /// Bumped whenever the library changes (refresh, queue, downloads), so
    /// screens that read from it redraw. See `AppModel+Library.swift`.
    var revision = 0

    /// The model the app runs on, for the CarPlay scene, which SwiftUI's
    /// environment doesn't reach.
    static weak var current: AppModel?

    /// Playback settings, saved on this device.
    var playbackSettings: PlaybackSettings {
        didSet {
            playback.settings = playbackSettings
            Self.save(playbackSettings, as: Self.playbackSettingsKey)
            nowPlaying?.applySettings()
        }
    }

    /// Download settings, saved on this device.
    var downloadSettings: DownloadSettings {
        didSet {
            Self.save(downloadSettings, as: Self.downloadSettingsKey)
            runDownloads()
        }
    }

    /// iCloud sync settings, saved on this device.
    var syncSettings: SyncSettings {
        didSet { applySyncSettings(from: oldValue) }
    }

    /// Running while iCloud sync is on.
    @ObservationIgnored private(set) var cloudSync: CloudSync?
    /// Off in UI tests and previews, which have no iCloud entitlement.
    @ObservationIgnored private let syncAllowed: Bool
    @ObservationIgnored private var remoteChangeHandling: Task<Void, Never>?

    @ObservationIgnored private var showTitles: [String: String] = [:]
    @ObservationIgnored private var showArtwork: [String: URL?] = [:]
    @ObservationIgnored private let refresher: FeedRefresher
    @ObservationIgnored private let maintainer = QueueMaintainer()
    @ObservationIgnored private var nowPlaying: NowPlayingCenter?
    @ObservationIgnored private var interruptionObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var downloadRun: Task<Void, Never>?

    init(library: Library? = nil, artwork: ArtworkStore? = nil, downloadsEnabled: Bool = true, syncAllowed: Bool = true) {
        let library = library ?? Self.openLibrary()
        let engine = AVPlayerEngine()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let downloads = downloadsEnabled ? DownloadExecutor(library: library, appVersion: version) : nil
        let playbackSettings = Self.load(PlaybackSettings.self, from: Self.playbackSettingsKey) ?? PlaybackSettings()
        self.playbackSettings = playbackSettings
        self.downloadSettings = Self.load(DownloadSettings.self, from: Self.downloadSettingsKey) ?? DownloadSettings()
        self.syncSettings = Self.load(SyncSettings.self, from: Self.syncSettingsKey) ?? SyncSettings()
        self.syncAllowed = syncAllowed
        self.library = library
        self.engine = engine
        self.downloads = downloads
        // A downloaded episode plays from its file; otherwise it streams.
        self.playback = PlaybackController(library: library, engine: engine, settings: playbackSettings, mediaURL: { episode in
            downloads?.localFile(for: episode.key) ?? episode.enclosureURL
        })
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        self.artwork = artwork ?? ArtworkStore(
            directory: caches.appendingPathComponent("Artwork", isDirectory: true),
            source: ArtworkFetcher(appVersion: version)
        )
        self.refresher = FeedRefresher(source: FeedFetcher(appVersion: version))

        AudioSession.configure()
        nowPlaying = NowPlayingCenter(model: self)
        interruptionObserver = AudioSession.observeInterruptions(
            onBegan: { [weak self] in self?.pause() },
            onEnded: { [weak self] shouldResume in if shouldResume { self?.resume() } }
        )
        playback.onQueueChange = { [weak self] in self?.afterPlaybackChange() }
        playback.context = {
            ListeningContext(
                route: AudioSession.currentRoute(),
                device: AppModel.deviceKind,
                timeZone: TimeZone.current.identifier
            )
        }
        downloads?.onChange = { [weak self] in
            Task { @MainActor in self?.revision += 1 }
        }
        Self.current = self
        reloadQueue()
        startTicking()
        runDownloads()
        startSyncIfWanted()
    }

    /// The library database in Application Support, or an empty in-memory
    /// one if it can't be opened (the problem is shown to the user).
    private static func openLibrary() -> Library {
        do {
            let folder = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            ).appendingPathComponent("Queuecumber", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return try Library(path: folder.appendingPathComponent("library.sqlite").path)
        } catch {
            // Only reachable if the disk is full or the file is damaged.
            return try! Library.inMemory()
        }
    }

    // MARK: Library

    func showTitle(_ podcastKey: String) -> String {
        if let title = showTitles[podcastKey] { return title }
        let title = (try? library.podcast(podcastKey)?.title) ?? nil
        showTitles[podcastKey] = title
        return title ?? ""
    }

    /// The episode's own artwork, or its show's.
    func artworkURL(for episode: Episode) -> URL? {
        if let own = episode.artworkURL { return own }
        if let cached = showArtwork[episode.podcastKey] { return cached }
        let url = (try? library.podcast(episode.podcastKey)?.artworkURL) ?? nil
        showArtwork[episode.podcastKey] = url
        return url
    }

    func reloadQueue() {
        revision += 1
        let entries = (try? library.queue()) ?? []
        queue = entries.compactMap { try? library.episode($0.episodeKey) }
    }

    /// Adds a show by its feed address, fetches it and rebuilds the queue.
    func subscribe(to address: String) async -> Bool {
        do {
            let key = try library.subscribe(to: address)
            let outcome = try await refresher.refresh(key, library: library, policy: NetworkPolicy(wifiOnly: false))
            if case let .failure(error)? = outcome {
                problem = Self.describe(error)
            }
            try maintainer.rebuild(library: library)
            reloadQueue()
            return true
        } catch is FeedURLError {
            problem = String(localized: "That doesn't look like a podcast feed address.")
        } catch {
            problem = String(localized: "Couldn't add the show.")
        }
        return false
    }

    /// Subscribes to many shows at once (an OPML import or a pasted list)
    /// and fetches just those, a few at a time, even while another refresh
    /// runs.
    /// `added` counts every show now in the library, `failed` the addresses
    /// that couldn't be added plus the shows that couldn't be fetched yet.
    func subscribeAll(_ addresses: [String]) async -> (added: Int, failed: Int) {
        var keys = Set<String>()
        var failed = 0
        for address in addresses {
            if let key = try? library.subscribe(to: address) {
                keys.insert(key)
            } else {
                failed += 1
            }
        }
        guard !keys.isEmpty else { return (0, failed) }
        do {
            let summary = try await refresher.refreshAll(
                library: library, policy: NetworkPolicy(wifiOnly: false), only: keys
            )
            failed += summary.failed.count
            try maintainer.rebuild(library: library)
        } catch {
            problem = String(localized: "Couldn't refresh your shows.")
        }
        showTitles = [:]
        showArtwork = [:]
        reloadQueue()
        runDownloads()
        return (keys.count, failed)
    }

    /// Checks every show for new episodes (all of them when `force`, as for
    /// pull to refresh) and rebuilds the queue.
    func refresh(force: Bool = false) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            _ = try await refresher.refreshAll(library: library, policy: NetworkPolicy(wifiOnly: false), force: force)
            try maintainer.rebuild(library: library)
        } catch {
            problem = String(localized: "Couldn't refresh your shows.")
        }
        showTitles = [:]
        showArtwork = [:]
        reloadQueue()
        runDownloads()
    }

    /// Re-ranks the queue now (after an unsubscribe, say) instead of at the
    /// next refresh.
    func rebuildQueue() {
        try? maintainer.rebuild(library: library)
        reloadQueue()
    }

    // MARK: iCloud sync

    private func applySyncSettings(from old: SyncSettings) {
        Self.save(syncSettings, as: Self.syncSettingsKey)
        if syncSettings.enabled != old.enabled {
            syncSettings.enabled ? startSyncIfWanted() : stopSync()
        }
        if syncSettings.shareQueue != old.shareQueue, let cloudSync {
            let share = syncSettings.shareQueue
            Task { await cloudSync.setShareQueue(share) }
        }
    }

    private func startSyncIfWanted() {
        guard syncAllowed, syncSettings.enabled, cloudSync == nil else { return }
        let sync = CloudSync(
            library: library,
            shareQueue: syncSettings.shareQueue,
            onRemoteChange: { [weak self] in
                Task { @MainActor in self?.remoteChangesArrived() }
            },
            onStop: { [weak self] _ in
                Task { @MainActor in self?.syncStoppedElsewhere() }
            }
        )
        cloudSync = sync
        sync.start()
        // Silent pushes tell the sync engine another device changed
        // something; it handles them itself.
        UIApplication.shared.registerForRemoteNotifications()
    }

    private func stopSync() {
        cloudSync?.stop()
        cloudSync = nil
    }

    /// Checks iCloud now and sends what's waiting, as the app comes to the front.
    func syncNow() async {
        guard let cloudSync else { return }
        await cloudSync.fetchChanges()
        await cloudSync.sendChanges()
    }

    /// Deletes the app's data in iCloud and turns sync off on every device.
    func removeICloudData() async {
        do {
            try await cloudSync?.removeICloudData()
            cloudSync = nil
            syncSettings.enabled = false
        } catch {
            problem = String(localized: "Couldn't remove the iCloud data. Check the connection and try again.")
        }
    }

    /// Another device changed something: show it, fetch shows that are new
    /// here and re-rank. Changes come in bursts, so wait a moment first.
    private func remoteChangesArrived() {
        guard remoteChangeHandling == nil else { return }
        remoteChangeHandling = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self else { return }
            self.remoteChangeHandling = nil
            self.showTitles = [:]
            self.showArtwork = [:]
            self.rebuildQueue()
            await self.refresh()
        }
    }

    private func syncStoppedElsewhere() {
        cloudSync = nil
        syncSettings.enabled = false
        problem = String(localized: "iCloud sync was turned off because its data was removed from iCloud. Your library on this device is unchanged.")
    }

    // MARK: Downloads

    /// Applies the download rules to the current queue. Runs one at a time,
    /// in order, so two runs never start the same transfer.
    @discardableResult
    func runDownloads() -> Task<Void, Never>? {
        guard let downloads else { return nil }
        let queue = self.queue.map(\.key)
        let settings = downloadSettings
        let previous = downloadRun
        let run = Task {
            await previous?.value
            await downloads.run(queue: queue, settings: settings)
        }
        downloadRun = run
        return run
    }

    /// Background app refresh: check the feeds and fetch what's new.
    func backgroundRefresh() async {
        await syncNow()
        // refresh() starts a download run when it's done; wait for it.
        await refresh()
        await downloadRun?.value
    }

    private static func describe(_ error: FeedFetchError) -> String {
        switch error {
        case .insecureOnly: String(localized: "This show is not available securely.")
        case .httpStatus(401), .httpStatus(403): String(localized: "The feed refused access. Check the address or login.")
        case .httpStatus, .parse: String(localized: "The feed couldn't be read.")
        case .network: String(localized: "No connection. The show will be checked again later.")
        }
    }

    // MARK: Queue

    /// "Skip This Episode": out of Up Next, counting only a little against
    /// the show. It stays unplayed, in Latest and on the show's page.
    func skipEpisode(_ episodeKey: String) {
        leaveQueue(episodeKey, holdAgainstShow: false)
    }

    /// "Less From This Show": out of Up Next, and the show ranks lower.
    func removeFromQueue(_ episodeKey: String) {
        leaveQueue(episodeKey, holdAgainstShow: true)
    }

    private func leaveQueue(_ episodeKey: String, holdAgainstShow: Bool) {
        // The episode playing moves on to the next one.
        if playback.current?.key == episodeKey {
            try? playback.skipToNextEpisode(holdAgainstShow: holdAgainstShow, source: .upNext)
            afterPlaybackChange()
            return
        }
        if let episode = queue.first(where: { $0.key == episodeKey }) {
            try? playback.record(holdAgainstShow ? .removedFromQueue : .dismissed, for: episode, source: .upNext)
        }
        try? library.removeFromQueue(episodeKey)
        reloadQueue()
        runDownloads()
    }

    // MARK: Playback

    /// What kind of device this is, for the listening history.
    static var deviceKind: DeviceKind {
        switch UIDevice.current.userInterfaceIdiom {
        case .phone: .phone
        case .pad: .pad
        case .tv: .tv
        case .mac: .mac
        case .vision: .vision
        default: .other
        }
    }

    func play(_ episodeKey: String, from source: ListeningSource) {
        AudioSession.activate()
        do {
            try playback.play(episodeKey, source: source)
            debugStatus = "played \(episodeKey) current=\(playback.current?.key ?? "nil") playing=\(playback.isPlaying)"
        } catch {
            debugStatus = "play failed: \(error)"
            problem = String(localized: "Couldn't play the episode.")
        }
        afterPlaybackChange()
    }

    func resume(from source: ListeningSource? = nil) {
        AudioSession.activate()
        playback.resume(source: source)
        afterPlaybackChange()
    }

    func pause() {
        playback.pause()
        afterPlaybackChange()
    }

    func togglePlayPause() {
        playback.isPlaying ? pause() : resume()
    }

    func skipForward() {
        playback.skipForward()
        nowPlaying?.update()
    }

    func skipBack() {
        playback.skipBack()
        nowPlaying?.update()
    }

    func seek(to time: TimeInterval) {
        playback.seek(to: time)
        nowPlaying?.update()
    }

    func nextCommand() {
        try? playback.nextCommand(source: .remote)
        afterPlaybackChange()
    }

    func previousCommand() {
        playback.previousCommand()
        nowPlaying?.update()
    }

    func skipToNextEpisode() {
        try? playback.skipToNextEpisode(source: .player)
        afterPlaybackChange()
    }

    func setSpeed(_ speed: Double) {
        try? playback.setSpeed(speed)
        nowPlaying?.update()
    }

    func setSleepTimer(_ timer: SleepTimer?) {
        playback.setSleepTimer(timer)
    }

    private func afterPlaybackChange() {
        reloadQueue()
        nowPlaying?.update()
        runDownloads()
    }

    /// Every 5 seconds: save the position, check for "played", run the sleep
    /// timer, and keep the queue and lock screen current.
    private func startTicking() {
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                try? self.playback.tick()
                self.nowPlaying?.update()
            }
        }
    }
}
