// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Queue
import Storage

/// Rebuilds the queue from the library with `QueueRanker`: after a refresh,
/// and when the listening history changes. Manual placements stay put.
public struct QueueMaintainer: Sendable {
    public var ranker: QueueRanker
    /// Only the newest this many unplayed episodes of a show are candidates,
    /// so subscribing to a show with a long back catalogue doesn't flood the
    /// queue. Started and manually placed episodes always are.
    public var perShowLimit: Int
    /// How far back the listening history counts (it fades anyway).
    public var historyWindow: TimeInterval

    public init(ranker: QueueRanker = QueueRanker(), perShowLimit: Int = 3, historyWindow: TimeInterval = 180 * 86_400) {
        self.ranker = ranker
        self.perShowLimit = max(1, perShowLimit)
        self.historyWindow = historyWindow
    }

    public func rebuild(library: Library, now: Date = Date()) throws {
        try library.updateQueue(historySince: now.addingTimeInterval(-historyWindow), now: now) { inputs in
            order(inputs, now: now)
        }
    }

    /// The ranking itself, separate from the database so it can be tested.
    func order(_ inputs: QueueInputs, now: Date) -> [QueuePick] {
        let manualKeys = Set(inputs.queue.filter { $0.origin == .manual }.map(\.episodeKey))
        let startedKeys = Set(inputs.playStates.values.filter { $0.completedAt == nil && $0.position > 0 }.map(\.episodeKey))

        // Newest `perShowLimit` per show, plus anything started.
        var byShow: [String: [Episode]] = [:]
        for episode in inputs.candidates where !manualKeys.contains(episode.key) {
            byShow[episode.podcastKey, default: []].append(episode)
        }
        var chosen: [Episode] = []
        for (_, episodes) in byShow {
            let sorted = episodes.sorted { ($0.publishedAt ?? $0.firstSeenAt) > ($1.publishedAt ?? $1.firstSeenAt) }
            chosen += sorted.enumerated()
                .filter { $0.offset < perShowLimit || startedKeys.contains($0.element.key) }
                .map(\.element)
        }

        let candidates = chosen.map { episode in
            QueueCandidate(
                episodeKey: episode.key,
                podcastKey: episode.podcastKey,
                publishedAt: episode.publishedAt,
                firstSeenAt: episode.firstSeenAt,
                position: inputs.playStates[episode.key]?.position ?? 0,
                completed: inputs.playStates[episode.key]?.completedAt != nil
            )
        }
        let history = inputs.history.compactMap { event -> ListeningSignal? in
            guard let kind = ListeningSignal.Kind(rawValue: event.kind.rawValue) else { return nil }
            return ListeningSignal(
                episodeKey: event.episodeKey, podcastKey: event.podcastKey, kind: kind, at: event.at,
                fractionHeard: event.fractionHeard, explored: event.queueReason == QueueReason.explore.rawValue
            )
        }
        // A finished episode leaves the queue even if it was placed by hand.
        let manual = inputs.queue
            .filter { $0.origin == .manual && inputs.playStates[$0.episodeKey]?.completedAt == nil }
            .map { ManualPlacement(episodeKey: $0.episodeKey, position: $0.position) }

        return ranker.rank(candidates: candidates, history: history, manual: manual, now: now)
            .map { QueuePick(episodeKey: $0.episodeKey, reason: $0.reason.rawValue) }
    }
}
