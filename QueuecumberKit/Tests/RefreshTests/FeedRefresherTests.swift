// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Feeds
import Foundation
import Refresh
import Storage
import Synchronization
import Testing

/// Answers from a table of canned results and records what it was asked.
private final class StubSource: FeedSource {
    struct Call: Sendable {
        var url: URL
        var validators: Validators
        var upgradedFromHTTP: Bool
        var policy: NetworkPolicy
    }

    private let answers: [String: Result<FetchResult, FeedFetchError>]
    private let state = Mutex<(calls: [Call], running: Int, maxRunning: Int)>(([], 0, 0))

    init(_ answers: [String: Result<FetchResult, FeedFetchError>]) {
        self.answers = answers
    }

    var calls: [Call] { state.withLock { $0.calls } }
    var maxRunning: Int { state.withLock { $0.maxRunning } }

    func fetch(
        _ feedURL: URL,
        validators: Validators,
        upgradedFromHTTP: Bool,
        policy: NetworkPolicy
    ) async throws(FeedFetchError) -> FetchResult {
        state.withLock {
            $0.calls.append(Call(url: feedURL, validators: validators, upgradedFromHTTP: upgradedFromHTTP, policy: policy))
            $0.running += 1
            $0.maxRunning = max($0.maxRunning, $0.running)
        }
        try? await Task.sleep(for: .milliseconds(20))
        state.withLock { $0.running -= 1 }
        switch answers[feedURL.absoluteString] ?? .success(.notModified) {
        case let .success(result): return result
        case let .failure(error): throw error
        }
    }
}

struct FeedRefresherTests {
    private let now = Date(timeIntervalSince1970: 1_796_191_200)

    private func feed(_ title: String, episodes: Int = 2, age: TimeInterval = 0) -> ParsedFeed {
        ParsedFeed(
            title: title,
            author: nil,
            artworkURL: nil,
            podcastGUID: nil,
            episodes: (0..<episodes).map { index in
                ParsedEpisode(
                    guid: "\(title)-\(index)",
                    title: "\(title) \(index)",
                    publishedAt: now.addingTimeInterval(-age - TimeInterval(index) * 86_400),
                    duration: 1800,
                    enclosure: Enclosure(url: URL(string: "https://cdn.example.com/\(title)/\(index).mp3")!, length: nil, mimeType: "audio/mpeg"),
                    summary: nil
                )
            }
        )
    }

    private func updated(_ feed: ParsedFeed, etag: String? = nil) -> Result<FetchResult, FeedFetchError> {
        .success(.updated(feed, Validators(etag: etag), movedTo: nil))
    }

    @Test func refreshesEverySubscriptionAndStoresResults() async throws {
        let library = try Library.inMemory()
        let a = try library.subscribe(to: "https://a.example.com/feed", now: now)
        let b = try library.subscribe(to: "https://b.example.com/feed", now: now)
        let c = try library.subscribe(to: "https://c.example.com/feed", now: now)
        let source = StubSource([
            "https://a.example.com/feed": updated(feed("Alpha"), etag: "\"a1\""),
            "https://b.example.com/feed": .success(.notModified),
            "https://c.example.com/feed": .failure(.httpStatus(404)),
        ])
        let refresher = FeedRefresher(source: source)
        let fixed = now
        let summary = try await refresher.refreshAll(library: library, policy: NetworkPolicy(wifiOnly: true), now: { fixed })

        #expect(summary.updated == [a])
        #expect(summary.notModified == [b])
        #expect(summary.failed == [c: .httpStatus(404)])
        #expect(try library.podcast(a)?.title == "Alpha")
        #expect(try library.podcast(a)?.etag == "\"a1\"")
        #expect(try library.episodes(of: a).count == 2)
        #expect(try library.podcast(b)?.lastRefreshAt == now)
        #expect(try library.podcast(c)?.status == .broken)
        #expect(source.calls.allSatisfy { $0.policy.wifiOnly })
    }

    @Test func sendsStoredValidatorsAndUpgradeFlag() async throws {
        let library = try Library.inMemory()
        let key = try library.subscribe(to: "http://old.example.com/feed", now: now)
        try library.apply(.updated(feed("Old"), Validators(etag: "\"v1\"", lastModified: "Tue, 01 Dec 2026 10:00:00 GMT"), movedTo: nil), to: key, now: now.addingTimeInterval(-3600))
        let source = StubSource([:])
        let fixed = now
        _ = try await FeedRefresher(source: source).refreshAll(library: library, policy: NetworkPolicy(wifiOnly: false), now: { fixed })

        let call = try #require(source.calls.first)
        #expect(call.url.absoluteString == "https://old.example.com/feed")
        #expect(call.validators == Validators(etag: "\"v1\"", lastModified: "Tue, 01 Dec 2026 10:00:00 GMT"))
        #expect(call.upgradedFromHTTP)
    }

    @Test func limitsConcurrency() async throws {
        let library = try Library.inMemory()
        for index in 0..<10 {
            try library.subscribe(to: "https://feed\(index).example.com/rss", now: now)
        }
        let source = StubSource([:])
        let fixed = now
        let summary = try await FeedRefresher(source: source, concurrency: 3)
            .refreshAll(library: library, policy: NetworkPolicy(wifiOnly: false), now: { fixed })
        #expect(source.calls.count == 10)
        #expect(summary.notModified.count == 10)
        #expect(source.maxRunning <= 3)
    }

    @Test func skipsShowsThatAreNotDueUnlessForced() async throws {
        let library = try Library.inMemory()
        let key = try library.subscribe(to: "https://a.example.com/feed", now: now)
        try library.apply(.updated(feed("Alpha"), Validators(), movedTo: nil), to: key, now: now.addingTimeInterval(-60))
        let source = StubSource([:])
        let refresher = FeedRefresher(source: source)
        let fixed = now

        let first = try await refresher.refreshAll(library: library, policy: NetworkPolicy(wifiOnly: false), now: { fixed })
        #expect(first.skipped == [key])
        #expect(source.calls.isEmpty)

        let forced = try await refresher.refreshAll(library: library, policy: NetworkPolicy(wifiOnly: false), force: true, now: { fixed })
        #expect(forced.notModified == [key])
        #expect(source.calls.count == 1)
    }

    @Test func refreshesOnlyTheGivenShows() async throws {
        let library = try Library.inMemory()
        let a = try library.subscribe(to: "https://a.example.com/feed", now: now)
        let b = try library.subscribe(to: "https://b.example.com/feed", now: now)
        let source = StubSource([
            "https://a.example.com/feed": updated(feed("Alpha"), etag: nil),
            "https://b.example.com/feed": .failure(.httpStatus(404)),
        ])
        let fixed = now
        let summary = try await FeedRefresher(source: source)
            .refreshAll(library: library, policy: NetworkPolicy(wifiOnly: false), only: [b], now: { fixed })
        #expect(summary.failed == [b: .httpStatus(404)])
        #expect(summary.updated.isEmpty)
        #expect(source.calls.count == 1)
        #expect(try library.podcast(a)?.lastRefreshAt == nil)
    }

        @Test func insecureOnlyFeedIsMarked() async throws {
        let library = try Library.inMemory()
        let key = try library.subscribe(to: "http://plain.example.com/feed", now: now)
        let source = StubSource(["https://plain.example.com/feed": .failure(.insecureOnly)])
        let fixed = now
        let result = try await FeedRefresher(source: source).refresh(key, library: library, policy: NetworkPolicy(wifiOnly: false), now: { fixed })
        #expect(result == .failure(.insecureOnly))
        #expect(try library.podcast(key)?.status == .insecureOnly)
    }

    @Test func networkErrorKeepsPreviousStatus() async throws {
        let library = try Library.inMemory()
        let key = try library.subscribe(to: "https://a.example.com/feed", now: now)
        let source = StubSource(["https://a.example.com/feed": .failure(.network(-1009))])
        let fixed = now
        _ = try await FeedRefresher(source: source).refresh(key, library: library, policy: NetworkPolicy(wifiOnly: false), now: { fixed })
        #expect(try library.podcast(key)?.status == .ok)
    }

    @Test func unreachableShowIsRetriedAfterFifteenMinutes() async throws {
        let library = try Library.inMemory()
        let key = try library.subscribe(to: "https://a.example.com/feed", now: now)
        // A quiet show: its newest episode is 60 days old, so a successful
        // refresh would make it wait a day.
        try library.apply(.updated(feed("Quiet", episodes: 1, age: 60 * 86_400), Validators(), movedTo: nil), to: key, now: now.addingTimeInterval(-2 * 86_400))

        let offline = StubSource(["https://a.example.com/feed": .failure(.network(-1009))])
        let fixed = now
        let first = try await FeedRefresher(source: offline).refreshAll(library: library, policy: NetworkPolicy(wifiOnly: false), now: { fixed })
        #expect(first.failed == [key: .network(-1009)])
        #expect(try library.podcast(key)?.lastNetworkFailureAt == now)

        // Not hammered on every refresh...
        let online = StubSource([:])
        let soon = now.addingTimeInterval(60)
        let second = try await FeedRefresher(source: online).refreshAll(library: library, policy: NetworkPolicy(wifiOnly: false), now: { soon })
        #expect(second.skipped == [key])

        // ...but not made to wait a day either.
        let later = now.addingTimeInterval(16 * 60)
        let third = try await FeedRefresher(source: online).refreshAll(library: library, policy: NetworkPolicy(wifiOnly: false), now: { later })
        #expect(third.notModified == [key])
        #expect(try library.podcast(key)?.lastNetworkFailureAt == nil)
    }

    @Test func unknownShowReturnsNil() async throws {
        let library = try Library.inMemory()
        let result = try await FeedRefresher(source: StubSource([:])).refresh("nope", library: library, policy: NetworkPolicy(wifiOnly: false))
        #expect(result == nil)
    }
}

struct RefreshScheduleTests {
    private let now = Date(timeIntervalSince1970: 1_796_191_200)
    private let schedule = RefreshSchedule()

    private func podcast(lastRefresh: TimeInterval?, status: FeedStatus = .ok) throws -> Podcast {
        let library = try Library.inMemory()
        let key = try library.subscribe(to: "https://a.example.com/feed", now: now)
        var podcast = try #require(try library.podcast(key))
        podcast.lastRefreshAt = lastRefresh.map { now.addingTimeInterval(-$0) }
        podcast.status = status
        return podcast
    }

    @Test func neverRefreshedIsDue() throws {
        #expect(schedule.isDue(try podcast(lastRefresh: nil), newestEpisode: nil, now: now))
    }

    @Test func activeShowWaitsFifteenMinutes() throws {
        let recent = now.addingTimeInterval(-86_400)
        #expect(!schedule.isDue(try podcast(lastRefresh: 10 * 60), newestEpisode: recent, now: now))
        #expect(schedule.isDue(try podcast(lastRefresh: 16 * 60), newestEpisode: recent, now: now))
    }

    @Test func quietShowWaitsADay() throws {
        let old = now.addingTimeInterval(-60 * 86_400)
        #expect(!schedule.isDue(try podcast(lastRefresh: 3600), newestEpisode: old, now: now))
        #expect(schedule.isDue(try podcast(lastRefresh: 25 * 3600), newestEpisode: old, now: now))
    }

    @Test func networkFailureWaitsFifteenMinutes() throws {
        var failing = try podcast(lastRefresh: 3600)
        failing.lastNetworkFailureAt = now.addingTimeInterval(-5 * 60)
        #expect(!schedule.isDue(failing, newestEpisode: now, now: now))
        failing.lastNetworkFailureAt = now.addingTimeInterval(-16 * 60)
        #expect(schedule.isDue(failing, newestEpisode: now.addingTimeInterval(-90 * 86_400), now: now))
    }

    @Test func networkFailureDoesNotShortenTheBrokenFeedWait() throws {
        var broken = try podcast(lastRefresh: 7 * 3600, status: .broken)
        broken.lastNetworkFailureAt = now.addingTimeInterval(-20 * 60)
        #expect(!schedule.isDue(broken, newestEpisode: nil, now: now))
        broken.lastNetworkFailureAt = now.addingTimeInterval(-7 * 3600)
        #expect(schedule.isDue(broken, newestEpisode: nil, now: now))
    }

    @Test func failedFeedRetriesEverySixHours() throws {
        #expect(!schedule.isDue(try podcast(lastRefresh: 3600, status: .broken), newestEpisode: nil, now: now))
        #expect(schedule.isDue(try podcast(lastRefresh: 7 * 3600, status: .insecureOnly), newestEpisode: nil, now: now))
    }
}
