// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A podcast feed as read from RSS, before it is stored.
public struct ParsedFeed: Equatable, Sendable {
    public var title: String
    public var author: String?
    public var artworkURL: URL?
    /// The Podcasting 2.0 `<podcast:guid>`, if the feed has one.
    public var podcastGUID: String?
    public var episodes: [ParsedEpisode]

    public init(title: String, author: String?, artworkURL: URL?, podcastGUID: String?, episodes: [ParsedEpisode]) {
        self.title = title
        self.author = author
        self.artworkURL = artworkURL
        self.podcastGUID = podcastGUID
        self.episodes = episodes
    }
}

public struct ParsedEpisode: Equatable, Sendable {
    /// The item's `<guid>`, or the enclosure URL when the feed has none.
    public var guid: String
    public var title: String
    public var publishedAt: Date?
    /// Length in seconds, from `<itunes:duration>`.
    public var duration: TimeInterval?
    public var enclosure: Enclosure
    public var summary: String?
    /// The episode's own `<itunes:image>`, when it has one.
    public var artworkURL: URL?

    public init(
        guid: String,
        title: String,
        publishedAt: Date?,
        duration: TimeInterval?,
        enclosure: Enclosure,
        summary: String?,
        artworkURL: URL? = nil
    ) {
        self.guid = guid
        self.title = title
        self.publishedAt = publishedAt
        self.duration = duration
        self.enclosure = enclosure
        self.summary = summary
        self.artworkURL = artworkURL
    }
}

public struct Enclosure: Equatable, Sendable {
    public var url: URL
    public var length: Int64?
    public var mimeType: String?

    public init(url: URL, length: Int64?, mimeType: String?) {
        self.url = url
        self.length = length
        self.mimeType = mimeType
    }

    /// True for video enclosures, which the player shows with a video view.
    public var isVideo: Bool {
        mimeType?.lowercased().hasPrefix("video/") ?? false
    }
}
