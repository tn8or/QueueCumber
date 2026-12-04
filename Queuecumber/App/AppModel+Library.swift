// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Downloads
import Foundation
import Storage

/// What the Latest and Library screens read and do. Reads touch `revision`
/// first, so a screen redraws when the library changes.
extension AppModel {
    // MARK: Reading

    func latestEpisodes() -> [Episode] {
        _ = revision
        return (try? library.latestEpisodes(limit: 200)) ?? []
    }

    func subscriptions() -> [Podcast] {
        _ = revision
        return (try? library.subscriptions()) ?? []
    }

    func podcast(_ key: String) -> Podcast? {
        _ = revision
        return try? library.podcast(key)
    }

    func episodes(of podcastKey: String) -> [Episode] {
        _ = revision
        return (try? library.episodes(of: podcastKey)) ?? []
    }

    func downloadStates(_ episodes: [Episode]) -> [String: DownloadRecord] {
        _ = revision
        return (try? library.downloadStates(episodes.map(\.key))) ?? [:]
    }

    func isPlayed(_ episodeKey: String) -> Bool {
        _ = revision
        return (try? library.playState(episodeKey))?.completedAt != nil
    }

    /// Finished and running downloads, newest first, with their episodes.
    func downloadedEpisodes() -> [(episode: Episode, record: DownloadRecord)] {
        _ = revision
        let records = ((try? library.downloads()) ?? []).filter { $0.state != .expired }
        let episodes = (try? library.episodes(keys: records.map(\.episodeKey))) ?? []
        let byKey = Dictionary(episodes.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        return records
            .compactMap { record in byKey[record.episodeKey].map { ($0, record) } }
            .sorted { ($0.record.finishedAt ?? .distantFuture) > ($1.record.finishedAt ?? .distantFuture) }
    }

    // MARK: Doing

    func addToQueue(_ episodeKey: String, _ placement: Library.QueuePlacement) {
        try? library.addToQueue(episodeKey, placement)
        reloadQueue()
        runDownloads()
    }

    func download(_ episodeKey: String) {
        try? library.requestDownload(episodeKey)
        revision += 1
        runDownloads()
    }

    func deleteDownload(_ episodeKey: String) {
        if let file = try? library.deleteDownload(episodeKey) {
            downloads?.deleteFile(file)
        }
        revision += 1
        runDownloads()
    }

    func markPlayed(_ episodeKey: String, _ played: Bool) {
        if played {
            try? library.markCompleted(episodeKey)
            try? library.removeFromQueue(episodeKey)
        } else {
            try? library.markUnplayed(episodeKey)
        }
        reloadQueue()
        runDownloads()
    }

    func setDownloadPolicy(_ policy: DownloadPolicy, maxEpisodes: Int? = nil, for podcastKey: String) {
        try? library.setDownloadPolicy(policy, maxEpisodes: maxEpisodes, for: podcastKey)
        revision += 1
        runDownloads()
    }

    func setSpeed(_ speed: Double, for podcastKey: String) {
        if playback.current?.podcastKey == podcastKey {
            setSpeed(speed)
        } else {
            try? library.setPlaybackSpeed(speed, for: podcastKey)
        }
        revision += 1
    }

    /// Unsubscribes and takes the show's episodes out of the queue. Its
    /// downloads go 24 hours later, so an accidental tap can be undone by
    /// subscribing again.
    func unsubscribe(_ podcastKey: String) {
        try? library.unsubscribe(podcastKey)
        rebuildQueue()
        runDownloads()
    }

    /// Total size of the downloaded files.
    func downloadedBytes() -> Int64 {
        _ = revision
        return ((try? library.downloads()) ?? []).reduce(0) { $0 + ($1.state == .done ? $1.bytes ?? 0 : 0) }
    }

    // MARK: Settings storage

    static let playbackSettingsKey = "playbackSettings"
    static let downloadSettingsKey = "downloadSettings"
    static let syncSettingsKey = "syncSettings"

    static func load<T: Decodable>(_ type: T.Type, from key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func save(_ value: some Encodable, as key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

/// iCloud sync settings. Off until the user turns it on, as the privacy
/// policy says.
struct SyncSettings: Codable, Equatable {
    var enabled = false
    /// Share Up Next with the other devices that have this on.
    var shareQueue = false
}
