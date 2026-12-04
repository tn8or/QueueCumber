// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Feeds
import Foundation
import Storage

/// Anything that can fetch a feed. `FeedFetcher` in the app, a stub in tests.
public protocol FeedSource: Sendable {
    func fetch(
        _ feedURL: URL,
        validators: Validators,
        upgradedFromHTTP: Bool,
        policy: NetworkPolicy
    ) async throws(FeedFetchError) -> FetchResult
}

extension FeedFetcher: FeedSource {}

/// When a show is due for another refresh.
public struct RefreshSchedule: Equatable, Sendable {
    /// No show is refreshed more often than this, unless forced.
    public var minimumInterval: TimeInterval = 15 * 60
    /// Shows whose newest episode is older than `quietAfter` are refreshed
    /// at most this often.
    public var quietInterval: TimeInterval = 24 * 3600
    public var quietAfter: TimeInterval = 30 * 86_400
    /// Broken and insecure-only feeds are retried at most this often.
    public var failedInterval: TimeInterval = 6 * 3600

    public init() {}

    /// Whether `podcast` should be fetched now. `newestEpisode` is the
    /// publish date of its newest known episode.
    public func isDue(_ podcast: Podcast, newestEpisode: Date?, now: Date) -> Bool {
        // A broken or insecure-only feed waits `failedInterval` after its last
        // attempt of any kind, so network errors don't make it retry sooner.
        if podcast.status != .ok {
            let attempts = [podcast.lastRefreshAt, podcast.lastNetworkFailureAt].compactMap { $0 }
            guard let latest = attempts.max() else { return true }
            return now.timeIntervalSince(latest) >= failedInterval
        }
        // A host that couldn't be reached is tried again after
        // `minimumInterval`: an offline app open doesn't cost a quiet show a
        // whole day, and a dead host isn't retried on every refresh.
        if let failed = podcast.lastNetworkFailureAt {
            return now.timeIntervalSince(failed) >= minimumInterval
        }
        guard let last = podcast.lastRefreshAt else { return true }
        let elapsed = now.timeIntervalSince(last)
        if let newestEpisode, now.timeIntervalSince(newestEpisode) > quietAfter {
            return elapsed >= quietInterval
        }
        return elapsed >= minimumInterval
    }
}

/// What a refresh run did.
public struct RefreshSummary: Equatable, Sendable {
    public var updated: [String] = []
    public var notModified: [String] = []
    public var failed: [String: FeedFetchError] = [:]
    public var skipped: [String] = []
    public init() {}
}

/// Refreshes subscriptions through a `FeedSource` into the `Library`, a few
/// feeds at a time.
public struct FeedRefresher: Sendable {
    public var source: any FeedSource
    public var schedule: RefreshSchedule
    /// How many feeds are fetched at the same time.
    public var concurrency: Int

    public init(source: any FeedSource, schedule: RefreshSchedule = RefreshSchedule(), concurrency: Int = 4) {
        self.source = source
        self.schedule = schedule
        self.concurrency = max(1, concurrency)
    }

    /// Refreshes every subscription that is due (all of them when `force`,
    /// as for pull to refresh). With `only`, just those shows, due or not
    /// (for example the ones an import just added).
    public func refreshAll(
        library: Library,
        policy: NetworkPolicy,
        force: Bool = false,
        only keys: Set<String>? = nil,
        now: () -> Date = { Date() }
    ) async throws -> RefreshSummary {
        var summary = RefreshSummary()
        var due: [Podcast] = []
        let start = now()
        for podcast in try library.subscriptions() {
            if let keys {
                if keys.contains(podcast.key) { due.append(podcast) }
                continue
            }
            let newest = try library.episodes(of: podcast.key).first?.publishedAt
            if force || schedule.isDue(podcast, newestEpisode: newest, now: start) {
                due.append(podcast)
            } else {
                summary.skipped.append(podcast.key)
            }
        }

        try await withThrowingTaskGroup(of: (String, Outcome).self) { group in
            var next = 0
            while next < min(concurrency, due.count) {
                let podcast = due[next]
                group.addTask { (podcast.key, await fetch(podcast, policy: policy)) }
                next += 1
            }
            while let item = try await group.next() {
                let (key, outcome) = item
                switch outcome {
                case let .success(result):
                    try library.apply(result, to: key, now: now())
                    if case .notModified = result {
                        summary.notModified.append(key)
                    } else {
                        summary.updated.append(key)
                    }
                case let .failure(error):
                    try library.recordFailure(error, for: key, now: now())
                    summary.failed[key] = error
                }
                try Task.checkCancellation()
                if next < due.count {
                    let podcast = due[next]
                    group.addTask { (podcast.key, await fetch(podcast, policy: policy)) }
                    next += 1
                }
            }
        }
        return summary
    }

    /// Refreshes one show, for example right after subscribing.
    public func refresh(
        _ key: String,
        library: Library,
        policy: NetworkPolicy,
        now: () -> Date = { Date() }
    ) async throws -> Result<FetchResult, FeedFetchError>? {
        guard let podcast = try library.podcast(key) else { return nil }
        let outcome = await fetch(podcast, policy: policy)
        switch outcome {
        case let .success(result): try library.apply(result, to: key, now: now())
        case let .failure(error): try library.recordFailure(error, for: key, now: now())
        }
        return outcome
    }

    private typealias Outcome = Result<FetchResult, FeedFetchError>

    private func fetch(_ podcast: Podcast, policy: NetworkPolicy) async -> Outcome {
        do throws(FeedFetchError) {
            let result = try await source.fetch(
                podcast.feedURL,
                validators: Validators(etag: podcast.etag, lastModified: podcast.lastModified),
                upgradedFromHTTP: podcast.upgradedFromHTTP,
                policy: policy
            )
            return .success(result)
        } catch {
            return .failure(error)
        }
    }
}
