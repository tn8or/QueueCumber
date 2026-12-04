// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Storage
import Testing
@testable import Downloads

private let now = Date(timeIntervalSince1970: 1_796_191_200)
private let hour: TimeInterval = 3600
private let day: TimeInterval = 24 * hour
private let mb: Int64 = 1_000_000

private func show(_ key: String, policy: DownloadPolicy = .followQueue, max: Int = 3, unsubscribedAt: Date? = nil) -> Podcast {
    Podcast(
        key: key,
        feedURL: URL(string: "https://\(key).example.com/feed")!,
        title: key,
        downloadPolicy: policy,
        alwaysMaxEpisodes: max,
        subscribedAt: now.addingTimeInterval(-30 * day),
        unsubscribedAt: unsubscribedAt
    )
}

private func ep(_ key: String, of show: String, ageDays: Double = 0, bytes: Int64? = 50 * mb, duration: TimeInterval? = nil) -> Episode {
    Episode(
        key: key,
        podcastKey: show,
        guid: key,
        title: key,
        publishedAt: now.addingTimeInterval(-ageDays * day),
        duration: duration,
        enclosureURL: URL(string: "https://cdn.example.com/\(key).mp3")!,
        enclosureLength: bytes,
        firstSeenAt: now
    )
}

private func dl(_ key: String, _ origin: DownloadOrigin, state: DownloadState = .done, finishedAgo: TimeInterval = hour, unwantedSince: Date? = nil) -> DownloadRecord {
    DownloadRecord(
        episodeKey: key,
        state: state,
        localFile: state == .done ? "\(key).mp3" : nil,
        bytes: 50 * mb,
        origin: origin,
        finishedAt: state == .done ? now.addingTimeInterval(-finishedAgo) : nil,
        unwantedSince: unwantedSince
    )
}

private func plan(
    shows: [Podcast] = [show("a")],
    episodes: [Episode],
    queue: [String] = [],
    completed: [String: Date] = [:],
    downloads: [DownloadRecord] = [],
    settings: DownloadSettings = DownloadSettings()
) -> DownloadPlan {
    DownloadPlanner.plan(
        DownloadSnapshot(podcasts: shows, episodes: episodes, queue: queue, completed: completed, downloads: downloads),
        settings: settings,
        now: now
    )
}

struct AutoDownloadTests {
    @Test func downloadsTheTopFiveOfTheQueueInOrder() {
        let episodes = (1...7).map { ep("e\($0)", of: "a") }
        let result = plan(episodes: episodes, queue: episodes.map(\.key))
        #expect(result.start.map(\.episodeKey) == ["e1", "e2", "e3", "e4", "e5"])
        #expect(result.start.allSatisfy { $0.origin == .auto })
    }

    @Test func skipsPlayedEpisodesAndNeverShows() {
        let shows = [show("a"), show("n", policy: .never)]
        let episodes = [ep("a1", of: "a"), ep("n1", of: "n"), ep("a2", of: "a"), ep("a3", of: "a")]
        let result = plan(
            shows: shows,
            episodes: episodes,
            queue: ["a1", "n1", "a2", "a3"],
            completed: ["a1": now.addingTimeInterval(-hour)],
            settings: DownloadSettings(queueDepth: 2)
        )
        #expect(result.start.map(\.episodeKey) == ["a2", "a3"])
    }

    @Test func autoDownloadOffStartsNothingFromTheQueue() {
        let result = plan(episodes: [ep("e1", of: "a")], queue: ["e1"], settings: DownloadSettings(autoDownload: false))
        #expect(result.start.isEmpty)
    }

    @Test func doesNotRestartWhatIsAlreadyDownloadedOrQueued() {
        let episodes = (1...3).map { ep("e\($0)", of: "a") }
        let result = plan(
            episodes: episodes,
            queue: ["e1", "e2", "e3"],
            downloads: [dl("e1", .auto), dl("e2", .auto, state: .queued)]
        )
        #expect(result.start.map(\.episodeKey) == ["e3"])
        #expect(result.remove.isEmpty)
    }
}

struct AlwaysDownloadTests {
    @Test func keepsTheNewestUnplayedEpisodes() {
        let shows = [show("x", policy: .always, max: 2)]
        let episodes = [ep("x3", of: "x", ageDays: 0), ep("x2", of: "x", ageDays: 1), ep("x1", of: "x", ageDays: 2)]
        let result = plan(shows: shows, episodes: episodes, completed: ["x3": now.addingTimeInterval(-hour)])
        #expect(result.start.map(\.episodeKey) == ["x2", "x1"])
        #expect(result.start.allSatisfy { $0.origin == .always })
    }

    @Test func olderEpisodesDropOutAfter24Hours() {
        let shows = [show("x", policy: .always, max: 1)]
        let episodes = [ep("x2", of: "x", ageDays: 0), ep("x1", of: "x", ageDays: 1)]

        let fresh = plan(shows: shows, episodes: episodes, downloads: [dl("x2", .always), dl("x1", .always)])
        #expect(fresh.markUnwanted == ["x1": now])
        #expect(fresh.remove.isEmpty)

        let later = plan(
            shows: shows,
            episodes: episodes,
            downloads: [dl("x2", .always), dl("x1", .always, unwantedSince: now.addingTimeInterval(-25 * hour))]
        )
        #expect(later.remove == ["x1"])
    }
}

struct CleanupTests {
    @Test func autoDownloadLeavingTheTopStartsTheClock() {
        let episodes = (1...6).map { ep("e\($0)", of: "a") }
        // e6 was downloaded earlier but has been ranked out of the top 5.
        let result = plan(episodes: episodes, queue: ["e1", "e2", "e3", "e4", "e5", "e6"], downloads: [dl("e6", .auto)])
        #expect(result.markUnwanted == ["e6": now])
        #expect(result.remove.isEmpty)
    }

    @Test func autoDownloadIsRemoved24HoursLater() {
        let result = plan(
            episodes: [ep("e1", of: "a")],
            downloads: [dl("e1", .auto, unwantedSince: now.addingTimeInterval(-25 * hour))]
        )
        #expect(result.remove == ["e1"])
    }

    @Test func climbingBackWithin24HoursKeepsIt() {
        let result = plan(
            episodes: [ep("e1", of: "a")],
            queue: ["e1"],
            downloads: [dl("e1", .auto, unwantedSince: now.addingTimeInterval(-5 * hour))]
        )
        #expect(result.clearUnwanted == ["e1"])
        #expect(result.remove.isEmpty)
        #expect(result.start.isEmpty)
    }

    @Test(arguments: [DownloadOrigin.auto, .always, .manual])
    func playedDownloadsGo24HoursAfterPlaying(origin: DownloadOrigin) {
        let recent = plan(
            episodes: [ep("e1", of: "a")],
            completed: ["e1": now.addingTimeInterval(-23 * hour)],
            downloads: [dl("e1", origin)]
        )
        #expect(recent.remove.isEmpty)
        #expect(recent.markUnwanted == ["e1": now.addingTimeInterval(-23 * hour)])

        let old = plan(
            episodes: [ep("e1", of: "a")],
            completed: ["e1": now.addingTimeInterval(-25 * hour)],
            downloads: [dl("e1", origin)]
        )
        #expect(old.remove == ["e1"])
    }

    @Test func unplayedManualDownloadsStayWhenTheSwitchIsOff() {
        let result = plan(episodes: [ep("e1", of: "a")], downloads: [dl("e1", .manual, finishedAgo: 100 * day)])
        #expect(result.remove.isEmpty)
        #expect(result.markUnwanted.isEmpty)
    }

    @Test func manualDownloadsExpireAfterXDaysWhenTheSwitchIsOn() {
        let settings = DownloadSettings(keepManualDays: 7)
        let episodes = [ep("old", of: "a"), ep("new", of: "a")]
        let result = plan(
            episodes: episodes,
            downloads: [dl("old", .manual, finishedAgo: 8 * day), dl("new", .manual, finishedAgo: 6 * day)],
            settings: settings
        )
        #expect(result.expire == ["old"])
        #expect(result.remove.isEmpty)
    }

    @Test func alwaysDownloadsFollowTheXDaysSwitchToo() {
        let shows = [show("x", policy: .always, max: 3)]
        let result = plan(
            shows: shows,
            episodes: [ep("x1", of: "x")],
            downloads: [dl("x1", .always, finishedAgo: 8 * day)],
            settings: DownloadSettings(keepManualDays: 7)
        )
        #expect(result.expire == ["x1"])
        #expect(result.start.isEmpty)
    }

    @Test func expiredDownloadsAreNotDownloadedStraightBack() {
        let shows = [show("x", policy: .always, max: 3)]
        let expired = DownloadRecord(episodeKey: "x1", state: .expired, origin: .always)
        let stillWanted = plan(shows: shows, episodes: [ep("x1", of: "x")], downloads: [expired], settings: DownloadSettings(keepManualDays: 7))
        #expect(stillWanted.start.isEmpty)
        #expect(stillWanted.remove.isEmpty)

        // Once the show no longer wants it, the marker is forgotten.
        let notWanted = plan(shows: [show("x", policy: .never)], episodes: [ep("x1", of: "x")], downloads: [expired])
        #expect(notWanted.remove == ["x1"])
    }

    @Test func unsubscribingRemovesDownloads24HoursLater() {
        let left = now.addingTimeInterval(-2 * hour)
        let shows = [show("a", unsubscribedAt: left)]
        let episodes = [ep("e1", of: "a"), ep("e2", of: "a")]
        let soon = plan(shows: shows, episodes: episodes, queue: ["e1", "e2"], downloads: [dl("e1", .manual)])
        #expect(soon.markUnwanted == ["e1": left])
        #expect(soon.start.isEmpty)

        let gone = plan(shows: [show("a", unsubscribedAt: now.addingTimeInterval(-25 * hour))], episodes: episodes, downloads: [dl("e1", .manual)])
        #expect(gone.remove == ["e1"])
    }

    @Test func unfinishedDownloadsThatAreNoLongerWantedAreCancelled() {
        let result = plan(episodes: [ep("e1", of: "a")], queue: [], downloads: [dl("e1", .auto, state: .downloading)])
        #expect(result.remove == ["e1"])
        #expect(result.filesToDelete.isEmpty) // nothing on disk yet
    }

    @Test func failedDownloadsAreRetriedIfStillWanted() {
        let result = plan(episodes: [ep("e1", of: "a")], queue: ["e1"], downloads: [dl("e1", .auto, state: .failed)])
        #expect(result.remove.isEmpty)
        #expect(result.retry == ["e1"])
        #expect(result.start.map(\.episodeKey) == ["e1"])
    }

    @Test func failedRetriesBackOff() {
        var failed = dl("e1", .auto, state: .failed)
        failed.attempts = 2
        failed.failedAt = now.addingTimeInterval(-20 * 60) // second retry waits 30 min
        let waiting = plan(episodes: [ep("e1", of: "a")], queue: ["e1"], downloads: [failed])
        #expect(waiting.start.isEmpty)
        #expect(waiting.remove.isEmpty)

        failed.failedAt = now.addingTimeInterval(-31 * 60)
        let due = plan(episodes: [ep("e1", of: "a")], queue: ["e1"], downloads: [failed])
        #expect(due.start.map(\.episodeKey) == ["e1"])
    }

    @Test func failedDownloadsGiveUpAfterFiveAttempts() {
        var failed = dl("e1", .auto, state: .failed)
        failed.attempts = DownloadPlanner.maxAttempts
        failed.failedAt = now.addingTimeInterval(-7 * day)
        let result = plan(episodes: [ep("e1", of: "a")], queue: ["e1"], downloads: [failed])
        #expect(result.start.isEmpty)
        #expect(result.remove.isEmpty) // kept, so the UI can show the failure
    }

    @Test func failedDownloadsAreForgottenOnceUnwanted() {
        let result = plan(episodes: [ep("e1", of: "a")], queue: [], downloads: [dl("e1", .auto, state: .failed)])
        #expect(result.remove == ["e1"])
        #expect(result.start.isEmpty)
    }

    @Test func failedManualDownloadInTheQueueStaysManual() {
        let result = plan(episodes: [ep("e1", of: "a")], queue: ["e1"], downloads: [dl("e1", .manual, state: .failed)])
        #expect(result.start == [DownloadPlan.Start(episodeKey: "e1", origin: .manual)])
    }

    @Test func failedManualDownloadsAreRetriedToo() {
        let result = plan(episodes: [ep("e1", of: "a")], downloads: [dl("e1", .manual, state: .failed)])
        #expect(result.start == [DownloadPlan.Start(episodeKey: "e1", origin: .manual)])
    }

    @Test func episodePlayedBeforeItWasDownloadedAgainIsKept() {
        var again = dl("e1", .manual)
        again.requestedAt = now.addingTimeInterval(-2 * hour)
        let result = plan(
            episodes: [ep("e1", of: "a")],
            completed: ["e1": now.addingTimeInterval(-21 * day)],
            downloads: [again]
        )
        #expect(result.remove.isEmpty)
        #expect(result.markUnwanted.isEmpty)

        // Once it's played again, the usual 24 h rule applies.
        let replayed = plan(
            episodes: [ep("e1", of: "a")],
            completed: ["e1": now.addingTimeInterval(-hour)],
            downloads: [again]
        )
        #expect(replayed.markUnwanted == ["e1": now.addingTimeInterval(-hour)])
    }
}

struct StorageCapTests {
    @Test func stopsAtTheCapWithoutDeletingAnything() {
        let episodes = (1...5).map { ep("e\($0)", of: "a") }
        let result = plan(
            episodes: episodes,
            queue: episodes.map(\.key),
            downloads: [dl("e1", .manual)],
            settings: DownloadSettings(capBytes: 160 * mb)
        )
        // 50 MB already used by e1, so two more 50 MB episodes fit under 160 MB.
        #expect(result.start.map(\.episodeKey) == ["e2", "e3"])
        #expect(result.remove.isEmpty)
    }

    @Test func smallerEpisodesFurtherDownStillFit() {
        let episodes = [ep("big", of: "a", bytes: 200 * mb), ep("small", of: "a", bytes: 20 * mb)]
        let result = plan(episodes: episodes, queue: ["big", "small"], settings: DownloadSettings(capBytes: 100 * mb))
        #expect(result.start.map(\.episodeKey) == ["small"])
    }

    @Test func estimatesUnknownSizes() {
        #expect(DownloadPlanner.estimatedBytes(ep("e", of: "a", bytes: nil, duration: 3600)) == 57_600_000)
        #expect(DownloadPlanner.estimatedBytes(ep("e", of: "a", bytes: nil)) == 60_000_000)
        #expect(DownloadPlanner.estimatedBytes(ep("e", of: "a", bytes: 0, duration: nil)) == 60_000_000)
    }
}
