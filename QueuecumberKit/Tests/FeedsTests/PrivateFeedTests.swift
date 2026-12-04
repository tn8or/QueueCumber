// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Feeds

struct PrivateFeedURLTests {
    @Test func normaliseKeepsLoginAndToken() throws {
        let url = try FeedURL.normalise("http://me:s3cret@Feeds.Example.com/private/abc123.rss?auth=xyz")
        #expect(url.absoluteString == "https://me:s3cret@feeds.example.com/private/abc123.rss?auth=xyz")
    }

    @Test func readsAndRemovesCredentials() throws {
        let url = try FeedURL.normalise("https://me:p%40ss@example.com/feed")
        let credentials = try #require(FeedURL.credentials(of: url))
        #expect(credentials.user == "me")
        #expect(credentials.password == "p@ss")
        #expect(FeedURL.withoutCredentials(url).absoluteString == "https://example.com/feed")
        #expect(FeedURL.credentials(of: URL(string: "https://example.com/feed")!) == nil)
    }

    @Test(arguments: [
        "https://me:s3cret@feeds.example.com/feed",
        "https://feeds.example.com/subscription/abc123def456.rss",
        "https://feeds.example.com/feed?auth=xyz",
    ])
    func redactedShowsHostOnly(address: String) {
        #expect(FeedURL.redacted(URL(string: address)!) == "https://feeds.example.com/…")
    }
}

struct PrivateFeedRedirectTests {
    private func request(_ address: String) -> URLRequest {
        var request = URLRequest(url: URL(string: address)!)
        request.setValue("Basic bWU6czNjcmV0", forHTTPHeaderField: "Authorization")
        return request
    }

    @Test func keepsLoginOnTheSameHost() throws {
        let secure = try #require(FeedURL.secureRedirect(request("https://feeds.example.com/new"), credentialHost: "feeds.example.com"))
        #expect(secure.value(forHTTPHeaderField: "Authorization") != nil)
    }

    @Test func dropsLoginOnAnotherHost() throws {
        let secure = try #require(FeedURL.secureRedirect(request("http://cdn.elsewhere.com/feed"), credentialHost: "feeds.example.com"))
        #expect(secure.url?.absoluteString == "https://cdn.elsewhere.com/feed")
        #expect(secure.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func movedPrivateFeedKeepsItsLoginOnTheSameHost() {
        let feed = URL(string: "https://me:s3cret@feeds.example.com/old")!
        let moved = FeedFetcher.movedTarget(URL(string: "https://feeds.example.com/new"), from: feed)
        #expect(moved?.absoluteString == "https://me:s3cret@feeds.example.com/new")
    }

    @Test func movedPrivateFeedToAnotherHostIsNotFollowed() {
        let feed = URL(string: "https://me:s3cret@feeds.example.com/old")!
        #expect(FeedFetcher.movedTarget(URL(string: "https://other.example.net/new"), from: feed) == nil)
    }

    @Test func publicFeedMovesAsBefore() {
        let target = URL(string: "https://other.example.net/new")!
        #expect(FeedFetcher.movedTarget(target, from: URL(string: "https://example.com/old")!) == target)
    }
}
