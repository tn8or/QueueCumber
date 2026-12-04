// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import GRDB

/// The kinds of record that sync between devices.
public enum SyncRecordType: String, CaseIterable, Codable, Sendable {
    case podcast
    case playState
    case listeningEvent
    /// The queue of devices set to share it, as one record.
    case sharedQueue

    /// The record ID of the shared queue; there is only one.
    public static let sharedQueueID = "queue"
}

/// A record waiting to be sent to iCloud.
public struct SyncChange: Codable, Equatable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "syncChange"

    public var recordType: SyncRecordType
    public var recordID: String
    /// Grows with every change; see `Library.markSent(_:)`.
    public var seq: Int64
    /// When the change was made. The later change wins a conflict.
    public var changedAt: Date

    public init(recordType: SyncRecordType, recordID: String, seq: Int64, changedAt: Date) {
        self.recordType = recordType
        self.recordID = recordID
        self.seq = seq
        self.changedAt = changedAt
    }
}

extension SyncRecordType: DatabaseValueConvertible {}

/// The part of a show that syncs: the subscription and the settings the user
/// picked. Everything read from the feed is fetched by each device itself;
/// the title only fills the gap until it has.
public struct SyncedShow: Codable, Equatable, Sendable {
    public var key: String
    public var feedURL: URL
    public var title: String
    public var subscribedAt: Date
    public var unsubscribedAt: Date?
    public var downloadPolicy: DownloadPolicy
    public var alwaysMaxEpisodes: Int
    public var playbackSpeed: Double

    /// Columns whose change is sent to the other devices.
    static let trackedColumns = [
        "feedURL", "subscribedAt", "unsubscribedAt", "downloadPolicy", "alwaysMaxEpisodes", "playbackSpeed",
    ]

    public init(
        key: String,
        feedURL: URL,
        title: String,
        subscribedAt: Date,
        unsubscribedAt: Date? = nil,
        downloadPolicy: DownloadPolicy = .followQueue,
        alwaysMaxEpisodes: Int = 3,
        playbackSpeed: Double = 1.0
    ) {
        self.key = key
        self.feedURL = feedURL
        self.title = title
        self.subscribedAt = subscribedAt
        self.unsubscribedAt = unsubscribedAt
        self.downloadPolicy = downloadPolicy
        self.alwaysMaxEpisodes = alwaysMaxEpisodes
        self.playbackSpeed = playbackSpeed
    }

    init(_ podcast: Podcast) {
        self.init(
            key: podcast.key,
            feedURL: podcast.feedURL,
            title: podcast.title,
            subscribedAt: podcast.subscribedAt,
            unsubscribedAt: podcast.unsubscribedAt,
            downloadPolicy: podcast.downloadPolicy,
            alwaysMaxEpisodes: podcast.alwaysMaxEpisodes,
            playbackSpeed: podcast.playbackSpeed
        )
    }
}

/// One place in the shared queue; the order of the list is the order of
/// the queue.
public struct SyncedQueueEntry: Codable, Equatable, Sendable {
    public var episodeKey: String
    public var origin: QueueOrigin
    public var pinned: Bool

    public init(episodeKey: String, origin: QueueOrigin = .auto, pinned: Bool = false) {
        self.episodeKey = episodeKey
        self.origin = origin
        self.pinned = pinned
    }
}

/// The contents of one synced record.
public enum SyncPayload: Equatable, Sendable {
    case podcast(SyncedShow)
    case playState(PlayState)
    case listeningEvent(ListeningEvent)
    case sharedQueue([SyncedQueueEntry])

    public var recordType: SyncRecordType {
        switch self {
        case .podcast: .podcast
        case .playState: .playState
        case .listeningEvent: .listeningEvent
        case .sharedQueue: .sharedQueue
        }
    }

    public var recordID: String {
        switch self {
        case let .podcast(show): show.key
        case let .playState(state): state.episodeKey
        case let .listeningEvent(event): event.id
        case .sharedQueue: SyncRecordType.sharedQueueID
        }
    }
}
