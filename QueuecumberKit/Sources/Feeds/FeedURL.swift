// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

public enum FeedURLError: Error, Equatable, Sendable {
    case invalid
    case unsupportedScheme(String)
}

/// Feed address handling. Queuecumber never fetches over cleartext:
/// `http://` and the podcast pseudo-schemes are rewritten to `https://`.
public enum FeedURL {
    /// Returns the canonical form of a feed address: https, lower-case host,
    /// no default port, no fragment, and at least a "/" path.
    ///
    /// Two addresses that normalise to the same URL are treated as the same
    /// feed, so the result is also the input to `Keys.podcastKey(feedURL:)`.
    public static func normalise(_ string: String) throws -> URL {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty
        else { throw FeedURLError.invalid }

        guard ["https", "http", "feed", "itpc", "pcast"].contains(scheme) else {
            throw FeedURLError.unsupportedScheme(scheme)
        }
        components.scheme = "https"
        components.host = host.lowercased()
        if components.port == 443 || components.port == 80 {
            components.port = nil
        }
        components.fragment = nil
        if components.path.isEmpty {
            components.path = "/"
        }
        guard let url = components.url else { throw FeedURLError.invalid }
        return url
    }

    /// True when `normalise` had to upgrade the address from a cleartext
    /// scheme. A failure to reach such a feed over https is reported as
    /// "only available insecurely" rather than as a network error.
    public static func wasUpgraded(_ string: String) -> Bool {
        let scheme = URLComponents(string: string.trimmingCharacters(in: .whitespacesAndNewlines))?.scheme?.lowercased()
        return scheme != nil && scheme != "https"
    }

    /// Rewrites a redirect target to https, or returns nil when it can't be
    /// made secure. Used for redirects during feed and episode downloads.
    public static func secureRedirect(_ request: URLRequest) -> URLRequest? {
        guard let url = request.url,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: true)
        else { return nil }
        switch components.scheme?.lowercased() {
        case "https":
            return request
        case "http":
            components.scheme = "https"
            if components.port == 80 { components.port = nil }
            var secure = request
            secure.url = components.url
            return secure.url == nil ? nil : secure
        default:
            return nil
        }
    }
}
