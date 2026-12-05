// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Feeds
import Foundation
@testable import Refresh
import Storage
import Testing

struct QueueMaintainerTests {
    private let now = Date(timeIntervalSince1970: 1_796_191_200)
    private let day: TimeInterval = 86_400

    /// A library with one show per entry in `shows`, each with that many
    /// daily episodes, newest published yesterday.
    private func library(shows: [String: Int]) throws -> (Library, [String: [String]]) {
        let library = try Library.inMemory()
        var keys: [String: [String]] = [:]
        for (name, count) in shows {
            let show = try library.subscribe(to: "https://\(name).example.com/feed", now: now)
            let feed = ParsedFeed(
                title: name, author: nil, artworkURL: nil, podcastGUID: nil,
                episodes: (0..<count).map { index in
                    ParsedEpisode(
                        guid: "\(name)-\(index)",
                        title: "\(name) \(index)",
                        publishedAt: now.addingTimeInterval(-Double(index + 1) * day),
                        duration: 1800,
                        enclosure: Enclosure(url: URL(string: "https://cdn.example.com/\(name)/\(index).mp3")!, length: nil, mimeType: "audio/mpeg"),
                        summary: nil
                    )
                }
            )
            try library.apply(.updated(feed, Validators(), movedTo: nil), to: show, now: now)
            keys[name] = try library.episodes(of: show).map(\.key) // newest first
        }
        return (library, keys)
    }

    @Test func fillsTheQueueWithTheNewestFewPerShow() throws {
        let (library, keys) = try library(shows: ["a": 10, "b": 2])
        try QueueMaintainer().rebuild(library: library, now: now)
        let queued = Set(try library.queue().map(\.episodeKey))
        #expect(queued == Set(keys["a"]!.prefix(3) + keys["b"]!))
    }

    @Test func leavesOutPlayedAndUnsubscribed() throws {
        let (library, keys) = try library(shows: ["a": 2, "b": 2])
        try library.markCompleted(keys["a"]![0], at: now)
        try library.unsubscribe(try library.episode(keys["b"]![0])!.podcastKey, now: now)
        try QueueMaintainer().rebuild(library: library, now: now)
        #expect(try library.queue().map(\.episodeKey) == [keys["a"]![1]])
    }

    @Test func startedEpisodesStayEvenWhenOld() throws {
        let (library, keys) = try library(shows: ["a": 6])
        try library.savePosition(300, for: keys["a"]![5], at: now)
        try QueueMaintainer().rebuild(library: library, now: now)
        #expect(try library.queue().first?.episodeKey == keys["a"]![5])
    }

    @Test func manualPlacementsKeepTheirPlace() throws {
        let (library, keys) = try library(shows: ["a": 3, "b": 1])
        try library.setQueue([keys["a"]![2], keys["b"]![0]], newOrigin: .manual)
        try QueueMaintainer().rebuild(library: library, now: now)
        let queue = try library.queue()
        #expect(queue[0].episodeKey == keys["a"]![2])
        #expect(queue[1].episodeKey == keys["b"]![0])
        #expect(queue.prefix(2).allSatisfy { $0.origin == .manual })
        #expect(Set(queue.dropFirst(2).map(\.episodeKey)) == Set(keys["a"]!.prefix(2)))
    }

    @Test func queuedEpisodesOfALeftShowGoButManualOnesStay() throws {
        let (library, keys) = try library(shows: ["a": 2, "b": 2])
        try QueueMaintainer().rebuild(library: library, now: now)
        // b1 placed by hand at the top; b0 started.
        try library.removeFromQueue(keys["b"]![1])
        try library.setQueue([keys["b"]![1]] + (try library.queue().map(\.episodeKey)), newOrigin: .manual)
        try library.savePosition(60, for: keys["b"]![0], at: now)
        try library.unsubscribe(try library.episode(keys["b"]![0])!.podcastKey, now: now)
        try QueueMaintainer().rebuild(library: library, now: now)
        let queued = try library.queue().map(\.episodeKey)
        #expect(!queued.contains(keys["b"]![0]))
        #expect(queued.contains(keys["b"]![1]))
        #expect(Set(queued).isSuperset(of: keys["a"]!))
    }

    @Test func finishedManualEntriesLeave() throws {
        let (library, keys) = try library(shows: ["a": 3])
        try library.setQueue([keys["a"]![2]], newOrigin: .manual)
        try library.markCompleted(keys["a"]![2], at: now)
        try QueueMaintainer().rebuild(library: library, now: now)
        #expect(!(try library.queue().map(\.episodeKey)).contains(keys["a"]![2]))
    }

    @Test func skippedEpisodesStayOut() throws {
        let (library, keys) = try library(shows: ["a": 2])
        let show = try library.episode(keys["a"]![0])!.podcastKey
        try library.record(ListeningEvent(episodeKey: keys["a"]![0], podcastKey: show, kind: .skipped, at: now))
        try QueueMaintainer().rebuild(library: library, now: now)
        #expect(try library.queue().map(\.episodeKey) == [keys["a"]![1]])
    }

    @Test func entriesRememberWhyTheyAreThere() throws {
        let (library, keys) = try library(shows: ["a": 2])
        try QueueMaintainer().rebuild(library: library, now: now)
        let entry = try library.queueEntry(keys["a"]![0])
        #expect(entry?.reason == "new")
    }
}
