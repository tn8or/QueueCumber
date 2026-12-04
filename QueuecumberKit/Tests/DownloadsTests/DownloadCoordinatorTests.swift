// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Feeds
import Foundation
import Storage
import Testing
@testable import Downloads

struct DownloadCoordinatorTests {
    private let now = Date(timeIntervalSince1970: 1_796_191_200)

    private func library(episodes count: Int, policy: DownloadPolicy? = nil) throws -> (Library, String, [String]) {
        let library = try Library.inMemory()
        let key = try library.subscribe(to: "https://example.com/feed", now: now)
        let feed = ParsedFeed(
            title: "Pickled Thoughts",
            author: nil,
            artworkURL: nil,
            podcastGUID: nil,
            episodes: (0..<count).map { index in
                ParsedEpisode(
                    guid: "ep-\(index)",
                    title: "Episode \(index)",
                    publishedAt: now.addingTimeInterval(TimeInterval(-index) * 86_400),
                    duration: 1800,
                    enclosure: Enclosure(url: URL(string: "https://cdn.example.com/\(index).mp3")!, length: 30_000_000, mimeType: "audio/mpeg"),
                    summary: nil
                )
            }
        )
        try library.apply(.updated(feed, Validators(), movedTo: nil), to: key, now: now)
        let keys = (0..<count).map { Keys.episodeKey(podcastKey: key, guid: "ep-\($0)") }
        return (library, key, keys)
    }

    @Test func recordsStartsSoTheyAreNotStartedTwice() throws {
        let (library, _, keys) = try library(episodes: 3)

        let first = try DownloadCoordinator.run(library: library, queue: keys, settings: DownloadSettings(), now: now)
        #expect(first.start.map(\.episodeKey) == keys)
        #expect(try library.downloads().allSatisfy { $0.state == .queued && $0.origin == .auto })

        let second = try DownloadCoordinator.run(library: library, queue: keys, settings: DownloadSettings(), now: now)
        #expect(second.start.isEmpty)
    }

    @Test func retriesKeepTheirAttemptCount() throws {
        let (library, _, keys) = try library(episodes: 1)
        try library.saveDownload(DownloadRecord(
            episodeKey: keys[0], state: .failed, origin: .auto,
            requestedAt: now.addingTimeInterval(-86_400), attempts: 1, failedAt: now.addingTimeInterval(-3600)
        ))
        let plan = try DownloadCoordinator.run(library: library, queue: keys, settings: DownloadSettings(), now: now)
        #expect(plan.retry == keys)
        let record = try #require(try library.download(keys[0]))
        #expect(record.state == .queued)
        #expect(record.attempts == 1)
        #expect(record.requestedAt == now.addingTimeInterval(-86_400))
    }

    @Test func overlappingRunsStartEachEpisodeOnce() async throws {
        let (library, _, keys) = try library(episodes: 3)
        let fixed = now
        let plans = try await withThrowingTaskGroup(of: DownloadPlan.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    try DownloadCoordinator.run(library: library, queue: keys, settings: DownloadSettings(), now: fixed)
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        let started = plans.flatMap { $0.start.map(\.episodeKey) }
        #expect(started.sorted() == keys.sorted())
    }

    @Test func playedDownloadsAreCleanedUpADayLater() throws {
        let (library, _, keys) = try library(episodes: 1)
        try library.saveDownload(DownloadRecord(episodeKey: keys[0], state: .done, localFile: "a.mp3", bytes: 30_000_000, origin: .auto, finishedAt: now))
        try library.markCompleted(keys[0], at: now)

        let sameDay = try DownloadCoordinator.run(library: library, queue: [], settings: DownloadSettings(), now: now.addingTimeInterval(3600))
        #expect(sameDay.remove.isEmpty)
        #expect(try library.download(keys[0])?.unwantedSince == now)

        let nextDay = try DownloadCoordinator.run(library: library, queue: [], settings: DownloadSettings(), now: now.addingTimeInterval(25 * 3600))
        #expect(nextDay.remove == [keys[0]])
        #expect(nextDay.filesToDelete == ["a.mp3"])
        #expect(try library.downloads().isEmpty)
    }

    @Test func alwaysShowsAreFilledWithoutAQueue() throws {
        let (library, show, keys) = try library(episodes: 5)
        try library.setDownloadPolicy(.always, maxEpisodes: 2, for: show)

        let plan = try DownloadCoordinator.run(library: library, queue: [], settings: DownloadSettings(), now: now)
        #expect(plan.start.map(\.episodeKey) == Array(keys.prefix(2)))
        #expect(plan.start.allSatisfy { $0.origin == .always })
    }

    @Test func expiredDownloadsKeepTheirMarker() throws {
        let (library, show, keys) = try library(episodes: 1)
        try library.setDownloadPolicy(.always, maxEpisodes: 3, for: show)
        try library.saveDownload(DownloadRecord(episodeKey: keys[0], state: .done, localFile: "a.mp3", bytes: 30_000_000, origin: .always, finishedAt: now))

        let later = now.addingTimeInterval(8 * 86_400)
        let plan = try DownloadCoordinator.run(library: library, queue: [], settings: DownloadSettings(keepManualDays: 7), now: later)
        #expect(plan.expire == [keys[0]])
        #expect(plan.filesToDelete == ["a.mp3"])
        #expect(try library.download(keys[0])?.state == .expired)
        #expect(try library.download(keys[0])?.localFile == nil)

        let again = try DownloadCoordinator.run(library: library, queue: [], settings: DownloadSettings(keepManualDays: 7), now: later)
        #expect(again.start.isEmpty)
        #expect(again.filesToDelete.isEmpty)
    }
}
