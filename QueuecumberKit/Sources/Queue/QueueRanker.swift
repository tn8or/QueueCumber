// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// An episode that could go in the queue.
public struct QueueCandidate: Equatable, Sendable {
    public var episodeKey: String
    public var podcastKey: String
    public var publishedAt: Date?
    /// When this device first saw the episode; used when there is no date.
    public var firstSeenAt: Date
    /// Seconds already listened to. Above zero means started.
    public var position: TimeInterval
    public var completed: Bool

    public init(
        episodeKey: String,
        podcastKey: String,
        publishedAt: Date?,
        firstSeenAt: Date,
        position: TimeInterval = 0,
        completed: Bool = false
    ) {
        self.episodeKey = episodeKey
        self.podcastKey = podcastKey
        self.publishedAt = publishedAt
        self.firstSeenAt = firstSeenAt
        self.position = position
        self.completed = completed
    }

    var date: Date { publishedAt ?? firstSeenAt }
}

/// A listening event, as stored in `listeningEvent`.
public struct ListeningSignal: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case started, finished, skipped, abandoned, removedFromQueue, movedUp, movedDown
        /// Taken out of the queue without counting against the show.
        case dismissed
    }

    public var episodeKey: String
    public var podcastKey: String
    public var kind: Kind
    public var at: Date

    public init(episodeKey: String, podcastKey: String, kind: Kind, at: Date) {
        self.episodeKey = episodeKey
        self.podcastKey = podcastKey
        self.kind = kind
        self.at = at
    }
}

/// An entry the user placed by hand. The ranking never moves it.
public struct ManualPlacement: Equatable, Sendable {
    public var episodeKey: String
    /// Zero-based position in the queue.
    public var position: Int

    public init(episodeKey: String, position: Int) {
        self.episodeKey = episodeKey
        self.position = position
    }
}

/// Why an episode is where it is, for the "why is this here?" line.
public enum QueueReason: Equatable, Sendable {
    /// You put it here.
    case manual
    /// The show is pinned.
    case pinnedShow
    /// You've started it.
    case inProgress
    /// You finish most episodes of this show.
    case favouriteShow
    /// It's new.
    case new
}

public struct RankedEntry: Equatable, Sendable {
    public var episodeKey: String
    public var score: Double
    public var reason: QueueReason
}

/// Queue ranking v1 (see "Queue ranking v1" in ARCHITECTURE.md): plain,
/// explainable rules over listening history.
public struct QueueRanker: Sendable {
    /// How fast the history of a show fades.
    public var affinityHalfLife: TimeInterval = 60 * 86_400
    /// How fast an episode stops counting as fresh.
    public var freshnessHalfLife: TimeInterval = 7 * 86_400
    /// The same, for shows that publish about daily.
    public var dailyFreshnessHalfLife: TimeInterval = 86_400
    /// A started episode gets this much on top.
    public var inProgressBonus: Double = 2
    /// The longest queue the ranking builds. A manual entry placed further
    /// down still keeps its position, and the queue is filled up to it.
    public var maxLength: Int = 50

    public init() {}

    public func rank(
        candidates: [QueueCandidate],
        history: [ListeningSignal],
        manual: [ManualPlacement] = [],
        pinnedShows: Set<String> = [],
        now: Date
    ) -> [RankedEntry] {
        // Episodes that are done with, or that the user took out of the queue.
        var excluded = Set<String>()
        for signal in history where [.finished, .skipped, .removedFromQueue, .dismissed].contains(signal.kind) {
            excluded.insert(signal.episodeKey)
        }
        let manualKeys = Set(manual.map(\.episodeKey))
        let affinity = showAffinity(history, now: now)
        let daily = dailyShows(candidates)

        var ranked: [RankedEntry] = []
        for candidate in candidates
        where !candidate.completed && !excluded.contains(candidate.episodeKey) && !manualKeys.contains(candidate.episodeKey) {
            let show = affinity[candidate.podcastKey] ?? 0
            let halfLife = daily.contains(candidate.podcastKey) ? dailyFreshnessHalfLife : freshnessHalfLife
            let age = max(0, now.timeIntervalSince(candidate.date))
            let freshness = pow(0.5, age / halfLife)
            let started = candidate.position > 0
            let score = show + freshness + (started ? inProgressBonus : 0)

            let reason: QueueReason
            if pinnedShows.contains(candidate.podcastKey) {
                reason = .pinnedShow
            } else if started {
                reason = .inProgress
            } else if show > freshness {
                reason = .favouriteShow
            } else {
                reason = .new
            }
            ranked.append(RankedEntry(episodeKey: candidate.episodeKey, score: score, reason: reason))
        }

        ranked.sort { a, b in
            let aPinned = a.reason == .pinnedShow, bPinned = b.reason == .pinnedShow
            if aPinned != bPinned { return aPinned }
            if a.score != b.score { return a.score > b.score }
            return a.episodeKey < b.episodeKey
        }

        // Trim the ranked entries before placing the manual ones, so trimming
        // never shifts a manual entry. Keep enough ranked entries to fill the
        // slots in front of every manual entry: a manual entry further down
        // than `maxLength` makes the queue longer rather than moving up.
        let placements = manual.sorted { $0.position < $1.position }
        var needed = 0
        for (earlier, placement) in placements.enumerated() {
            needed = max(needed, max(0, placement.position) - earlier)
        }
        let keep = max(maxLength - placements.count, needed)
        var queue = Array(ranked.prefix(max(0, keep)))

        // Manual entries go back where the user put them.
        for placement in placements {
            let index = min(max(0, placement.position), queue.count)
            queue.insert(RankedEntry(episodeKey: placement.episodeKey, score: .infinity, reason: .manual), at: index)
        }
        return queue
    }

    /// Finished minus skipped/abandoned episodes per show, faded over time,
    /// squashed into 0..<1 so a long history can't drown out freshness
    /// completely. Moving an episode up or down counts half.
    func showAffinity(_ history: [ListeningSignal], now: Date) -> [String: Double] {
        var raw: [String: Double] = [:]
        for signal in history {
            let weight: Double = switch signal.kind {
            case .finished: 1
            case .skipped, .abandoned, .removedFromQueue: -1
            case .movedUp: 0.5
            case .movedDown: -0.5
            case .started, .dismissed: 0
            }
            guard weight != 0 else { continue }
            let age = max(0, now.timeIntervalSince(signal.at))
            raw[signal.podcastKey, default: 0] += weight * pow(0.5, age / affinityHalfLife)
        }
        return raw.mapValues { tanh($0 / 3) }
    }

    /// Shows whose episodes come out about once a day or more often.
    func dailyShows(_ candidates: [QueueCandidate]) -> Set<String> {
        var dates: [String: [Date]] = [:]
        for candidate in candidates {
            if let published = candidate.publishedAt {
                dates[candidate.podcastKey, default: []].append(published)
            }
        }
        var result = Set<String>()
        for (show, showDates) in dates where showDates.count >= 3 {
            let sorted = showDates.sorted()
            let gaps = zip(sorted.dropFirst(), sorted).map { $0.timeIntervalSince($1) }.sorted()
            let median = gaps[gaps.count / 2]
            if median <= 1.5 * 86_400 { result.insert(show) }
        }
        return result
    }
}
