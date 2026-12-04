// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import GRDB

/// Things the user does by hand from the Latest and Library screens.
extension Library {
    public enum QueuePlacement: Sendable {
        /// Right after the episode at the top (usually the one playing).
        case next
        /// At the end.
        case last
    }

    /// Puts an episode in the queue by hand, or moves it if it's already
    /// there. It becomes a manual entry, so the ranking leaves it in place.
    public func addToQueue(_ episodeKey: String, _ placement: QueuePlacement) throws {
        try db.write { db in
            if let existing = try QueueEntry.fetchOne(db, key: episodeKey) {
                try existing.delete(db)
                try db.execute(
                    sql: "UPDATE queueEntry SET position = position - 1 WHERE position > ?",
                    arguments: [existing.position]
                )
            }
            let count = try QueueEntry.fetchCount(db)
            let position = switch placement {
            case .next: min(1, count)
            case .last: count
            }
            try db.execute(
                sql: "UPDATE queueEntry SET position = position + 1 WHERE position >= ?",
                arguments: [position]
            )
            try QueueEntry(episodeKey: episodeKey, position: position, origin: .manual).insert(db)
        }
    }

    /// Asks for an episode to be downloaded by hand. A failed or expired
    /// download starts over with a fresh attempt count; one that is already
    /// done or under way is left alone.
    public func requestDownload(_ episodeKey: String, now: Date = Date()) throws {
        try db.write { db in
            if let record = try DownloadRecord.fetchOne(db, key: episodeKey),
               [.queued, .downloading, .done].contains(record.state) {
                return
            }
            try DownloadRecord(
                episodeKey: episodeKey, state: .queued, origin: .manual, requestedAt: now
            ).save(db)
        }
    }

    /// Deletes a download by hand. Returns the file name to delete, if it
    /// had finished. The record stays as `expired`, so the rules don't
    /// download it straight back while it's still in the top of the queue;
    /// a running transfer is cancelled on the next download run.
    @discardableResult
    public func deleteDownload(_ episodeKey: String) throws -> String? {
        try db.write { db in
            guard var record = try DownloadRecord.fetchOne(db, key: episodeKey),
                  record.state != .expired
            else { return nil }
            let file = record.localFile
            record.state = .expired
            record.localFile = nil
            record.bytes = nil
            record.unwantedSince = nil
            try record.update(db)
            return file
        }
    }

    /// Episodes of one show with their download records, for the show page.
    public func downloadStates(_ episodeKeys: some Collection<String>) throws -> [String: DownloadRecord] {
        guard !episodeKeys.isEmpty else { return [:] }
        return try db.read { db in
            let records = try DownloadRecord.fetchAll(db, keys: Array(episodeKeys))
            return Dictionary(records.map { ($0.episodeKey, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }
}
