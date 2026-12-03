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
}

public struct Enclosure: Equatable, Sendable {
    public var url: URL
    public var length: Int64?
    public var mimeType: String?

    /// True for video enclosures, which the player shows with a video view.
    public var isVideo: Bool {
        mimeType?.lowercased().hasPrefix("video/") ?? false
    }
}
