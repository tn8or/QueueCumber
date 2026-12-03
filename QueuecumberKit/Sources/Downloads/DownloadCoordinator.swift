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
/// again before they finish doesn't start them twice, even when two runs
/// overlap.
public enum DownloadCoordinator {
    @discardableResult
    public static func run(
        library: Library,
        queue: [String],
        settings: DownloadSettings,
        now: Date = Date()
    ) throws -> DownloadPlan {
        // Snapshot, plan and bookkeeping share one write transaction, so two
        // runs at the same time (a refresh and a queue edit, say) can't both
        // decide to start the same episode or act on a stale plan.
        try library.downloadTransaction { tx in
            let current = try snapshot(tx, queue: queue)
            let plan = DownloadPlanner.plan(current, settings: settings, now: now)

            try tx.updateDownloads(
                markUnwanted: plan.markUnwanted,
                clearUnwanted: plan.clearUnwanted,
                expire: plan.expire,
                remove: plan.remove
            )
            let existing = Dictionary(current.downloads.map { ($0.episodeKey, $0) }, uniquingKeysWith: { first, _ in first })
            for start in plan.start {
                // A retry keeps its attempt count, so the back-off grows.
                let previous = existing[start.episodeKey]
                try tx.saveDownload(DownloadRecord(
                    episodeKey: start.episodeKey,
                    state: .queued,
                    origin: start.origin,
                    requestedAt: previous?.requestedAt ?? now,
                    attempts: previous?.attempts ?? 0,
                    failedAt: previous?.failedAt
                ))
            }
            return plan
        }
    }

    static func snapshot(_ tx: DownloadTransaction, queue: [String]) throws -> DownloadSnapshot {
        let podcasts = try tx.allPodcasts()
        let downloads = try tx.downloads()

        var keys = Set(queue)
        keys.formUnion(downloads.map(\.episodeKey))
        var episodes = try tx.episodes(keys: keys)

        for show in podcasts where show.downloadPolicy == .always && show.unsubscribedAt == nil {
            let known = Set(episodes.map(\.key))
            episodes += try tx.episodes(of: show.key).filter { !known.contains($0.key) }
        }

        return DownloadSnapshot(
            podcasts: podcasts,
            episodes: episodes,
            queue: queue,
            completed: try tx.completedEpisodes(),
            downloads: downloads
        )
    }
}
