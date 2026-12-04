// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Feeds
import Foundation
import Refresh
import Storage

/// A fixed library for UI tests: launched with `-UITestSeed`, the app uses
/// an in-memory library with one show and three short local clips, so the
/// tests need no network and no real feeds.
@MainActor
enum UITestSeed {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-UITestSeed")
    }

    static let showTitle = "Test Show"
    static let episodeTitles = ["First Episode", "Second Episode", "Third Episode"]

    static func makeModel() -> AppModel {
        let library = try! Library.inMemory()
        let now = Date()
        let key = try! library.subscribe(to: "https://uitest.queuecumber.dk/feed.xml", now: now)
        let clip = Bundle.main.url(forResource: "clip", withExtension: "m4a")!
        let feed = ParsedFeed(
            title: showTitle,
            author: "Queuecumber",
            artworkURL: nil,
            podcastGUID: nil,
            episodes: episodeTitles.enumerated().map { index, title in
                ParsedEpisode(
                    guid: "uitest-\(index)",
                    title: title,
                    // First Episode is the newest, so it ranks first.
                    publishedAt: now.addingTimeInterval(-Double(index + 1) * 3600),
                    duration: 20,
                    enclosure: Enclosure(url: clip, length: nil, mimeType: "audio/mp4"),
                    summary: nil
                )
            }
        )
        try! library.apply(.updated(feed, Validators(), movedTo: nil), to: key, now: now)
        try! QueueMaintainer().rebuild(library: library, now: now)
        return AppModel(library: library)
    }
}
