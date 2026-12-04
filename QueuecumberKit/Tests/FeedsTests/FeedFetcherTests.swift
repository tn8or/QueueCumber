// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization
import Testing
@testable import Feeds

/// Serves canned responses so fetches never touch the network.
final class StubURLProtocol: URLProtocol {
    enum Reply: Sendable {
        case response(status: Int, headers: [String: String], body: Data)
        case failure(URLError.Code)
    }

    static let reply = Mutex<Reply>(.failure(.unknown))
    static let lastRequest = Mutex<URLRequest?>(nil)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lastRequest.withLock { $0 = request }
        switch Self.reply.withLock({ $0 }) {
        case let .response(status, headers, body):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case let .failure(code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct FeedFetcherTests {
    private let feedURL = URL(string: "https://example.com/feed.xml")!

    private func fetcher() -> FeedFetcher {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return FeedFetcher(appVersion: "1.2.3", configuration: configuration)
    }

    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "xml", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    @Test func parsesFeedAndKeepsValidators() async throws {
        let body = try fixture("basic")
        StubURLProtocol.reply.withLock {
            $0 = .response(status: 200, headers: ["ETag": "\"abc\"", "Last-Modified": "Wed, 02 Dec 2026 06:00:00 GMT"], body: body)
        }
        let result = try await fetcher().fetch(feedURL)
        guard case let .updated(feed, validators, movedTo) = result else {
            Issue.record("Expected an updated feed, got \(result)")
            return
        }
        #expect(feed.title == "Pickled Thoughts")
        #expect(validators == Validators(etag: "\"abc\"", lastModified: "Wed, 02 Dec 2026 06:00:00 GMT"))
        #expect(movedTo == nil)
    }

    @Test func sendsValidatorsAndMinimalHeaders() async throws {
        StubURLProtocol.reply.withLock { $0 = .response(status: 304, headers: [:], body: Data()) }
        let result = try await fetcher().fetch(feedURL, validators: Validators(etag: "\"abc\"", lastModified: "yesterday"))
        #expect(result == .notModified)
        let request = try #require(StubURLProtocol.lastRequest.withLock { $0 })
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == "\"abc\"")
        #expect(request.value(forHTTPHeaderField: "If-Modified-Since") == "yesterday")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Queuecumber/1.2.3")
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    }

    @Test func sendsLoginAsBasicAuthNotInTheURL() async throws {
        StubURLProtocol.reply.withLock { $0 = .response(status: 304, headers: [:], body: Data()) }
        _ = try await fetcher().fetch(URL(string: "https://me:s3cret@example.com/feed.xml")!)
        let request = try #require(StubURLProtocol.lastRequest.withLock { $0 })
        #expect(request.url?.absoluteString == "https://example.com/feed.xml")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic bWU6czNjcmV0")
    }

    @Test func publicFeedSendsNoAuthorization() async throws {
        StubURLProtocol.reply.withLock { $0 = .response(status: 304, headers: [:], body: Data()) }
        _ = try await fetcher().fetch(feedURL)
        let request = try #require(StubURLProtocol.lastRequest.withLock { $0 })
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func appliesWifiOnlyPolicy() async throws {
        StubURLProtocol.reply.withLock { $0 = .response(status: 304, headers: [:], body: Data()) }
        _ = try await fetcher().fetch(feedURL, policy: NetworkPolicy(wifiOnly: true))
        let request = try #require(StubURLProtocol.lastRequest.withLock { $0 })
        #expect(request.allowsCellularAccess == false)
        #expect(request.allowsExpensiveNetworkAccess == false)
    }

    @Test func reportsHTTPErrors() async {
        StubURLProtocol.reply.withLock { $0 = .response(status: 404, headers: [:], body: Data()) }
        await #expect(throws: FeedFetchError.httpStatus(404)) {
            try await fetcher().fetch(feedURL)
        }
    }

    @Test func reportsNonFeeds() async throws {
        let html = try fixture("not-a-feed")
        StubURLProtocol.reply.withLock { $0 = .response(status: 200, headers: [:], body: html) }
        await #expect(throws: FeedFetchError.parse(.notAFeed)) {
            try await fetcher().fetch(feedURL)
        }
    }

    @Test func upgradedFeedThatFailsTLSIsInsecureOnly() async {
        StubURLProtocol.reply.withLock { $0 = .failure(.secureConnectionFailed) }
        await #expect(throws: FeedFetchError.insecureOnly) {
            try await fetcher().fetch(feedURL, upgradedFromHTTP: true)
        }
    }

    @Test func httpsFeedThatFailsTLSIsANetworkError() async {
        StubURLProtocol.reply.withLock { $0 = .failure(.secureConnectionFailed) }
        await #expect(throws: FeedFetchError.network(URLError.Code.secureConnectionFailed.rawValue)) {
            try await fetcher().fetch(feedURL, upgradedFromHTTP: false)
        }
    }

    @Test func offlineIsNeverInsecureOnly() {
        #expect(FeedFetcher.classify(.notConnectedToInternet, upgradedFromHTTP: true)
            == .network(URLError.Code.notConnectedToInternet.rawValue))
    }
}

struct RedirectTests {
    @Test func upgradesHTTPRedirects() throws {
        let request = URLRequest(url: URL(string: "http://cdn.example.com:80/feed")!)
        let secure = try #require(FeedURL.secureRedirect(request))
        #expect(secure.url?.absoluteString == "https://cdn.example.com/feed")
    }

    @Test func keepsHTTPSRedirects() {
        let request = URLRequest(url: URL(string: "https://cdn.example.com/feed")!)
        #expect(FeedURL.secureRedirect(request)?.url == request.url)
    }

    @Test func refusesOtherSchemes() {
        #expect(FeedURL.secureRedirect(URLRequest(url: URL(string: "ftp://example.com/feed")!)) == nil)
    }

    @Test(arguments: [
        ("http://example.com/feed", true),
        ("feed://example.com/feed", true),
        ("https://example.com/feed", false),
        ("feed:https://example.com/feed", false),
        ("feed:http://example.com/feed", true),
    ])
    func detectsUpgrades(input: String, upgraded: Bool) {
        #expect(FeedURL.wasUpgraded(input) == upgraded)
    }
}
