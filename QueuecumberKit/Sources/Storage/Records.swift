// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import GRDB

/// Whether the last refresh of a show worked.
public enum FeedStatus: String, Codable, Sendable, DatabaseValueConvertible {
    case ok
    /// Only reachable over http://, which Queuecumber refuses. Shown as "Not available securely".
    case insecureOnly
    /// The server answered with an error, or the address isn't a feed.
    case broken
}

public enum DownloadPolicy: String, Codable, Sendable, DatabaseValueConvertible {
    case followQueue
    case always
    case never
}

public struct Podcast: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "podcast"

    public var key: String
    public var feedURL: URL
    public var title: String
    public var author: String?
    public var artworkURL: URL?
    public var podcastGUID: String?
    public var etag: String?
    public var lastModified: String?
    public var lastRefreshAt: Date?
    public var status: FeedStatus
    public var upgradedFromHTTP: Bool
    public var downloadPolicy: DownloadPolicy
    public var alwaysMaxEpisodes: Int
    public var playbackSpeed: Double
    public var subscribedAt: Date
    public var unsubscribedAt: Date?
    /// When the last refresh failed with a network error (offline, timeout,
    /// unreachable host). Cleared by the next answer from the feed's host.
    public var lastNetworkFailureAt: Date?

    public init(
        key: String,
        feedURL: URL,
        title: String,
        author: String? = nil,
        artworkURL: URL? = nil,
        podcastGUID: String? = nil,
        etag: String? = nil,
        lastModified: String? = nil,
        lastRefreshAt: Date? = nil,
        status: FeedStatus = .ok,
        upgradedFromHTTP: Bool = false,
        downloadPolicy: DownloadPolicy = .followQueue,
        alwaysMaxEpisodes: Int = 3,
        playbackSpeed: Double = 1.0,
        subscribedAt: Date,
        unsubscribedAt: Date? = nil,
        lastNetworkFailureAt: Date? = nil
    ) {
        self.key = key
        self.feedURL = feedURL
        self.title = title
        self.author = author
        self.artworkURL = artworkURL
        self.podcastGUID = podcastGUID
        self.etag = etag
        self.lastModified = lastModified
        self.lastRefreshAt = lastRefreshAt
        self.status = status
        self.upgradedFromHTTP = upgradedFromHTTP
        self.downloadPolicy = downloadPolicy
        self.alwaysMaxEpisodes = alwaysMaxEpisodes
        self.playbackSpeed = playbackSpeed
        self.subscribedAt = subscribedAt
        self.unsubscribedAt = unsubscribedAt
        self.lastNetworkFailureAt = lastNetworkFailureAt
    }
}

public struct Episode: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "episode"

    public var key: String
    public var podcastKey: String
    public var guid: String
    public var title: String
    public var publishedAt: Date?
    public var duration: TimeInterval?
    public var enclosureURL: URL
    public var enclosureLength: Int64?
    public var mimeType: String?
    public var isVideo: Bool
    public var summary: String?
    public var firstSeenAt: Date
    /// The episode's own artwork; the show's is used when this is nil.
    public var artworkURL: URL?

    public init(
        key: String,
        podcastKey: String,
        guid: String,
        title: String,
        publishedAt: Date? = nil,
        duration: TimeInterval? = nil,
        enclosureURL: URL,
        enclosureLength: Int64? = nil,
        mimeType: String? = nil,
        isVideo: Bool = false,
        summary: String? = nil,
        firstSeenAt: Date,
        artworkURL: URL? = nil
    ) {
        self.key = key
        self.podcastKey = podcastKey
        self.guid = guid
        self.title = title
        self.publishedAt = publishedAt
        self.duration = duration
        self.enclosureURL = enclosureURL
        self.enclosureLength = enclosureLength
        self.mimeType = mimeType
        self.isVideo = isVideo
        self.summary = summary
        self.firstSeenAt = firstSeenAt
        self.artworkURL = artworkURL
    }
}



/// Why an episode was downloaded. Decides which cleanup rules apply
/// (see "Downloads" in ARCHITECTURE.md).
public enum DownloadOrigin: String, Codable, Sendable, DatabaseValueConvertible {
    /// Part of the top of the queue.
    case auto
    /// From a show set to "Always download".
    case always
    /// Downloaded by the user.
    case manual
}

public enum DownloadState: String, Codable, Sendable, DatabaseValueConvertible {
    case queued
    case downloading
    case done
    case failed
    /// Removed by the "Keep manual downloads for X days" rule. The record
    /// stays, without a file, so the episode isn't downloaded straight back.
    case expired
}

public struct DownloadRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "download"

    public var episodeKey: String
    public var state: DownloadState
    /// File name inside the app's downloads folder, once finished.
    public var localFile: String?
    public var bytes: Int64?
    public var origin: DownloadOrigin
    /// When the download finished.
    public var finishedAt: Date?
    /// When the episode stopped being wanted; drives the 24 h cleanup.
    public var unwantedSince: Date?
    /// When the download was asked for. An episode played before this is
    /// being downloaded again, so the "played" cleanup doesn't apply yet.
    public var requestedAt: Date?
    /// Failed attempts so far. The executor increments it and sets
    /// `failedAt` when a download fails; a manual retry resets it.
    public var attempts: Int
    public var failedAt: Date?

    public init(
        episodeKey: String,
        state: DownloadState,
        localFile: String? = nil,
        bytes: Int64? = nil,
        origin: DownloadOrigin,
        finishedAt: Date? = nil,
        unwantedSince: Date? = nil,
        requestedAt: Date? = nil,
        attempts: Int = 0,
        failedAt: Date? = nil
    ) {
        self.episodeKey = episodeKey
        self.state = state
        self.localFile = localFile
        self.bytes = bytes
        self.origin = origin
        self.finishedAt = finishedAt
        self.unwantedSince = unwantedSince
        self.requestedAt = requestedAt
        self.attempts = attempts
        self.failedAt = failedAt
    }
}

// MARK: Playback

/// Where an episode was left, and whether it was played to the end.
public struct PlayState: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "playState"

    public var episodeKey: String
    /// Seconds into the episode.
    public var position: TimeInterval
    public var completedAt: Date?
    public var lastPlayedAt: Date?

    public init(episodeKey: String, position: TimeInterval = 0, completedAt: Date? = nil, lastPlayedAt: Date? = nil) {
        self.episodeKey = episodeKey
        self.position = position
        self.completedAt = completedAt
        self.lastPlayedAt = lastPlayedAt
    }
}

/// What the user did with an episode; the queue ranking learns from these.
public enum ListeningEventKind: String, Codable, Sendable, DatabaseValueConvertible {
    case started, finished, skipped, abandoned, removedFromQueue, movedUp, movedDown
    /// "Skip this episode": out of the queue, held against the show only a
    /// little (see "Queue ranking v1" in ARCHITECTURE.md).
    case dismissed
    /// Left unfinished for another episode. It stays in the queue; neutral.
    case switched
}

/// Where in the app the user did what an event records.
public enum ListeningSource: String, Codable, Sendable, DatabaseValueConvertible {
    case upNext, latest, show, player, carPlay
    /// Headphones, the lock screen, Control Center or the car's own buttons.
    case remote
    /// Playback moved on by itself (an episode ended, autoplay).
    case automatic
    case other
}

/// Where the sound went when the event happened.
public enum AudioRoute: String, Codable, Sendable, DatabaseValueConvertible {
    case speaker, headphones, bluetooth, carPlay, airPlay, other
}

/// What kind of device recorded an event.
public enum DeviceKind: String, Codable, Sendable, DatabaseValueConvertible {
    case phone, pad, tv, mac, vision, other
}

/// One entry in the append-only listening history.
///
/// Everything after `position` is context for later on-device learning
/// (time of day, where, how far into the episode). It's optional: older
/// events, and events from older versions of the app, don't have it.
public struct ListeningEvent: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "listeningEvent"

    public var id: String
    public var episodeKey: String
    public var podcastKey: String
    public var kind: ListeningEventKind
    public var at: Date
    /// Seconds into the episode.
    public var position: TimeInterval?
    /// The episode's length, so `position` can be read as a share of it.
    public var duration: TimeInterval?
    public var source: ListeningSource?
    /// Zero-based place in Up Next at the time, if it was queued.
    public var queuePosition: Int?
    /// Why it was there: a `QueueReason` raw value (`explore` for the
    /// exploration slot).
    public var queueReason: String?
    /// Playback speed at the time.
    public var speed: Double?
    public var route: AudioRoute?
    public var device: DeviceKind?
    /// The device's time zone identifier, so `at` can be read as local time.
    public var timeZone: String?

    public init(
        id: String = UUID().uuidString,
        episodeKey: String,
        podcastKey: String,
        kind: ListeningEventKind,
        at: Date,
        position: TimeInterval? = nil,
        duration: TimeInterval? = nil,
        source: ListeningSource? = nil,
        queuePosition: Int? = nil,
        queueReason: String? = nil,
        speed: Double? = nil,
        route: AudioRoute? = nil,
        device: DeviceKind? = nil,
        timeZone: String? = nil
    ) {
        self.id = id
        self.episodeKey = episodeKey
        self.podcastKey = podcastKey
        self.kind = kind
        self.at = at
        self.position = position
        self.duration = duration
        self.source = source
        self.queuePosition = queuePosition
        self.queueReason = queueReason
        self.speed = speed
        self.route = route
        self.device = device
        self.timeZone = timeZone
    }

    /// How far into the episode, from 0 to 1, when both are known.
    public var fractionHeard: Double? {
        guard let position, let duration, duration > 0 else { return nil }
        return min(1, max(0, position / duration))
    }
}

/// How an episode got into the queue.
public enum QueueOrigin: String, Codable, Sendable, DatabaseValueConvertible {
    /// Put there by the ranking.
    case auto
    /// Put there, or moved, by the user; the ranking never moves it.
    case manual
}

/// One place in the queue.
public struct QueueEntry: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "queueEntry"

    public var episodeKey: String
    public var position: Int
    public var origin: QueueOrigin
    public var pinned: Bool
    /// Why the ranking put it here: a `QueueReason` raw value. Device-local,
    /// not synced; recorded with listening events.
    public var reason: String?

    public init(episodeKey: String, position: Int, origin: QueueOrigin = .auto, pinned: Bool = false, reason: String? = nil) {
        self.episodeKey = episodeKey
        self.position = position
        self.origin = origin
        self.pinned = pinned
        self.reason = reason
    }
}
