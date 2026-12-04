// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Foundation
import Storage

/// Lines the system's running transfers up with the download records.
///
/// The coordinator saves new downloads as `queued` records; this turns
/// every queued or downloading record without a running transfer into a
/// start (including ones left behind when the app was closed), and every
/// running transfer without such a record into a cancel (the rules removed
/// it).
public enum DownloadReconciler {
    public struct Actions: Equatable, Sendable {
        public var start: [String] = []
        public var cancel: [String] = []
    }

    public static func reconcile(records: [DownloadRecord], running: Set<String>) -> Actions {
        let wanted = records.filter { $0.state == .queued || $0.state == .downloading }
        let wantedKeys = Set(wanted.map(\.episodeKey))
        var actions = Actions()
        // Oldest request first, so the queue order the planner chose holds.
        actions.start = wanted
            .filter { !running.contains($0.episodeKey) }
            .sorted { ($0.requestedAt ?? .distantPast, $0.episodeKey) < ($1.requestedAt ?? .distantPast, $1.episodeKey) }
            .map(\.episodeKey)
        actions.cancel = running.subtracting(wantedKeys).sorted()
        return actions
    }

    /// The name a downloaded episode gets in the downloads folder. The
    /// extension matters: the player goes by it to recognise the format.
    public static func fileName(for episode: Episode) -> String {
        let digest = SHA256.hash(data: Data(episode.key.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(digest).\(fileExtension(url: episode.enclosureURL, mimeType: episode.mimeType))"
    }

    static let knownExtensions: Set<String> = ["mp3", "m4a", "m4b", "mp4", "m4v", "mov", "aac", "wav", "aiff", "caf", "flac", "opus", "ogg"]

    static func fileExtension(url: URL, mimeType: String?) -> String {
        let fromURL = url.pathExtension.lowercased()
        if knownExtensions.contains(fromURL) { return fromURL }
        switch mimeType?.lowercased() {
        case "audio/mp4", "audio/x-m4a", "audio/m4a": return "m4a"
        case "video/mp4": return "mp4"
        case "video/x-m4v": return "m4v"
        case "video/quicktime": return "mov"
        case "audio/aac", "audio/x-aac": return "aac"
        case "audio/ogg": return "ogg"
        case "audio/opus": return "opus"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/wav", "audio/x-wav": return "wav"
        default: return "mp3"
        }
    }
}
