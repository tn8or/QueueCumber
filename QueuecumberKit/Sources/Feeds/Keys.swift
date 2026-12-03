// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Foundation

/// Deterministic identifiers, so every device derives the same keys for the
/// same show and episode without having to sync episodes (see ARCHITECTURE.md).
public enum Keys {
    /// SHA-256 of the normalised feed URL, as lower-case hex.
    public static func podcastKey(feedURL: URL) -> String {
        sha256Hex(feedURL.absoluteString)
    }

    /// The podcast key and the SHA-256 of the episode's GUID, joined by ":".
    public static func episodeKey(podcastKey: String, guid: String) -> String {
        "\(podcastKey):\(sha256Hex(guid))"
    }

    static func sha256Hex(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}
