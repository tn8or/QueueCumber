// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Feeds
import Foundation
import Storage
import Testing
@testable import Downloads

struct DownloadExecutionTests {
    private let now = Date(timeIntervalSince1970: 1_796_191_200)

    private func record(_ key: String, _ state: DownloadState, requested offset: TimeInterval = 0) -> DownloadRecord {
        DownloadRecord(episodeKey: key, state: state, origin: .auto, requestedAt: now.addingTimeInterval(offset))
    }

    @Test func startsQueuedRecordsWithoutATransferAndCancelsTheRest() {
        let records = [
            record("b", .queued, requested: 10),
            record("a", .queued, requested: 0),
            record("c", .downloading),
            record("d", .done),
            record("e", .failed),
        ]
        let actions = DownloadReconciler.reconcile(records: records, running: ["c", "gone"])
        #expect(actions.start == ["a", "b"])
        #expect(actions.cancel == ["gone"])
    }

    @Test func aDownloadingRecordWhoseTransferVanishedIsStartedAgain() {
        let actions = DownloadReconciler.reconcile(records: [record("a", .downloading)], running: [])
        #expect(actions.start == ["a"])
    }

    @Test(arguments: [
        ("https://cdn.example.com/ep.MP3?token=x", "audio/mpeg", "mp3"),
        ("https://cdn.example.com/ep", "audio/x-m4a", "m4a"),
        ("https://cdn.example.com/download", "video/mp4", "mp4"),
        ("https://cdn.example.com/ep.php", nil, "mp3"),
    ] as [(String, String?, String)])
    func fileNamesKeepAPlayableExtension(url: String, mimeType: String?, expected: String) {
        #expect(DownloadReconciler.fileExtension(url: URL(string: url)!, mimeType: mimeType) == expected)
    }

    @Test func finishingAndFailingOnlyApplyWhileInFlight() throws {
        let library = try Library.inMemory()
        let show = try library.subscribe(to: "https://example.com/feed", now: now)
        let feed = ParsedFeed(
            title: "Show", author: nil, artworkURL: nil, podcastGUID: nil,
            episodes: (0..<3).map { index in
                ParsedEpisode(
                    guid: "ep-\(index)", title: "Episode \(index)", publishedAt: now, duration: 60,
                    enclosure: Enclosure(url: URL(string: "https://cdn.example.com/\(index).mp3")!, length: nil, mimeType: "audio/mpeg"),
                    summary: nil
                )
            }
        )
        try library.apply(.updated(feed, Validators(), movedTo: nil), to: show, now: now)
        let keys = (0..<3).map { Keys.episodeKey(podcastKey: show, guid: "ep-\($0)") }
        for key in keys { try library.saveDownload(record(key, .queued)) }

        try library.markDownloading(keys[0])
        #expect(try library.download(keys[0])?.state == .downloading)
        #expect(try library.finishDownload(keys[0], file: "a.mp3", bytes: 1000, at: now))
        #expect(try library.downloadedFile(keys[0]) == "a.mp3")

        try library.failDownload(keys[1], at: now)
        try library.failDownload(keys[1], at: now) // already failed: no second count
        #expect(try library.download(keys[1])?.state == .failed)
        #expect(try library.download(keys[1])?.attempts == 1)
        #expect(try library.downloadedFile(keys[1]) == nil)

        // Removed by the rules while downloading: the result is dropped.
        try library.updateDownloads(markUnwanted: [:], clearUnwanted: [], expire: [], remove: [keys[2]])
        #expect(try !library.finishDownload(keys[2], file: "c.mp3", bytes: 1000, at: now))
        #expect(try library.download(keys[2]) == nil)
    }

    @Test func settingsSurviveBeingSaved() throws {
        let settings = DownloadSettings(autoDownload: false, capBytes: 2_000_000_000, keepManualDays: 7, wifiOnly: false)
        let decoded = try JSONDecoder().decode(DownloadSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
        #expect(DownloadSettings().wifiOnly)
    }
}
