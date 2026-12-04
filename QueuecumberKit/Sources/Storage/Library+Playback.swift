// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import GRDB

extension Library {
    // MARK: Episodes

    public func episode(_ key: String) throws -> Episode? {
        try db.read { db in try Episode.fetchOne(db, key: key) }
    }

    public func setPlaybackSpeed(_ speed: Double, for podcastKey: String) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE podcast SET playbackSpeed = ? WHERE key = ?", arguments: [speed, podcastKey])
        }
    }

    // MARK: Play state

    public func playState(_ episodeKey: String) throws -> PlayState? {
        try db.read { db in try PlayState.fetchOne(db, key: episodeKey) }
    }

    /// Saves where playback is. Doesn't change whether the episode counts as
    /// played: listening to a finished episode again leaves it finished.
    public func savePosition(_ position: TimeInterval, for episodeKey: String, at date: Date = Date()) throws {
        try db.write { db in
            try db.execute(
                sql: """
                INSERT INTO playState (episodeKey, position, lastPlayedAt) VALUES (?, ?, ?)
                ON CONFLICT(episodeKey) DO UPDATE SET position = excluded.position,
                                                      lastPlayedAt = excluded.lastPlayedAt
                """,
                arguments: [episodeKey, max(0, position), date]
            )
        }
    }

    /// Marks an episode as not played, from the start.
    public func markUnplayed(_ episodeKey: String) throws {
        try db.write { db in
            try db.execute(
                sql: "UPDATE playState SET completedAt = NULL, position = 0 WHERE episodeKey = ?",
                arguments: [episodeKey]
            )
        }
    }

    // MARK: Listening history

    public func record(_ event: ListeningEvent) throws {
        try db.write { db in try event.insert(db) }
    }

    /// Listening events since `date`, oldest first.
    public func listeningEvents(since date: Date = .distantPast) throws -> [ListeningEvent] {
        try db.read { db in
            try ListeningEvent
                .filter(Column("at") >= date)
                .order(Column("at"))
                .fetchAll(db)
        }
    }

    // MARK: Queue

    /// The queue, in order.
    public func queue() throws -> [QueueEntry] {
        try db.read { db in try QueueEntry.order(Column("position")).fetchAll(db) }
    }

    /// Replaces the whole queue with `episodeKeys` in that order, keeping
    /// each entry's origin and pin when it's already queued. New entries
    /// get `newOrigin`.
    public func setQueue(_ episodeKeys: [String], newOrigin: QueueOrigin = .auto) throws {
        try db.write { db in
            let existing = Dictionary(
                try QueueEntry.fetchAll(db).map { ($0.episodeKey, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            try QueueEntry.deleteAll(db)
            var seen = Set<String>()
            for key in episodeKeys where seen.insert(key).inserted {
                var entry = existing[key] ?? QueueEntry(episodeKey: key, position: 0, origin: newOrigin)
                entry.position = seen.count - 1
                try entry.insert(db)
            }
        }
    }

    /// Takes an episode out of the queue and closes the gap, in one
    /// transaction so a concurrent queue change isn't overwritten.
    public func removeFromQueue(_ episodeKey: String) throws {
        try db.write { db in
            guard let entry = try QueueEntry.fetchOne(db, key: episodeKey) else { return }
            try entry.delete(db)
            try db.execute(
                sql: "UPDATE queueEntry SET position = position - 1 WHERE position > ?",
                arguments: [entry.position]
            )
        }
    }
}
