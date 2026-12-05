// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import GRDB

/// What the iCloud sync reads and writes. The sync itself lives in the app;
/// this side keeps track of what changed and applies what came in.
extension Library {
    // MARK: Sending

    /// Records waiting to be sent, oldest change first.
    public func pendingChanges(limit: Int = 400) throws -> [SyncChange] {
        try db.read { db in
            try SyncChange.order(Column("seq")).limit(limit).fetchAll(db)
        }
    }

    /// The change waiting to be sent for one record, if any.
    public func pendingChange(_ type: SyncRecordType, _ recordID: String) throws -> SyncChange? {
        try db.read { db in try Self.pending(db, type, recordID) }
    }

    /// Calls `onChange` after every transaction that queued or sent a
    /// change, until the returned token is released. `onChange` runs on a
    /// database queue: hand the work off rather than doing it there.
    public func observeSyncChanges(_ onChange: @escaping @Sendable () -> Void) -> SyncObservation {
        let observation = DatabaseRegionObservation(tracking: Table("syncChange"))
        let cancellable = observation.start(in: db, onError: { _ in }, onChange: { _ in onChange() })
        return SyncObservation(cancellable)
    }

    /// What to send for a change: the record as it is now, or nil when it has
    /// been deleted here.
    public func payload(for change: SyncChange) throws -> SyncPayload? {
        try db.read { db in try Self.payload(db, change.recordType, change.recordID) }
    }

    /// Forgets a change once it has been sent. A change made since `change`
    /// was read has a higher `seq` and stays, so it's sent too.
    public func markSent(_ change: SyncChange) throws {
        try db.write { db in
            try db.execute(
                sql: "DELETE FROM syncChange WHERE recordType = ? AND recordID = ? AND seq = ?",
                arguments: [change.recordType, change.recordID, change.seq]
            )
        }
    }

    /// Queues everything for sending, for the first sync or after the iCloud
    /// account changed. Each change is dated by when it actually happened
    /// where that's known, so newer data already in iCloud still wins.
    public func queueEverythingForSync() throws {
        try db.write { db in
            let origin = Date(timeIntervalSince1970: 0)
            for show in try Podcast.fetchAll(db) {
                try Self.note(db, .podcast, show.key, at: max(show.subscribedAt, show.unsubscribedAt ?? origin))
            }
            for state in try PlayState.fetchAll(db) {
                try Self.note(db, .playState, state.episodeKey, at: state.lastPlayedAt ?? state.completedAt ?? origin)
            }
            for row in try Row.fetchAll(db, sql: "SELECT id, at FROM listeningEvent") {
                try Self.note(db, .listeningEvent, row["id"], at: row["at"])
            }
            if try QueueEntry.fetchCount(db) > 0 {
                try Self.note(db, .sharedQueue, SyncRecordType.sharedQueueID, at: origin)
            }
        }
    }

    /// Queues the queue for sending as the shared one, dated long ago so a
    /// shared queue already in iCloud wins over it.
    public func queueSharedQueueForSync() throws {
        try db.write { db in
            try Self.note(db, .sharedQueue, SyncRecordType.sharedQueueID, at: Date(timeIntervalSince1970: 0))
        }
    }

    // MARK: Receiving

    /// Applies a record from another device. Returns false when this device
    /// has a later change to the same record still waiting to be sent; that
    /// one wins and goes out instead.
    @discardableResult
    public func applyRemote(_ payload: SyncPayload, changedAt: Date) throws -> Bool {
        try db.write { db in
            let pending = try Self.pending(db, payload.recordType, payload.recordID)
            if let pending, pending.changedAt > changedAt {
                return false
            }
            var mergedLocalEdits = false
            try Self.asRemote(db) {
                switch payload {
                case let .podcast(show): try Self.apply(db, show)
                case let .playState(state): try state.save(db)
                case let .listeningEvent(event): try event.insert(db, onConflict: .ignore)
                case let .sharedQueue(entries):
                    mergedLocalEdits = try Self.apply(db, entries, keepingLocalManual: pending != nil)
                }
            }
            if mergedLocalEdits {
                // The merged queue differs from what came in, so it goes back out.
                try Self.note(db, .sharedQueue, SyncRecordType.sharedQueueID, at: Date())
            } else {
                try Self.forget(db, payload.recordType, payload.recordID)
            }
            return true
        }
    }

    /// Applies a deletion from another device. A change here that's still
    /// waiting to be sent wins, and puts the record back.
    @discardableResult
    public func applyRemoteDeletion(_ type: SyncRecordType, _ recordID: String) throws -> Bool {
        try db.write { db in
            if try Self.pending(db, type, recordID) != nil { return false }
            try Self.asRemote(db) {
                switch type {
                case .podcast:
                    // Shows are never deleted, only left; do the same here so
                    // the downloads are cleaned up by the usual rules.
                    try db.execute(
                        sql: "UPDATE podcast SET unsubscribedAt = COALESCE(unsubscribedAt, ?) WHERE key = ?",
                        arguments: [Date(), recordID]
                    )
                case .playState:
                    _ = try PlayState.deleteOne(db, key: recordID)
                case .listeningEvent:
                    _ = try ListeningEvent.deleteOne(db, key: recordID)
                case .sharedQueue:
                    // Another device stopped sharing; this one keeps its queue.
                    break
                }
            }
            try db.execute(
                sql: "DELETE FROM syncRecord WHERE recordType = ? AND recordID = ?",
                arguments: [type, recordID]
            )
            return true
        }
    }

    // MARK: Sync bookkeeping

    /// CloudKit's saved fields for a record (its change tag).
    public func systemFields(_ type: SyncRecordType, _ recordID: String) throws -> Data? {
        try db.read { db in
            try Data.fetchOne(
                db,
                sql: "SELECT systemFields FROM syncRecord WHERE recordType = ? AND recordID = ?",
                arguments: [type, recordID]
            )
        }
    }

    public func setSystemFields(_ data: Data?, _ type: SyncRecordType, _ recordID: String) throws {
        try db.write { db in
            if let data {
                try db.execute(
                    sql: """
                    INSERT INTO syncRecord (recordType, recordID, systemFields) VALUES (?, ?, ?)
                    ON CONFLICT (recordType, recordID) DO UPDATE SET systemFields = excluded.systemFields
                    """,
                    arguments: [type, recordID, data]
                )
            } else {
                try db.execute(
                    sql: "DELETE FROM syncRecord WHERE recordType = ? AND recordID = ?",
                    arguments: [type, recordID]
                )
            }
        }
    }

    /// A value the sync engine keeps between launches.
    public func syncValue(_ key: String) throws -> Data? {
        try db.read { db in
            try Data.fetchOne(db, sql: "SELECT value FROM syncState WHERE key = ?", arguments: [key])
        }
    }

    public func setSyncValue(_ value: Data?, for key: String) throws {
        try db.write { db in
            if let value {
                try db.execute(
                    sql: "INSERT INTO syncState (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value",
                    arguments: [key, value]
                )
            } else {
                try db.execute(sql: "DELETE FROM syncState WHERE key = ?", arguments: [key])
            }
        }
    }

    /// Forgets everything iCloud told this device, for when the iCloud
    /// account changes or its data was deleted. What's on the device stays,
    /// and is queued to be sent again.
    public func resetSync() throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM syncRecord")
            try db.execute(sql: "DELETE FROM syncState")
        }
        try queueEverythingForSync()
    }
}

// MARK: Helpers

extension Library {
    static func pending(_ db: Database, _ type: SyncRecordType, _ recordID: String) throws -> SyncChange? {
        try SyncChange.fetchOne(db, key: ["recordType": type.rawValue, "recordID": recordID])
    }

    static func forget(_ db: Database, _ type: SyncRecordType, _ recordID: String) throws {
        try db.execute(
            sql: "DELETE FROM syncChange WHERE recordType = ? AND recordID = ?",
            arguments: [type, recordID]
        )
    }

    /// Queues a record for sending, keeping the later date if it's already queued.
    static func note(_ db: Database, _ type: SyncRecordType, _ recordID: String, at date: Date) throws {
        try db.execute(sql: "UPDATE syncControl SET changeCounter = changeCounter + 1")
        try db.execute(
            sql: """
            INSERT INTO syncChange (recordType, recordID, seq, changedAt)
            VALUES (?, ?, (SELECT changeCounter FROM syncControl), ?)
            ON CONFLICT (recordType, recordID) DO UPDATE SET seq = excluded.seq,
                changedAt = MAX(syncChange.changedAt, excluded.changedAt)
            """,
            arguments: [type, recordID, date]
        )
    }

    /// Runs `body` with change tracking off, so what came from iCloud isn't
    /// sent straight back.
    static func asRemote(_ db: Database, _ body: () throws -> Void) throws {
        try db.execute(sql: "UPDATE syncControl SET applyingRemote = 1")
        try body()
        try db.execute(sql: "UPDATE syncControl SET applyingRemote = 0")
    }

    static func payload(_ db: Database, _ type: SyncRecordType, _ recordID: String) throws -> SyncPayload? {
        switch type {
        case .podcast:
            return try Podcast.fetchOne(db, key: recordID).map { .podcast(SyncedShow($0)) }
        case .playState:
            return try PlayState.fetchOne(db, key: recordID).map { .playState($0) }
        case .listeningEvent:
            return try ListeningEvent.fetchOne(db, key: recordID).map { .listeningEvent($0) }
        case .sharedQueue:
            let entries = try QueueEntry.order(Column("position")).fetchAll(db)
            return .sharedQueue(entries.map { SyncedQueueEntry(episodeKey: $0.episodeKey, origin: $0.origin, pinned: $0.pinned) })
        }
    }

    static func apply(_ db: Database, _ show: SyncedShow) throws {
        // A show this device knows under another key (it moved before this
        // device subscribed) is matched by its address instead.
        let existing = try Podcast.fetchOne(db, key: show.key)
            ?? Podcast.filter(Column("feedURL") == show.feedURL).fetchOne(db)
        guard var podcast = existing else {
            try Podcast(
                key: show.key,
                feedURL: show.feedURL,
                title: show.title,
                downloadPolicy: show.downloadPolicy,
                alwaysMaxEpisodes: show.alwaysMaxEpisodes,
                playbackSpeed: show.playbackSpeed,
                subscribedAt: show.subscribedAt,
                unsubscribedAt: show.unsubscribedAt
            ).insert(db)
            return
        }
        if podcast.feedURL != show.feedURL,
           try Podcast.filter(Column("feedURL") == show.feedURL && Column("key") != podcast.key).fetchCount(db) == 0 {
            podcast.feedURL = show.feedURL
        }
        podcast.subscribedAt = show.subscribedAt
        podcast.unsubscribedAt = show.unsubscribedAt
        podcast.downloadPolicy = show.downloadPolicy
        podcast.alwaysMaxEpisodes = show.alwaysMaxEpisodes
        podcast.playbackSpeed = show.playbackSpeed
        try podcast.update(db)
    }

    /// Replaces the queue with the shared one. When this device edited its
    /// queue since it last sent it (and lost, being older), its places
    /// picked by hand that the shared queue lacks are kept, so a manual
    /// change is never silently dropped. Returns whether any were kept.
    static func apply(_ db: Database, _ shared: [SyncedQueueEntry], keepingLocalManual: Bool) throws -> Bool {
        let local = try QueueEntry.order(Column("position")).fetchAll(db)
        var order: [SyncedQueueEntry] = []
        var seen = Set<String>()
        for entry in shared where seen.insert(entry.episodeKey).inserted { order.append(entry) }

        var kept = false
        if keepingLocalManual {
            for entry in local where entry.origin == .manual && !seen.contains(entry.episodeKey) {
                order.insert(
                    SyncedQueueEntry(episodeKey: entry.episodeKey, origin: .manual, pinned: entry.pinned),
                    at: min(entry.position, order.count)
                )
                seen.insert(entry.episodeKey)
                kept = true
            }
        }

        let byKey = Dictionary(local.map { ($0.episodeKey, $0) }, uniquingKeysWith: { first, _ in first })
        for entry in local where !seen.contains(entry.episodeKey) {
            try entry.delete(db)
        }
        for (position, synced) in order.enumerated() {
            // The reason is device-local: keep this device's, if it had one.
            let entry = QueueEntry(
                episodeKey: synced.episodeKey, position: position, origin: synced.origin, pinned: synced.pinned,
                reason: byKey[synced.episodeKey]?.reason
            )
            if let existing = byKey[synced.episodeKey] {
                if existing != entry { try entry.update(db) }
            } else {
                try entry.insert(db)
            }
        }
        return kept
    }
}

/// Keeps an observation of pending changes running until released.
public final class SyncObservation: @unchecked Sendable {
    private let cancellable: AnyDatabaseCancellable

    init(_ cancellable: AnyDatabaseCancellable) {
        self.cancellable = cancellable
    }

    public func cancel() {
        cancellable.cancel()
    }
}
