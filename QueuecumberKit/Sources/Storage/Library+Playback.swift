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
            try Self.writeQueue(db, episodeKeys, existing: try QueueEntry.fetchAll(db), newOrigin: newOrigin)
        }
    }

    /// Writes the queue in `order`, touching only the rows that change, so
    /// entries that only moved aren't seen by sync as removed and re-added.
    static func writeQueue(_ db: Database, _ order: [String], existing: [QueueEntry], newOrigin: QueueOrigin) throws {
        var wanted: [String] = []
        var seen = Set<String>()
        for key in order where seen.insert(key).inserted { wanted.append(key) }
        let byKey = Dictionary(existing.map { ($0.episodeKey, $0) }, uniquingKeysWith: { first, _ in first })
        for entry in existing where !seen.contains(entry.episodeKey) {
            try entry.delete(db)
        }
        for (position, key) in wanted.enumerated() {
            if var entry = byKey[key] {
                guard entry.position != position else { continue }
                entry.position = position
                try entry.update(db)
            } else {
                try QueueEntry(episodeKey: key, position: position, origin: newOrigin).insert(db)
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

// MARK: Rebuilding the queue

/// What the queue ranking needs, read in the same transaction that writes
/// the new queue.
public struct QueueInputs: Sendable {
    /// Episodes that could be in the queue: unplayed ones from subscribed
    /// shows published within the window, plus anything started or already
    /// queued.
    public var candidates: [Episode]
    public var playStates: [String: PlayState]
    public var history: [ListeningEvent]
    public var queue: [QueueEntry]
}

extension Library {
    /// Rebuilds the queue in one transaction: reads the inputs, lets `build`
    /// order them, and writes the result (keeping each entry's origin and
    /// pin). A concurrent queue change can't be overwritten by a stale read.
    public func updateQueue(
        window: TimeInterval = 90 * 86_400,
        historySince: Date,
        now: Date = Date(),
        _ build: (QueueInputs) throws -> [String]
    ) throws {
        try db.write { db in
            let queue = try QueueEntry.order(Column("position")).fetchAll(db)
            let states = Dictionary(
                try PlayState.fetchAll(db).map { ($0.episodeKey, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let started = states.values.filter { $0.completedAt == nil && $0.position > 0 }.map(\.episodeKey)
            let cutoff = now.addingTimeInterval(-window)
            let recent = try Episode.fetchAll(db, sql: """
                SELECT episode.* FROM episode
                JOIN podcast ON podcast.key = episode.podcastKey
                LEFT JOIN playState ON playState.episodeKey = episode.key
                WHERE podcast.unsubscribedAt IS NULL
                  AND playState.completedAt IS NULL
                  AND COALESCE(episode.publishedAt, episode.firstSeenAt) >= ?
                """, arguments: [cutoff])
            let extraKeys = Set(queue.map(\.episodeKey) + started).subtracting(recent.map(\.key))
            // Queued or started episodes of a show the user has left go too;
            // only ones placed by hand stay.
            let manualKeys = Set(queue.filter { $0.origin == .manual }.map(\.episodeKey))
            let leftShows = Set(try String.fetchAll(db, sql: "SELECT key FROM podcast WHERE unsubscribedAt IS NOT NULL"))
            let extra = (extraKeys.isEmpty ? [] : try Episode.fetchAll(db, keys: Array(extraKeys)))
                .filter { !leftShows.contains($0.podcastKey) || manualKeys.contains($0.key) }
            let history = try ListeningEvent.filter(Column("at") >= historySince).order(Column("at")).fetchAll(db)

            let order = try build(QueueInputs(candidates: recent + extra, playStates: states, history: history, queue: queue))

            try Self.writeQueue(db, order, existing: queue, newOrigin: .auto)
        }
    }
}
