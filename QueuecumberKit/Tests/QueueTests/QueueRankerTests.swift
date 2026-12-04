// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Queue
import Testing

struct QueueRankerTests {
    private let now = Date(timeIntervalSince1970: 1_796_191_200)
    private let day: TimeInterval = 86_400
    private let ranker = QueueRanker()

    private func episode(_ key: String, show: String, daysOld: Double, position: TimeInterval = 0, completed: Bool = false) -> QueueCandidate {
        QueueCandidate(
            episodeKey: key,
            podcastKey: show,
            publishedAt: now.addingTimeInterval(-daysOld * day),
            firstSeenAt: now,
            position: position,
            completed: completed
        )
    }

    private func signal(_ kind: ListeningSignal.Kind, show: String, episode: String = "old", daysAgo: Double = 1) -> ListeningSignal {
        ListeningSignal(episodeKey: episode, podcastKey: show, kind: kind, at: now.addingTimeInterval(-daysAgo * day))
    }

    private func keys(_ entries: [RankedEntry]) -> [String] { entries.map(\.episodeKey) }

    @Test func newerEpisodesRankHigherWithoutHistory() {
        let queue = ranker.rank(
            candidates: [episode("old", show: "a", daysOld: 10), episode("new", show: "b", daysOld: 1)],
            history: [],
            now: now
        )
        #expect(keys(queue) == ["new", "old"])
        #expect(queue.allSatisfy { $0.reason == .new })
    }

    @Test func showsYouFinishBeatShowsYouSkip() {
        var history: [ListeningSignal] = []
        for index in 0..<6 {
            history.append(signal(.finished, show: "liked", episode: "l\(index)"))
            history.append(signal(.skipped, show: "skipped", episode: "s\(index)"))
        }
        let queue = ranker.rank(
            candidates: [episode("fromSkipped", show: "skipped", daysOld: 0), episode("fromLiked", show: "liked", daysOld: 3)],
            history: history,
            now: now
        )
        #expect(keys(queue) == ["fromLiked", "fromSkipped"])
        #expect(queue.first?.reason == .favouriteShow)
    }

    @Test func skippingOneEpisodeLeavesItOutWithoutHurtingTheShow() {
        let history = (0..<5).map { signal(.dismissed, show: "a", episode: "a\($0)") }
        let queue = ranker.rank(
            candidates: [episode("a0", show: "a", daysOld: 1), episode("a9", show: "a", daysOld: 1)],
            history: history,
            now: now
        )
        #expect(keys(queue) == ["a9"])
        #expect(ranker.showAffinity(history, now: now)["a"] == nil)
    }

        @Test func oldHistoryFades() {
        let fresh = ranker.showAffinity([signal(.finished, show: "a", daysAgo: 1)], now: now)["a"] ?? 0
        let stale = ranker.showAffinity([signal(.finished, show: "a", daysAgo: 120)], now: now)["a"] ?? 0
        #expect(stale < fresh / 3)
    }

    @Test func startedEpisodesComeFirst() {
        let queue = ranker.rank(
            candidates: [episode("new", show: "a", daysOld: 0), episode("halfway", show: "b", daysOld: 20, position: 600)],
            history: [],
            now: now
        )
        #expect(keys(queue) == ["halfway", "new"])
        #expect(queue.first?.reason == .inProgress)
    }

    @Test func playedSkippedAndRemovedEpisodesAreLeftOut() {
        let queue = ranker.rank(
            candidates: [
                episode("done", show: "a", daysOld: 0, completed: true),
                episode("skipped", show: "a", daysOld: 0),
                episode("removed", show: "a", daysOld: 0),
                episode("kept", show: "a", daysOld: 0),
            ],
            history: [
                signal(.skipped, show: "a", episode: "skipped"),
                signal(.removedFromQueue, show: "a", episode: "removed"),
            ],
            now: now
        )
        #expect(keys(queue) == ["kept"])
    }

    @Test func pinnedShowsGoFirst() {
        let queue = ranker.rank(
            candidates: [episode("started", show: "a", daysOld: 0, position: 60), episode("pinned", show: "p", daysOld: 30)],
            history: [],
            pinnedShows: ["p"],
            now: now
        )
        #expect(keys(queue) == ["pinned", "started"])
        #expect(queue.first?.reason == .pinnedShow)
    }

    @Test func manualPlacementsStayPut() {
        let queue = ranker.rank(
            candidates: [
                episode("one", show: "a", daysOld: 0),
                episode("two", show: "a", daysOld: 1),
                episode("three", show: "a", daysOld: 2),
                episode("mine", show: "b", daysOld: 100),
            ],
            history: [signal(.removedFromQueue, show: "b", episode: "mine")],
            manual: [ManualPlacement(episodeKey: "mine", position: 1)],
            now: now
        )
        #expect(keys(queue) == ["one", "mine", "two", "three"])
        #expect(queue[1].reason == .manual)
    }

    @Test func manualPlacementBeyondTheEndIsAppended() {
        let queue = ranker.rank(
            candidates: [episode("one", show: "a", daysOld: 0)],
            history: [],
            manual: [ManualPlacement(episodeKey: "mine", position: 40)],
            now: now
        )
        #expect(keys(queue) == ["one", "mine"])
    }

    @Test func dailyShowsFadeFaster() {
        let daily = (0..<5).map { episode("news\($0)", show: "news", daysOld: Double($0) + 3) }
        let weekly = [episode("weekly", show: "mag", daysOld: 3)]
        #expect(ranker.dailyShows(daily + weekly) == ["news"])
        let queue = ranker.rank(candidates: daily + weekly, history: [], now: now)
        #expect(queue.first?.episodeKey == "weekly")
    }

    @Test func queueIsCapped() {
        var settings = QueueRanker()
        settings.maxLength = 3
        let candidates = (0..<10).map { episode("e\($0)", show: "a", daysOld: Double($0)) }
        let queue = settings.rank(
            candidates: candidates,
            history: [],
            manual: [ManualPlacement(episodeKey: "mine", position: 1)],
            now: now
        )
        #expect(keys(queue) == ["e0", "mine", "e1"])
    }

    @Test func cappingNeverMovesAManualEntry() {
        var settings = QueueRanker()
        settings.maxLength = 3
        let candidates = (0..<10).map { episode("e\($0)", show: "a", daysOld: Double($0)) }
        let queue = settings.rank(
            candidates: candidates,
            history: [],
            manual: [ManualPlacement(episodeKey: "mine", position: 5), ManualPlacement(episodeKey: "also", position: 2)],
            now: now
        )
        #expect(keys(queue) == ["e0", "e1", "also", "e2", "e3", "mine"])
        #expect(queue.firstIndex { $0.episodeKey == "mine" } == 5)
        #expect(queue.firstIndex { $0.episodeKey == "also" } == 2)
    }

    @Test func undatedEpisodesUseFirstSeen() {
        let undated = QueueCandidate(episodeKey: "undated", podcastKey: "a", publishedAt: nil, firstSeenAt: now)
        let queue = ranker.rank(candidates: [episode("old", show: "b", daysOld: 5), undated], history: [], now: now)
        #expect(keys(queue) == ["undated", "old"])
    }
}
