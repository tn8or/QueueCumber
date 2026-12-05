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
        /// "Skip This Episode": out of the queue, held against the show a little.
        case dismissed
        /// Left unfinished for another episode; neutral.
        case switched
    }

    public var episodeKey: String
    public var podcastKey: String
    public var kind: Kind
    public var at: Date
    /// How far into the episode (0...1) the user was, when known.
    public var fractionHeard: Double?
    /// The episode was in the exploration slot: a skip counts half.
    public var explored: Bool

    public init(
        episodeKey: String, podcastKey: String, kind: Kind, at: Date,
        fractionHeard: Double? = nil, explored: Bool = false
    ) {
        self.episodeKey = episodeKey
        self.podcastKey = podcastKey
        self.kind = kind
        self.at = at
        self.fractionHeard = fractionHeard
        self.explored = explored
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

/// Why an episode is where it is, for the "why is this here?" line. The raw
/// value is stored with the queue entry and with listening events.
public enum QueueReason: String, Equatable, Sendable {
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
    /// Something different: a show you haven't heard lately (the
    /// exploration slot, so the ranking doesn't only feed itself).
    case explore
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
    /// Zero-based place of the exploration slot: the 5th entry.
    public var explorationSlot: Int = 4
    /// A show counts as heard lately when one of its episodes is among the
    /// last this many started.
    public var explorationLookback: Int = 10
    /// A skip or "Skip This Episode" past this share of the episode doesn't
    /// count against the show: the user heard most of it.
    public var mostlyHeard: Double = 0.5
    /// What "Skip This Episode" counts against the show.
    public var dismissWeight: Double = -0.3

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
        explore(&ranked, candidates: candidates, history: history)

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

    /// Makes sure the first `explorationSlot + 1` entries hold an episode of
    /// a show not heard lately. If none does, the best such episode moves
    /// to the exploration slot (after any pinned shows): from the show heard
    /// longest ago (never counts as longest), its newest episode.
    /// Deterministic, so the queue doesn't jump between rebuilds.
    func explore(_ ranked: inout [RankedEntry], candidates: [QueueCandidate], history: [ListeningSignal]) {
        let slot = max(0, explorationSlot)
        guard ranked.count > slot + 1 else { return }
        let byKey = Dictionary(candidates.map { ($0.episodeKey, $0) }, uniquingKeysWith: { first, _ in first })

        // Shows of the last `explorationLookback` episodes started, and
        // when each show was last heard at all.
        var recentShows = Set<String>()
        var recentEpisodes = Set<String>()
        var lastHeard: [String: Date] = [:]
        for signal in history.sorted(by: { $0.at > $1.at }) where signal.kind == .started || signal.kind == .finished {
            if lastHeard[signal.podcastKey] == nil { lastHeard[signal.podcastKey] = signal.at }
            if signal.kind == .started, recentEpisodes.count < explorationLookback,
               recentEpisodes.insert(signal.episodeKey).inserted {
                recentShows.insert(signal.podcastKey)
            }
        }
        func isFresh(_ entry: RankedEntry) -> Bool {
            guard let show = byKey[entry.episodeKey]?.podcastKey else { return false }
            return !recentShows.contains(show)
        }
        // Pinned shows are the user's own choice, not something different.
        if ranked.prefix(slot + 1).contains(where: { $0.reason != .pinnedShow && isFresh($0) }) { return }

        var best: (index: Int, heard: Date, date: Date)?
        for index in ranked.indices.dropFirst(slot + 1) {
            let entry = ranked[index]
            guard entry.reason != .pinnedShow, isFresh(entry), let candidate = byKey[entry.episodeKey] else { continue }
            let heard = lastHeard[candidate.podcastKey] ?? .distantPast
            if let current = best {
                if heard > current.heard { continue }
                if heard == current.heard, candidate.date <= current.date { continue }
            }
            best = (index, heard, candidate.date)
        }
        guard let best else { return }
        var entry = ranked.remove(at: best.index)
        entry.reason = .explore
        let pinned = ranked.prefix { $0.reason == .pinnedShow }.count
        ranked.insert(entry, at: min(max(slot, pinned), ranked.count))
    }

    /// Per show: finished episodes count up; skips heard less than halfway,
    /// "Less From This Show" and abandoned ones count down; "Skip This
    /// Episode" counts down a little; switching to another episode counts
    /// nothing. Faded over time and squashed into 0..<1 so a long history
    /// can't drown out freshness completely. Moving an episode up or down
    /// counts half. A skip of the exploration pick counts half too: it was
    /// our idea, not the user's.
    func showAffinity(_ history: [ListeningSignal], now: Date) -> [String: Double] {
        var raw: [String: Double] = [:]
        for signal in history {
            let mostlyHeard = (signal.fractionHeard ?? 0) >= self.mostlyHeard
            var weight: Double = switch signal.kind {
            case .finished: 1
            case .skipped: mostlyHeard ? 0 : -1
            case .dismissed: mostlyHeard ? 0 : dismissWeight
            case .abandoned, .removedFromQueue: -1
            case .movedUp: 0.5
            case .movedDown: -0.5
            case .started, .switched: 0
            }
            if signal.explored, signal.kind == .skipped || signal.kind == .dismissed { weight /= 2 }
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
