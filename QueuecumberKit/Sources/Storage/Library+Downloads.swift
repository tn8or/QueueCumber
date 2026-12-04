// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import GRDB

/// What the download rules read and write, inside one database transaction.
/// Get one from `Library.downloadTransaction(_:)`.
public struct DownloadTransaction {
    let db: Database

    /// Every show, including ones the user has unsubscribed from (their
    /// downloads still need cleaning up).
    public func allPodcasts() throws -> [Podcast] {
        try Podcast.fetchAll(db)
    }

    public func episodes(keys: some Collection<String>) throws -> [Episode] {
        guard !keys.isEmpty else { return [] }
        return try Episode.fetchAll(db, keys: Array(keys))
    }

    /// Episodes of one show, newest first.
    public func episodes(of podcastKey: String) throws -> [Episode] {
        try Episode
            .filter(Column("podcastKey") == podcastKey)
            .order(Column("publishedAt").desc)
            .fetchAll(db)
    }

    /// When each played episode was finished, by episode key.
    public func completedEpisodes() throws -> [String: Date] {
        let rows = try Row.fetchAll(db, sql: "SELECT episodeKey, completedAt FROM playState WHERE completedAt IS NOT NULL")
        var result: [String: Date] = [:]
        for row in rows {
            if let date: Date = row["completedAt"] { result[row["episodeKey"]] = date }
        }
        return result
    }

    public func downloads() throws -> [DownloadRecord] {
        try DownloadRecord.fetchAll(db)
    }

    public func saveDownload(_ record: DownloadRecord) throws {
        try record.save(db)
    }

    /// Applies the bookkeeping part of a cleanup decision: starts or clears
    /// the 24 h clock, marks expired downloads and forgets removed ones.
    /// Deleting the files themselves is up to the caller.
    public func updateDownloads(
        markUnwanted: [String: Date],
        clearUnwanted: some Collection<String>,
        expire: some Collection<String>,
        remove: some Collection<String>
    ) throws {
        for key in expire {
            try db.execute(
                sql: "UPDATE download SET state = ?, localFile = NULL, bytes = NULL, unwantedSince = NULL WHERE episodeKey = ?",
                arguments: [DownloadState.expired, key]
            )
        }
        for (key, since) in markUnwanted {
            try db.execute(sql: "UPDATE download SET unwantedSince = ? WHERE episodeKey = ?", arguments: [since, key])
        }
        for key in clearUnwanted {
            try db.execute(sql: "UPDATE download SET unwantedSince = NULL WHERE episodeKey = ?", arguments: [key])
        }
        if !remove.isEmpty {
            _ = try DownloadRecord.deleteAll(db, keys: Array(remove))
        }
    }
}

extension Library {
    /// Runs `body` in one write transaction, so reading the state, deciding
    /// and recording the decision can't interleave with another run.
    public func downloadTransaction<T>(_ body: (DownloadTransaction) throws -> T) throws -> T {
        try db.write { db in try body(DownloadTransaction(db: db)) }
    }

    public func allPodcasts() throws -> [Podcast] {
        try db.read { db in try DownloadTransaction(db: db).allPodcasts() }
    }

    public func episodes(keys: some Collection<String>) throws -> [Episode] {
        try db.read { db in try DownloadTransaction(db: db).episodes(keys: keys) }
    }

    // MARK: Play state

    /// Marks an episode as played to the end. The position goes back to the
    /// start, so playing it again begins from the top.
    public func markCompleted(_ episodeKey: String, at date: Date = Date()) throws {
        try db.write { db in
            try db.execute(
                sql: """
                INSERT INTO playState (episodeKey, position, completedAt, lastPlayedAt)
                VALUES (?, 0, ?, ?)
                ON CONFLICT(episodeKey) DO UPDATE SET completedAt = excluded.completedAt,
                                                      position = 0,
                                                      lastPlayedAt = excluded.lastPlayedAt
                """,
                arguments: [episodeKey, date, date]
            )
        }
    }

    public func completedEpisodes() throws -> [String: Date] {
        try db.read { db in try DownloadTransaction(db: db).completedEpisodes() }
    }

    // MARK: Downloads

    public func downloads() throws -> [DownloadRecord] {
        try db.read { db in try DownloadTransaction(db: db).downloads() }
    }

    public func download(_ episodeKey: String) throws -> DownloadRecord? {
        try db.read { db in try DownloadRecord.fetchOne(db, key: episodeKey) }
    }

    public func saveDownload(_ record: DownloadRecord) throws {
        try db.write { db in try DownloadTransaction(db: db).saveDownload(record) }
    }

    public func updateDownloads(
        markUnwanted: [String: Date],
        clearUnwanted: some Collection<String>,
        expire: some Collection<String>,
        remove: some Collection<String>
    ) throws {
        try db.write { db in
            try DownloadTransaction(db: db).updateDownloads(
                markUnwanted: markUnwanted, clearUnwanted: clearUnwanted, expire: expire, remove: remove
            )
        }
    }
}

// MARK: Per-show download settings

extension Library {
    /// Sets a show's download policy, and for "Always download" how many of
    /// its newest unplayed episodes to keep.
    public func setDownloadPolicy(_ policy: DownloadPolicy, maxEpisodes: Int? = nil, for key: String) throws {
        try db.write { db in
            guard var podcast = try Podcast.fetchOne(db, key: key) else { return }
            podcast.downloadPolicy = policy
            if let maxEpisodes { podcast.alwaysMaxEpisodes = max(1, maxEpisodes) }
            try podcast.update(db)
        }
    }
}
