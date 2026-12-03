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
}
