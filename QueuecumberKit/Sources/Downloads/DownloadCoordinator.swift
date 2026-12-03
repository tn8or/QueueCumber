// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Storage

/// Runs the planner against the library and records its decisions.
///
/// The caller (the app's download executor) then deletes the files of
/// `plan.expire` and `plan.remove` and hands `plan.start` to the background URLSession. Starts
/// are saved as `queued` records straight away, so running the coordinator
/// again before they finish doesn't start them twice.
public enum DownloadCoordinator {
    @discardableResult
    public static func run(
        library: Library,
        queue: [String],
        settings: DownloadSettings,
        now: Date = Date()
    ) throws -> DownloadPlan {
        let snapshot = try snapshot(library: library, queue: queue)
        let plan = DownloadPlanner.plan(snapshot, settings: settings, now: now)

        try library.updateDownloads(
            markUnwanted: plan.markUnwanted,
            clearUnwanted: plan.clearUnwanted,
            expire: plan.expire,
            remove: plan.remove
        )
        for start in plan.start {
            try library.saveDownload(DownloadRecord(episodeKey: start.episodeKey, state: .queued, origin: start.origin))
        }
        return plan
    }

    static func snapshot(library: Library, queue: [String]) throws -> DownloadSnapshot {
        let podcasts = try library.allPodcasts()
        let downloads = try library.downloads()

        var keys = Set(queue)
        keys.formUnion(downloads.map(\.episodeKey))
        var episodes = try library.episodes(keys: keys)

        for show in podcasts where show.downloadPolicy == .always && show.unsubscribedAt == nil {
            let known = Set(episodes.map(\.key))
            episodes += try library.episodes(of: show.key).filter { !known.contains($0.key) }
        }

        return DownloadSnapshot(
            podcasts: podcasts,
            episodes: episodes,
            queue: queue,
            completed: try library.completedEpisodes(),
            downloads: downloads
        )
    }
}
