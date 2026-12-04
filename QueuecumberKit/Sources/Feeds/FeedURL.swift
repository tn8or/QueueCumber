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
        guard var components = URLComponents(string: unwrapped(string)),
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
    /// "Not available securely" rather than as a network error.
    public static func wasUpgraded(_ string: String) -> Bool {
        let scheme = URLComponents(string: unwrapped(string))?.scheme?.lowercased()
        return scheme != nil && scheme != "https"
    }

    /// Rewrites a redirect target to https, or returns nil when it can't be
    /// made secure. Used for redirects during feed and episode downloads.
    ///
    /// - Parameter credentialHost: the host a private feed's login belongs
    ///   to. A redirect to any other host drops the `Authorization` header,
    ///   so the login is never sent to a third party.
    public static func secureRedirect(_ request: URLRequest, credentialHost: String? = nil) -> URLRequest? {
        guard let url = request.url,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: true)
        else { return nil }
        var secure = request
        switch components.scheme?.lowercased() {
        case "https":
            break
        case "http":
            components.scheme = "https"
            if components.port == 80 { components.port = nil }
            secure.url = components.url
            if secure.url == nil { return nil }
        default:
            return nil
        }
        if let credentialHost, components.host?.lowercased() != credentialHost.lowercased() {
            secure.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        return secure
    }

    // MARK: Private feeds

    /// The username and password in a feed address (`https://user:pass@host/feed`),
    /// as used by some paid feeds, or nil when there are none.
    public static func credentials(of url: URL) -> (user: String, password: String)? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let user = components.user, !user.isEmpty
        else { return nil }
        return (user, components.password ?? "")
    }

    /// The address without its username and password.
    public static func withoutCredentials(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.user = nil
        components.password = nil
        return components.url ?? url
    }

    /// A form of the address that is safe to log or show: scheme and host
    /// only. Private feeds carry their access token in the path, the query
    /// or the login, so none of those are ever included.
    public static func redacted(_ url: URL) -> String {
        guard let host = url.host() else { return "(feed)" }
        return "https://\(host)/…"
    }

    /// Trims whitespace and removes a pseudo-scheme prefix wrapped around a
    /// full address (`feed:https://…`, `pcast:http://…`, `itpc:https://…`).
    /// The `feed://host/…` form is left alone; `normalise` rewrites it.
    static func unwrapped(_ string: String) -> String {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["feed:", "pcast:", "itpc:"] where trimmed.lowercased().hasPrefix(prefix) {
            let rest = String(trimmed.dropFirst(prefix.count))
            let lower = rest.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                return rest
            }
        }
        return trimmed
    }
}
