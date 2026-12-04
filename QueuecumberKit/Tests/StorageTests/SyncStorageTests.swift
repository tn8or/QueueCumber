// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Feeds
import Foundation
import Storage
import Testing

struct SyncStorageTests {
    private let now = Date(timeIntervalSince1970: 1_796_191_200)
    /// Change times from the triggers are the wall clock, so remote changes
    /// are dated around it.
    private var earlier: Date { Date().addingTimeInterval(-3600) }
    private var later: Date { Date().addingTimeInterval(3600) }

    private func sendAll(_ library: Library) throws {
        for change in try library.pendingChanges() { try library.markSent(change) }
    }

    private func pending(_ library: Library) throws -> [String] {
        try library.pendingChanges().map { "\($0.recordType.rawValue):\($0.recordID)" }
    }

    // MARK: Tracking local changes

    @Test func subscribingAndSettingsAreQueuedButRefreshDetailsAreNot() throws {
        let library = try Library.inMemory()
        let key = try library.subscribe(to: "https://example.com/feed", now: now)
        #expect(try pending(library) == ["podcast:\(key)"])
        try sendAll(library)

        try library.recordFailure(.network(-1009), for: key, now: now)
        try library.recordFailure(.httpStatus(500), for: key, now: now)
        #expect(try pending(library).isEmpty)

        try library.setPlaybackSpeed(1.5, for: key)
        #expect(try pending(library) == ["podcast:\(key)"])
        let change = try #require(try library.pendingChanges().first)
        guard case let .podcast(show) = try library.payload(for: change) else {
            Issue.record("expected a show")
            return
        }
        #expect(show.playbackSpeed == 1.5)
        #expect(show.feedURL.absoluteString == "https://example.com/feed")
    }

    @Test func playStateAndHistoryAreQueued() throws {
        let library = try Library.inMemory()
        try library.savePosition(60, for: "e1", at: now)
        let event = ListeningEvent(episodeKey: "e1", podcastKey: "p", kind: .started, at: now)
        try library.record(event)
        #expect(Set(try pending(library)) == ["playState:e1", "listeningEvent:\(event.id)"])
    }

    @Test func aChangeMadeWhileSendingIsNotLost() throws {
        let library = try Library.inMemory()
        try library.savePosition(60, for: "e1", at: now)
        let sending = try #require(try library.pendingChanges().first)
        try library.savePosition(90, for: "e1", at: now.addingTimeInterval(30))
        try library.markSent(sending)
        let still = try #require(try library.pendingChanges().first)
        #expect(still.recordID == "e1")
        #expect(still.seq > sending.seq)
    }

    @Test func queueChangesAreQueuedAsOneRecord() throws {
        let library = try Library.inMemory()
        try library.setQueue(["a", "b"])
        try library.addToQueue("m", .last)
        #expect(try pending(library) == ["sharedQueue:queue"])
        try sendAll(library)

        // Writing the same order again changes nothing.
        try library.setQueue(["a", "b", "m"])
        #expect(try pending(library).isEmpty)

        try library.setQueue(["m", "b", "a"])
        let change = try #require(try library.pendingChanges().first)
        #expect(try library.payload(for: change) == .sharedQueue([
            SyncedQueueEntry(episodeKey: "m", origin: .manual),
            SyncedQueueEntry(episodeKey: "b"),
            SyncedQueueEntry(episodeKey: "a"),
        ]))
    }

    // MARK: Applying remote changes

    @Test func remoteChangesAreAppliedAndNotSentBack() throws {
        let library = try Library.inMemory()
        let show = SyncedShow(
            key: "show-1", feedURL: URL(string: "https://example.com/feed")!, title: "Pickled Thoughts",
            subscribedAt: now, playbackSpeed: 1.25
        )
        #expect(try library.applyRemote(.podcast(show), changedAt: earlier))
        #expect(try library.applyRemote(.playState(PlayState(episodeKey: "e1", position: 300, lastPlayedAt: now)), changedAt: earlier))
        let event = ListeningEvent(episodeKey: "e1", podcastKey: "show-1", kind: .started, at: now)
        #expect(try library.applyRemote(.listeningEvent(event), changedAt: earlier))
        #expect(try library.applyRemote(.listeningEvent(event), changedAt: earlier))

        #expect(try library.subscriptions().map(\.key) == ["show-1"])
        #expect(try library.podcast("show-1")?.playbackSpeed == 1.25)
        #expect(try library.playState("e1")?.position == 300)
        #expect(try library.listeningEvents().count == 1)
        #expect(try pending(library).isEmpty)

        // Local changes are tracked again afterwards.
        try library.savePosition(310, for: "e1", at: now)
        #expect(try pending(library) == ["playState:e1"])
    }

    @Test func theLaterChangeWins() throws {
        let library = try Library.inMemory()
        try library.savePosition(60, for: "e1", at: now)

        let older = PlayState(episodeKey: "e1", position: 10, lastPlayedAt: now)
        #expect(try library.applyRemote(.playState(older), changedAt: earlier) == false)
        #expect(try library.playState("e1")?.position == 60)
        #expect(try pending(library) == ["playState:e1"])

        let newer = PlayState(episodeKey: "e1", position: 900, lastPlayedAt: now)
        #expect(try library.applyRemote(.playState(newer), changedAt: later))
        #expect(try library.playState("e1")?.position == 900)
        #expect(try pending(library).isEmpty)
    }

    @Test func remoteDeletionsYieldToLocalChanges() throws {
        let library = try Library.inMemory()
        try library.savePosition(60, for: "e1", at: now)
        #expect(try library.applyRemoteDeletion(.playState, "e1") == false)
        #expect(try library.playState("e1") != nil)

        try sendAll(library)
        #expect(try library.applyRemoteDeletion(.playState, "e1"))
        #expect(try library.playState("e1") == nil)
        #expect(try pending(library).isEmpty)
    }

    @Test func aRemoteShowDeletionUnsubscribes() throws {
        let library = try Library.inMemory()
        let key = try library.subscribe(to: "https://example.com/feed", now: now)
        try sendAll(library)
        #expect(try library.applyRemoteDeletion(.podcast, key))
        #expect(try library.subscriptions().isEmpty)
        #expect(try library.podcast(key) != nil)
    }

    @Test func aSharedQueueReplacesTheLocalOne() throws {
        let library = try Library.inMemory()
        try library.setQueue(["a", "b", "c"])
        try library.addToQueue("mine", .last)
        try sendAll(library)

        // Nothing changed here since it was sent, so the shared order wins
        // outright, including dropping "mine".
        let shared: [SyncedQueueEntry] = [.init(episodeKey: "c"), .init(episodeKey: "x", origin: .manual, pinned: true), .init(episodeKey: "a")]
        #expect(try library.applyRemote(.sharedQueue(shared), changedAt: earlier))
        let queue = try library.queue()
        #expect(queue.map(\.episodeKey) == ["c", "x", "a"])
        #expect(queue.map(\.position) == [0, 1, 2])
        #expect(queue[1].origin == .manual && queue[1].pinned)
        #expect(try pending(library).isEmpty)
    }

    @Test func aLosingLocalEditKeepsItsManualPlaces() throws {
        let library = try Library.inMemory()
        try library.setQueue(["a", "b"])
        try sendAll(library)
        try library.addToQueue("mine", .next)

        let shared: [SyncedQueueEntry] = [.init(episodeKey: "b"), .init(episodeKey: "a"), .init(episodeKey: "z")]
        #expect(try library.applyRemote(.sharedQueue(shared), changedAt: later))
        #expect(try library.queue().map(\.episodeKey) == ["b", "mine", "a", "z"])
        // The merge goes back out.
        #expect(try pending(library) == ["sharedQueue:queue"])
    }

    @Test func offeringTheQueueAsTheSharedOneLosesToAnExistingOne() throws {
        let library = try Library.inMemory()
        try library.setQueue(["a", "b"])
        try sendAll(library)
        try library.queueSharedQueueForSync()
        #expect(try pending(library) == ["sharedQueue:queue"])
        #expect(try library.applyRemote(.sharedQueue([.init(episodeKey: "z")]), changedAt: earlier))
        #expect(try library.queue().map(\.episodeKey) == ["z"])
    }

    @Test func aNewerLocalQueueWins() throws {
        let library = try Library.inMemory()
        try library.setQueue(["a", "b"])
        #expect(try library.applyRemote(.sharedQueue([.init(episodeKey: "z")]), changedAt: earlier) == false)
        #expect(try library.queue().map(\.episodeKey) == ["a", "b"])
    }

    @Test func aShowThatMovedIsMatchedByAddress() throws {
        let library = try Library.inMemory()
        let key = try library.subscribe(to: "https://example.com/feed", now: now)
        let show = SyncedShow(
            key: "other-key", feedURL: URL(string: "https://example.com/feed")!, title: "x",
            subscribedAt: now, downloadPolicy: .always
        )
        #expect(try library.applyRemote(.podcast(show), changedAt: later))
        #expect(try library.subscriptions().map(\.key) == [key])
        #expect(try library.podcast(key)?.downloadPolicy == .always)
    }

    // MARK: First sync

    @Test func queueingEverythingDatesChangesByWhenTheyHappened() throws {
        let library = try Library.inMemory()
        let key = try library.subscribe(to: "https://example.com/feed", now: now)
        try library.savePosition(60, for: "e1", at: now)
        let event = ListeningEvent(episodeKey: "e1", podcastKey: key, kind: .started, at: now)
        try library.record(event)
        try library.setQueue(["auto"])
        try library.addToQueue("m", .last)
        try sendAll(library)

        try library.queueEverythingForSync()
        let changes = try library.pendingChanges()
        #expect(Set(changes.map { "\($0.recordType.rawValue):\($0.recordID)" })
            == ["podcast:\(key)", "playState:e1", "listeningEvent:\(event.id)", "sharedQueue:queue"])
        #expect(changes.first { $0.recordType == .playState }?.changedAt == now)

        // So a newer position from another device still wins.
        let newer = PlayState(episodeKey: "e1", position: 900, lastPlayedAt: now.addingTimeInterval(60))
        #expect(try library.applyRemote(.playState(newer), changedAt: now.addingTimeInterval(60)))
    }

    @Test func bookkeepingIsStoredAndReset() throws {
        let library = try Library.inMemory()
        try library.setSystemFields(Data([1, 2]), .playState, "e1")
        try library.setSyncValue(Data([3]), for: "engine")
        #expect(try library.systemFields(.playState, "e1") == Data([1, 2]))
        #expect(try library.syncValue("engine") == Data([3]))

        try library.resetSync()
        #expect(try library.systemFields(.playState, "e1") == nil)
        #expect(try library.syncValue("engine") == nil)
    }
}
