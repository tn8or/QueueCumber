// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import GRDB

/// What the download executor records as a transfer runs. Each step only
/// applies while the record is still queued or downloading: if the rules
/// removed or expired it in the meantime, the result is dropped (and the
/// caller deletes the file it got).
extension Library {
    private static let inFlight = [DownloadState.queued, .downloading]

    /// The transfer has been handed to the system.
    public func markDownloading(_ episodeKey: String) throws {
        try db.write { db in
            try db.execute(
                sql: "UPDATE download SET state = ? WHERE episodeKey = ? AND state IN (?, ?)",
                arguments: [DownloadState.downloading, episodeKey, DownloadState.queued, DownloadState.downloading]
            )
        }
    }

    /// The file is in the downloads folder. Returns false when the download
    /// is no longer wanted, so the caller deletes the file.
    @discardableResult
    public func finishDownload(_ episodeKey: String, file: String, bytes: Int64, at date: Date) throws -> Bool {
        try db.write { db in
            guard var record = try DownloadRecord.fetchOne(db, key: episodeKey),
                  Self.inFlight.contains(record.state)
            else { return false }
            record.state = .done
            record.localFile = file
            record.bytes = bytes
            record.finishedAt = date
            record.failedAt = nil
            try record.update(db)
            return true
        }
    }

    /// The transfer failed. The rules retry it after a back-off.
    public func failDownload(_ episodeKey: String, at date: Date) throws {
        try db.write { db in
            guard var record = try DownloadRecord.fetchOne(db, key: episodeKey),
                  Self.inFlight.contains(record.state)
            else { return }
            record.state = .failed
            record.attempts += 1
            record.failedAt = date
            try record.update(db)
        }
    }

    /// The downloaded file for an episode, by name, if it has finished.
    public func downloadedFile(_ episodeKey: String) throws -> String? {
        try db.read { db in
            try DownloadRecord.fetchOne(db, key: episodeKey).flatMap { $0.state == .done ? $0.localFile : nil }
        }
    }
}
