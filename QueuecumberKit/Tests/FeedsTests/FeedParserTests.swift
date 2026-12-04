// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Feeds

struct FeedParserTests {
    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "xml", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    @Test func readsChannelFields() throws {
        let feed = try FeedParser.parse(fixture("basic"))
        #expect(feed.title == "Pickled Thoughts")
        #expect(feed.author == "Example Studio")
        #expect(feed.artworkURL == URL(string: "https://example.com/art.jpg"))
        #expect(feed.podcastGUID == "917393e3-1b1e-5cef-ace4-edaa54e1f810")
    }

    @Test func skipsItemsWithoutEnclosure() throws {
        let feed = try FeedParser.parse(fixture("basic"))
        #expect(feed.episodes.map(\.title) == ["Episode 2: Brine", "Episode 1: Slicing"])
    }

    @Test func readsEpisodeFields() throws {
        let episode = try #require(FeedParser.parse(fixture("basic")).episodes.first)
        #expect(episode.guid == "ep-2")
        #expect(episode.duration == 3723)
        #expect(episode.summary == "<p>All about <b>brine</b>.</p>")
        #expect(episode.enclosure.url == URL(string: "https://cdn.example.com/ep2.mp3"))
        #expect(episode.enclosure.length == 12_345_678)
        #expect(episode.enclosure.isVideo == false)
        #expect(episode.publishedAt == Date(timeIntervalSince1970: 1_796_191_200)) // 2026-12-02 06:00 UTC
        #expect(episode.artworkURL == URL(string: "https://example.com/ep2.jpg"))
    }

    @Test func episodeArtworkDoesNotReplaceTheShows() throws {
        let feed = try FeedParser.parse(fixture("basic"))
        #expect(feed.artworkURL == URL(string: "https://example.com/art.jpg"))
        #expect(feed.episodes[1].artworkURL == nil)
    }

    @Test func fallsBackToEnclosureURLAsGUID() throws {
        let episode = try FeedParser.parse(fixture("basic")).episodes[1]
        #expect(episode.guid == "https://cdn.example.com/ep1.mp4")
        #expect(episode.duration == 1800)
        #expect(episode.summary == "How thin is too thin?")
        #expect(episode.enclosure.length == nil) // "0" means unknown
        #expect(episode.enclosure.isVideo)
        #expect(episode.publishedAt == Date(timeIntervalSince1970: 1_796_106_600)) // 2026-12-01 07:30 +0100
    }

    @Test func rejectsHTML() throws {
        #expect(throws: FeedParseError.notAFeed) {
            try FeedParser.parse(fixture("not-a-feed"))
        }
    }

    @Test func rejectsMalformedXML() {
        #expect(throws: FeedParseError.self) {
            try FeedParser.parse(Data("<rss><channel><title>Oops".utf8))
        }
    }

    @Test(arguments: [
        ("3600", 3600.0),
        ("90.5", 90.5),
        ("05:30", 330.0),
        ("1:02:03", 3723.0),
    ])
    func parsesDurations(input: String, expected: Double) {
        #expect(ITunesDuration.parse(input) == expected)
    }

    @Test(arguments: ["", "abc", "1:2:3:4", "-5", "0", "inf", "nan", "1e3", "1e400", "0x10", "1.", ".5", "1:-30"])
    func rejectsBadDurations(input: String) {
        #expect(ITunesDuration.parse(input) == nil)
    }
}
