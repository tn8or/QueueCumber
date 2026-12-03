// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Feeds

struct FeedURLTests {
    @Test(arguments: [
        ("https://example.com/feed.xml", "https://example.com/feed.xml"),
        ("http://example.com/feed.xml", "https://example.com/feed.xml"),
        ("feed://example.com/feed.xml", "https://example.com/feed.xml"),
        ("feed:https://example.com/feed.xml", "https://example.com/feed.xml"),
        ("FEED:http://example.com/feed.xml", "https://example.com/feed.xml"),
        ("pcast:https://example.com/feed.xml", "https://example.com/feed.xml"),
        ("itpc:http://example.com/feed.xml", "https://example.com/feed.xml"),
        ("  https://Example.COM/Feed.xml  ", "https://example.com/Feed.xml"),
        ("https://example.com:443/feed", "https://example.com/feed"),
        ("http://example.com:80/feed", "https://example.com/feed"),
        ("https://example.com/feed#latest", "https://example.com/feed"),
        ("https://example.com", "https://example.com/"),
        ("https://example.com/feed?format=podcast&limit=100", "https://example.com/feed?format=podcast&limit=100"),
    ])
    func normalises(input: String, expected: String) throws {
        #expect(try FeedURL.normalise(input).absoluteString == expected)
    }

    @Test func rejectsOtherSchemes() {
        #expect(throws: FeedURLError.unsupportedScheme("ftp")) {
            try FeedURL.normalise("ftp://example.com/feed")
        }
    }

    @Test(arguments: ["", "not a url", "https://"])
    func rejectsInvalid(input: String) {
        #expect(throws: FeedURLError.self) {
            try FeedURL.normalise(input)
        }
    }
}

struct KeysTests {
    @Test func sameFeedGivesSameKey() throws {
        let a = Keys.podcastKey(feedURL: try FeedURL.normalise("http://Example.com/feed"))
        let b = Keys.podcastKey(feedURL: try FeedURL.normalise("https://example.com/feed"))
        #expect(a == b)
        #expect(a.count == 64)
    }

    @Test func episodeKeyIsScopedToPodcast() {
        let one = Keys.episodeKey(podcastKey: "a", guid: "ep-1")
        let other = Keys.episodeKey(podcastKey: "b", guid: "ep-1")
        #expect(one != other)
        #expect(one.hasPrefix("a:"))
    }
}
