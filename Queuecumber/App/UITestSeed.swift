// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Artwork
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
    /// With `-UITestVideo` as well, the show has one 20-second video episode
    /// instead.
    static var videoOnly: Bool { ProcessInfo.processInfo.arguments.contains("-UITestVideo") }

    static func makeModel() -> AppModel {
        let library = try! Library.inMemory()
        let now = Date()
        let key = try! library.subscribe(to: "https://uitest.queuecumber.dk/feed.xml", now: now)
        let clip = Bundle.main.url(forResource: "clip", withExtension: "m4a")!
        let video = Bundle.main.url(forResource: "clip-video", withExtension: "mp4")!
        let audioEpisodes = episodeTitles.enumerated().map { index, title in
            ParsedEpisode(
                guid: "uitest-\(index)",
                title: title,
                // First Episode is the newest, so it ranks first.
                publishedAt: now.addingTimeInterval(-Double(index + 1) * 3600),
                duration: 20,
                enclosure: Enclosure(url: clip, length: nil, mimeType: "audio/mp4"),
                summary: nil,
                // The second episode has its own artwork; the others use the show's.
                artworkURL: index == 1 ? URL(string: "https://uitest.queuecumber.dk/episode-art.png") : nil
            )
        }
        let videoEpisode = ParsedEpisode(
            guid: "uitest-video",
            title: "Video Episode",
            publishedAt: now.addingTimeInterval(-3600),
            duration: 20,
            enclosure: Enclosure(url: video, length: nil, mimeType: "video/mp4"),
            summary: nil
        )
        let feed = ParsedFeed(
            title: showTitle,
            author: "Queuecumber",
            artworkURL: URL(string: "https://uitest.queuecumber.dk/show-art.png"),
            podcastGUID: nil,
            episodes: videoOnly ? [videoEpisode] : audioEpisodes
        )
        try! library.apply(.updated(feed, Validators(), movedTo: nil), to: key, now: now)
        try! QueueMaintainer().rebuild(library: library, now: now)
        let artworkCache = FileManager.default.temporaryDirectory
            .appendingPathComponent("uitest-artwork-\(UUID().uuidString)", isDirectory: true)
        return AppModel(
            library: library,
            artwork: ArtworkStore(directory: artworkCache, source: BundledArtwork()),
            downloadsEnabled: false,
            syncAllowed: false
        )
    }
}

/// Serves the test artwork from the app bundle instead of the network.
struct BundledArtwork: ArtworkSource {
    func data(for url: URL, limit: Int) async throws -> Data {
        let name = url.deletingPathExtension().lastPathComponent
        guard let file = Bundle.main.url(forResource: name, withExtension: url.pathExtension) else {
            throw ArtworkError.badResponse
        }
        return try Data(contentsOf: file)
    }
}
