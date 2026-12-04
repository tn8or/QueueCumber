// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Storage
import Testing

struct UserActionTests {
    private let now = Date(timeIntervalSince1970: 1_796_191_200)

    @Test func playNextGoesSecondAndPlayLastAtTheEnd() throws {
        let library = try Library.inMemory()
        try library.setQueue(["a", "b", "c"])
        try library.addToQueue("x", .next)
        try library.addToQueue("y", .last)
        let queue = try library.queue()
        #expect(queue.map(\.episodeKey) == ["a", "x", "b", "c", "y"])
        #expect(queue.map(\.position) == [0, 1, 2, 3, 4])
        #expect(queue.filter { $0.origin == .manual }.map(\.episodeKey) == ["x", "y"])
    }

    @Test func addingAQueuedEpisodeMovesItAndMakesItManual() throws {
        let library = try Library.inMemory()
        try library.setQueue(["a", "b", "c", "d"])
        try library.addToQueue("d", .next)
        try library.addToQueue("b", .last)
        let queue = try library.queue()
        #expect(queue.map(\.episodeKey) == ["a", "d", "c", "b"])
        #expect(queue.map(\.position) == [0, 1, 2, 3])
        #expect(queue.first { $0.episodeKey == "d" }?.origin == .manual)
    }

    @Test func playNextIntoAnEmptyQueue() throws {
        let library = try Library.inMemory()
        try library.addToQueue("x", .next)
        #expect(try library.queue().map(\.episodeKey) == ["x"])
    }

    @Test func manualDownloadsStartOverAfterAFailure() throws {
        let library = try Library.inMemory()
        try library.saveDownload(DownloadRecord(
            episodeKey: "a", state: .failed, origin: .auto, requestedAt: now, attempts: 5, failedAt: now
        ))
        try library.requestDownload("a", now: now.addingTimeInterval(60))
        let record = try #require(try library.download("a"))
        #expect(record.state == .queued)
        #expect(record.origin == .manual)
        #expect(record.attempts == 0)

        try library.saveDownload(DownloadRecord(episodeKey: "b", state: .done, localFile: "b.mp3", origin: .auto))
        try library.requestDownload("b", now: now)
        #expect(try library.download("b")?.origin == .auto)
    }

    @Test func deletingADownloadKeepsAnExpiredMarker() throws {
        let library = try Library.inMemory()
        try library.saveDownload(DownloadRecord(episodeKey: "a", state: .done, localFile: "a.mp3", bytes: 10, origin: .auto))
        #expect(try library.deleteDownload("a") == "a.mp3")
        let record = try #require(try library.download("a"))
        #expect(record.state == .expired)
        #expect(record.localFile == nil)
        #expect(try library.deleteDownload("a") == nil)
        #expect(try library.downloadStates(["a", "b"]).keys.sorted() == ["a"])
    }
}
