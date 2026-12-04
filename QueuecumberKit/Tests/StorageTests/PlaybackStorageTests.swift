// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Storage
import Testing

struct PlaybackStorageTests {
    private let now = Date(timeIntervalSince1970: 1_796_191_200)

    @Test func savesAndReadsPosition() throws {
        let library = try Library.inMemory()
        try library.savePosition(123, for: "e1", at: now)
        #expect(try library.playState("e1") == PlayState(episodeKey: "e1", position: 123, lastPlayedAt: now))
        try library.savePosition(-5, for: "e1", at: now)
        #expect(try library.playState("e1")?.position == 0)
    }

    @Test func savingPositionKeepsAFinishedEpisodeFinished() throws {
        let library = try Library.inMemory()
        try library.markCompleted("e1", at: now)
        try library.savePosition(60, for: "e1", at: now.addingTimeInterval(10))
        let state = try #require(try library.playState("e1"))
        #expect(state.completedAt == now)
        #expect(state.position == 60)
    }

    @Test func completingResetsPositionAndUnplayedClearsIt() throws {
        let library = try Library.inMemory()
        try library.savePosition(1500, for: "e1", at: now)
        try library.markCompleted("e1", at: now)
        #expect(try library.playState("e1")?.position == 0)
        try library.markUnplayed("e1")
        #expect(try library.playState("e1")?.completedAt == nil)
    }

    @Test func recordsListeningEventsInOrder() throws {
        let library = try Library.inMemory()
        try library.record(ListeningEvent(episodeKey: "e2", podcastKey: "p", kind: .finished, at: now))
        try library.record(ListeningEvent(episodeKey: "e1", podcastKey: "p", kind: .started, at: now.addingTimeInterval(-60), position: 0))
        let events = try library.listeningEvents()
        #expect(events.map(\.kind) == [.started, .finished])
        #expect(try library.listeningEvents(since: now).map(\.episodeKey) == ["e2"])
    }

    @Test func setQueueKeepsOriginAndPin() throws {
        let library = try Library.inMemory()
        try library.setQueue(["a", "b"], newOrigin: .manual)
        try library.setQueue(["c", "b", "a", "c"])
        let queue = try library.queue()
        #expect(queue.map(\.episodeKey) == ["c", "b", "a"])
        #expect(queue.map(\.position) == [0, 1, 2])
        #expect(queue.map(\.origin) == [.auto, .manual, .manual])
    }

    @Test func removeFromQueueClosesTheGap() throws {
        let library = try Library.inMemory()
        try library.setQueue(["a", "b", "c"])
        try library.removeFromQueue("b")
        #expect(try library.queue().map(\.episodeKey) == ["a", "c"])
        #expect(try library.queue().map(\.position) == [0, 1])
    }

    @Test func removeFromQueueKeepsOtherEntriesOriginAndIgnoresUnknownKeys() throws {
        let library = try Library.inMemory()
        try library.setQueue(["a", "b"], newOrigin: .manual)
        try library.setQueue(["a", "b", "c"])
        try library.removeFromQueue("a")
        try library.removeFromQueue("zzz")
        let queue = try library.queue()
        #expect(queue.map(\.episodeKey) == ["b", "c"])
        #expect(queue.map(\.origin) == [.manual, .auto])
    }
}
