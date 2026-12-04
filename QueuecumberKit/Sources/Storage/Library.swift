// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Feeds
import Foundation
import GRDB

/// The on-device library: subscriptions and the episodes read from their feeds.
public final class Library: Sendable {
    let db: any DatabaseWriter

    /// Opens (and migrates) the database at `path`.
    public convenience init(path: String) throws {
        try self.init(DatabaseQueue(path: path))
    }

    /// An empty in-memory library, for tests and previews.
    public static func inMemory() throws -> Library {
        try Library(DatabaseQueue())
    }

    init(_ db: any DatabaseWriter) throws {
        self.db = db
        try Schema.migrator.migrate(db)
    }

    // MARK: Subscriptions

    /// Subscribes to a feed address. Re-subscribing to a show you left keeps
    /// its settings and history. Returns the show's key.
    @discardableResult
    public func subscribe(to address: String, now: Date = Date()) throws -> String {
        let feedURL = try FeedURL.normalise(address)
        let newKey = Keys.podcastKey(feedURL: feedURL)
        return try db.write { db in
            // A show that moved keeps its original key but stores its new
            // address, so look it up by address as well as by key.
            let existing = try Podcast.fetchOne(db, key: newKey)
                ?? Podcast.filter(Column("feedURL") == feedURL).fetchOne(db)
            if var existing {
                existing.unsubscribedAt = nil
                try existing.update(db)
                return existing.key
            } else {
                try Podcast(
                    key: newKey,
                    feedURL: feedURL,
                    title: feedURL.host() ?? feedURL.absoluteString,
                    status: .ok,
                    upgradedFromHTTP: FeedURL.wasUpgraded(address),
                    downloadPolicy: .followQueue,
                    alwaysMaxEpisodes: 3,
                    playbackSpeed: 1.0,
                    subscribedAt: now
                ).insert(db)
                return newKey
            }
        }
    }

    /// Marks a show as unsubscribed. Its downloads are cleaned up 24 h later
    /// (see ARCHITECTURE.md), so an accidental unsubscribe can be undone.
    public func unsubscribe(_ key: String, now: Date = Date()) throws {
        try db.write { db in
            guard var podcast = try Podcast.fetchOne(db, key: key) else { return }
            podcast.unsubscribedAt = now
            try podcast.update(db)
        }
    }

    public func subscriptions() throws -> [Podcast] {
        try db.read { db in
            try Podcast
                .filter(Column("unsubscribedAt") == nil)
                .order(Column("title").collating(.localizedCaseInsensitiveCompare))
                .fetchAll(db)
        }
    }

    public func podcast(_ key: String) throws -> Podcast? {
        try db.read { db in try Podcast.fetchOne(db, key: key) }
    }

    // MARK: Refresh results

    /// Stores the outcome of a successful fetch: show details, validators and
    /// new or changed episodes. Episodes keep their `firstSeenAt`.
    ///
    /// When the feed moved permanently, the stored address is updated but the
    /// key stays the same, so history and synced state remain attached.
    public func apply(_ result: FetchResult, to key: String, now: Date = Date()) throws {
        try db.write { db in
            guard var podcast = try Podcast.fetchOne(db, key: key) else { return }
            podcast.lastRefreshAt = now
            podcast.lastNetworkFailureAt = nil
            podcast.status = .ok

            guard case let .updated(feed, validators, movedTo) = result else {
                try podcast.update(db)
                return
            }
            podcast.title = feed.title
            podcast.author = feed.author
            podcast.artworkURL = feed.artworkURL
            podcast.podcastGUID = feed.podcastGUID
            podcast.etag = validators.etag
            podcast.lastModified = validators.lastModified
            if let movedTo, let newAddress = try? FeedURL.normalise(movedTo.absoluteString),
               try Podcast.filter(Column("feedURL") == newAddress && Column("key") != key).fetchCount(db) == 0 {
                // Skipped if another subscription already uses the new
                // address, so the move can't break the unique constraint.
                podcast.feedURL = newAddress
            }
            try podcast.update(db)

            for parsed in feed.episodes {
                let episodeKey = Keys.episodeKey(podcastKey: key, guid: parsed.guid)
                let firstSeen = try Episode.fetchOne(db, key: episodeKey)?.firstSeenAt ?? now
                try Episode(
                    key: episodeKey,
                    podcastKey: key,
                    guid: parsed.guid,
                    title: parsed.title,
                    publishedAt: parsed.publishedAt,
                    duration: parsed.duration,
                    enclosureURL: parsed.enclosure.url,
                    enclosureLength: parsed.enclosure.length,
                    mimeType: parsed.enclosure.mimeType,
                    isVideo: parsed.enclosure.isVideo,
                    summary: parsed.summary,
                    firstSeenAt: firstSeen,
                    artworkURL: parsed.artworkURL
                ).save(db)
            }
        }
    }

    /// Records a failed refresh. Insecure-only and broken feeds keep their
    /// episodes; the UI explains the status.
    ///
    /// A network error (offline, cancelled, timed out) says nothing about the
    /// feed, so it leaves the status and `lastRefreshAt` alone. It only
    /// records the failure, so the show is tried again after a short wait
    /// (see `RefreshSchedule`) instead of on every refresh.
    public func recordFailure(_ error: FeedFetchError, for key: String, now: Date = Date()) throws {
        try db.write { db in
            guard var podcast = try Podcast.fetchOne(db, key: key) else { return }
            switch error {
            case .network:
                podcast.lastNetworkFailureAt = now
            case .insecureOnly:
                podcast.lastRefreshAt = now
                podcast.lastNetworkFailureAt = nil
                podcast.status = .insecureOnly
            case .httpStatus, .parse:
                podcast.lastRefreshAt = now
                podcast.lastNetworkFailureAt = nil
                podcast.status = .broken
            }
            try podcast.update(db)
        }
    }

    // MARK: Episodes

    /// Episodes of one show, newest first.
    public func episodes(of key: String) throws -> [Episode] {
        try db.read { db in
            try Episode
                .filter(Column("podcastKey") == key)
                .order(Column("publishedAt").desc)
                .fetchAll(db)
        }
    }

    /// Newest episodes across all current subscriptions (the "Latest" view).
    public func latestEpisodes(limit: Int = 100) throws -> [Episode] {
        try db.read { db in
            try Episode.fetchAll(
                db,
                sql: """
                SELECT episode.* FROM episode
                JOIN podcast ON podcast.key = episode.podcastKey
                WHERE podcast.unsubscribedAt IS NULL
                ORDER BY episode.publishedAt DESC
                LIMIT ?
                """,
                arguments: [limit]
            )
        }
    }
}
