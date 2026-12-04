// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Storage

/// The download settings from ARCHITECTURE.md, with their defaults.
public struct DownloadSettings: Codable, Equatable, Sendable {
    /// Keep the top of the queue downloaded.
    public var autoDownload: Bool
    /// How much of the queue to keep downloaded.
    public var queueDepth: Int
    /// Total space downloads may use.
    public var capBytes: Int64
    /// "Keep manual downloads for X days": nil when the switch is off.
    public var keepManualDays: Int?
    /// Automatic downloads wait for Wi-Fi (no cellular, no Low Data Mode).
    /// Downloads started by hand use any connection.
    public var wifiOnly: Bool

    public init(
        autoDownload: Bool = true,
        queueDepth: Int = 5,
        capBytes: Int64 = 5_000_000_000,
        keepManualDays: Int? = nil,
        wifiOnly: Bool = true
    ) {
        self.autoDownload = autoDownload
        self.queueDepth = queueDepth
        self.capBytes = capBytes
        self.keepManualDays = keepManualDays
        self.wifiOnly = wifiOnly
    }
}

/// Everything the planner looks at. Built from the library by the caller.
public struct DownloadSnapshot: Sendable {
    public var podcasts: [Podcast]
    /// Episodes the planner may need: the queue's, every existing download's,
    /// and the newest ones of "Always download" shows.
    public var episodes: [Episode]
    /// Episode keys in queue order, top first.
    public var queue: [String]
    /// Finished episodes and when they were finished.
    public var completed: [String: Date]
    public var downloads: [DownloadRecord]

    public init(podcasts: [Podcast], episodes: [Episode], queue: [String], completed: [String: Date], downloads: [DownloadRecord]) {
        self.podcasts = podcasts
        self.episodes = episodes
        self.queue = queue
        self.completed = completed
        self.downloads = downloads
    }
}

public struct DownloadPlan: Equatable, Sendable {
    public struct Start: Equatable, Sendable {
        public var episodeKey: String
        public var origin: DownloadOrigin
    }

    /// New downloads, in priority order, within the storage cap.
    public var start: [Start] = []
    /// Downloads that just stopped being wanted, and since when.
    public var markUnwanted: [String: Date] = [:]
    /// Downloads that are wanted again within their 24 h grace period.
    public var clearUnwanted: [String] = []
    /// Downloads past "Keep manual downloads for X days": delete the file,
    /// keep the record as `expired` so it isn't downloaded straight back.
    public var expire: [String] = []
    /// Downloads to delete now (files) or cancel (unfinished), and forget.
    public var remove: [String] = []
    /// Failed downloads whose back-off is over. Those still wanted (and
    /// within the cap) are also in `start`.
    public var retry: [String] = []
    /// Files the caller must delete from the downloads folder: those of
    /// `expire` and `remove`. The coordinator clears or deletes their records
    /// in the same step, so this is the only place their names survive.
    public var filesToDelete: [String] = []
}

/// Decides what to download and what to clean up. A pure function of the
/// snapshot, the settings and the time, so every rule is unit-tested here.
///
/// The rules (ARCHITECTURE.md, "Downloads"):
/// - Auto-download keeps the top `queueDepth` unplayed queue episodes
///   downloaded, skipping shows set to "Never download".
/// - "Always download" shows keep their newest `alwaysMaxEpisodes` unplayed
///   episodes downloaded.
/// - Auto downloads go 24 h after they're played, or after they leave the
///   wanted set (skipped, removed, ranked below the top). Coming back within
///   those 24 h cancels the clock.
/// - Manual and "Always" downloads go 24 h after they're played. Unplayed,
///   they're kept, unless "Keep manual downloads for X days" is on: then
///   they go X days after downloading. "Always" ones that drop out of the
///   newest N go 24 h later.
/// - Everything from an unsubscribed show goes 24 h after unsubscribing.
/// - A failed download is retried after 15 min, then 30, 60 … (at most a
///   day), up to five times; it is forgotten once no longer wanted.
/// - Nothing is deleted to make room; when the cap is reached, fewer new
///   episodes are downloaded. Manual downloads count towards the cap.
public enum DownloadPlanner {
    public static let gracePeriod: TimeInterval = 24 * 60 * 60
    /// A failed download is retried at most this many times by itself.
    public static let maxAttempts = 5

    /// Wait before retry number `attempts + 1`: 15 min, doubling, at most a day.
    static func retryDelay(afterAttempts attempts: Int) -> TimeInterval {
        min(24 * 60 * 60, 15 * 60 * pow(2, Double(max(0, attempts - 1))))
    }

    /// Size assumed for an episode whose feed gives no length: its duration
    /// at 128 kbit/s, or 60 MB when the duration is unknown too.
    static func estimatedBytes(_ episode: Episode) -> Int64 {
        if let length = episode.enclosureLength, length > 0 { return length }
        if let duration = episode.duration, duration > 0 { return Int64(duration * 16_000) }
        return 60_000_000
    }

    public static func plan(_ snapshot: DownloadSnapshot, settings: DownloadSettings, now: Date) -> DownloadPlan {
        let podcasts = Dictionary(snapshot.podcasts.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let episodes = Dictionary(snapshot.episodes.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

        func podcast(of episodeKey: String) -> Podcast? {
            episodes[episodeKey].flatMap { podcasts[$0.podcastKey] }
        }
        func isPlayed(_ key: String) -> Bool { snapshot.completed[key] != nil }

        // 1. What should be on the device.
        var wantedAuto: [String] = []
        if settings.autoDownload {
            for key in snapshot.queue where wantedAuto.count < settings.queueDepth {
                guard !isPlayed(key), !wantedAuto.contains(key),
                      let show = podcast(of: key), show.unsubscribedAt == nil, show.downloadPolicy != .never
                else { continue }
                wantedAuto.append(key)
            }
        }

        var wantedAlways: [String] = []
        let newestFirst = snapshot.episodes.sorted { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
        for show in snapshot.podcasts where show.downloadPolicy == .always && show.unsubscribedAt == nil {
            let newest = newestFirst
                .filter { $0.podcastKey == show.key && !isPlayed($0.key) }
                .prefix(max(0, show.alwaysMaxEpisodes))
            wantedAlways.append(contentsOf: newest.map(\.key))
        }
        let wanted = Set(wantedAuto).union(wantedAlways)

        // 2. Existing downloads: keep, start the clock, or remove.
        var plan = DownloadPlan()
        var removing = Set<String>()
        var kept = Set<String>()
        var usedBytes: Int64 = 0

        for record in snapshot.downloads {
            let key = record.episodeKey
            let show = podcast(of: key)

            if record.state == .expired {
                // Keep the marker while the episode would otherwise be
                // downloaded again; forget it once nothing wants it.
                if wanted.contains(key) && !isPlayed(key) {
                    kept.insert(key)
                } else {
                    removing.insert(key)
                }
                continue
            }

            // The moment this download stopped being wanted, if it has.
            var unwantedSince: Date?
            var removeNow = false

            if let show, let left = show.unsubscribedAt {
                unwantedSince = left
            } else if let playedAt = snapshot.completed[key], playedAt >= (record.requestedAt ?? .distantPast) {
                // Played after it was asked for. One downloaded again to
                // listen to again waits for the next play.
                unwantedSince = playedAt
            } else if show == nil {
                // The episode or show is gone from the library.
                unwantedSince = record.unwantedSince ?? now
            } else {
                switch record.origin {
                case .manual:
                    removeNow = isExpiredManual(record, settings: settings, now: now)
                case .always:
                    if isExpiredManual(record, settings: settings, now: now) {
                        removeNow = true
                    } else if !wanted.contains(key) {
                        unwantedSince = record.unwantedSince ?? now
                    }
                case .auto:
                    if !wanted.contains(key) {
                        unwantedSince = record.unwantedSince ?? now
                    }
                }
            }

            if record.state == .failed {
                // Nothing on disk. Forget it once it isn't wanted; otherwise
                // keep it (the UI shows the failure) and retry after a
                // back-off, a limited number of times.
                if unwantedSince != nil || removeNow {
                    removing.insert(key)
                } else if record.attempts < maxAttempts,
                          now.timeIntervalSince(record.failedAt ?? .distantPast) >= retryDelay(afterAttempts: record.attempts) {
                    plan.retry.append(key)
                } else {
                    kept.insert(key)
                }
                continue
            }
            if removeNow {
                plan.expire.append(key)
                kept.insert(key)
                continue
            }
            if record.state != .done && unwantedSince != nil {
                // Unfinished and no longer wanted: cancel, no grace period.
                removing.insert(key)
                continue
            }
            if let since = unwantedSince {
                let clockStart = record.unwantedSince.map { min($0, since) } ?? since
                if now.timeIntervalSince(clockStart) >= gracePeriod {
                    removing.insert(key)
                    continue
                }
                if record.unwantedSince != clockStart {
                    plan.markUnwanted[key] = clockStart
                }
            } else if record.unwantedSince != nil {
                plan.clearUnwanted.append(key)
            }

            kept.insert(key)
            usedBytes += record.bytes ?? episodes[key].map(estimatedBytes) ?? 0
        }

        // 3. New downloads, queue first, within the cap.
        var candidates = wantedAuto.map { ($0, DownloadOrigin.auto) }
            + wantedAlways.filter { !wantedAuto.contains($0) }.map { ($0, DownloadOrigin.always) }
        // Manual downloads that failed aren't in the wanted sets; retry them last.
        let origins = Dictionary(snapshot.downloads.map { ($0.episodeKey, $0.origin) }, uniquingKeysWith: { first, _ in first })
        for key in plan.retry where !wanted.contains(key) {
            candidates.append((key, origins[key] ?? .manual))
        }
        for (key, origin) in candidates where !kept.contains(key) {
            guard let episode = episodes[key] else { continue }
            let size = estimatedBytes(episode)
            guard usedBytes + size <= settings.capBytes else { continue }
            usedBytes += size
            // A retried manual download stays manual, even if the queue
            // wants it too, so it keeps the manual cleanup rules.
            let keptOrigin: DownloadOrigin = origins[key] == .manual ? .manual : origin
            plan.start.append(DownloadPlan.Start(episodeKey: key, origin: keptOrigin))
        }

        plan.remove = snapshot.downloads.map(\.episodeKey).filter { removing.contains($0) }
        let deleting = Set(plan.remove).union(plan.expire)
        plan.filesToDelete = snapshot.downloads
            .filter { deleting.contains($0.episodeKey) }
            .compactMap(\.localFile)
        plan.clearUnwanted.sort()
        return plan
    }

    private static func isExpiredManual(_ record: DownloadRecord, settings: DownloadSettings, now: Date) -> Bool {
        guard let days = settings.keepManualDays, let finished = record.finishedAt else { return false }
        return now.timeIntervalSince(finished) >= TimeInterval(days) * 24 * 60 * 60
    }
}
