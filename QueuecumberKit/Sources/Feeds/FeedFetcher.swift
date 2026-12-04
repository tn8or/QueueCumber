// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization

/// HTTP validators from the last successful fetch, sent back as
/// `If-None-Match` / `If-Modified-Since` so unchanged feeds cost a 304.
public struct Validators: Equatable, Sendable {
    public var etag: String?
    public var lastModified: String?

    public init(etag: String? = nil, lastModified: String? = nil) {
        self.etag = etag
        self.lastModified = lastModified
    }
}

public enum FetchResult: Equatable, Sendable {
    /// The feed changed. `movedTo` is set when every redirect on the way was
    /// permanent (301/308), so the stored feed address should be updated.
    case updated(ParsedFeed, Validators, movedTo: URL?)
    case notModified
}

public enum FeedFetchError: Error, Equatable, Sendable {
    /// The feed was given as http:// and can't be reached over https.
    /// Shown to the user as "Not available securely".
    case insecureOnly
    case httpStatus(Int)
    case parse(FeedParseError)
    /// Any other transport failure, as a `URLError.Code` raw value.
    case network(Int)
}

/// Whether a fetch may use cellular or other expensive networks
/// (the "Wi-Fi only" setting).
public struct NetworkPolicy: Equatable, Sendable {
    public var wifiOnly: Bool
    public init(wifiOnly: Bool) { self.wifiOnly = wifiOnly }
}

/// Fetches feeds over https only, with no cookies, no cache and a minimal
/// User-Agent, as described in ARCHITECTURE.md.
public final class FeedFetcher: Sendable {
    private let session: URLSession
    private let userAgent: String

    /// - Parameter configuration: override for tests; defaults to an
    ///   ephemeral configuration.
    public init(appVersion: String, configuration: URLSessionConfiguration = .ephemeral) {
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        session = URLSession(configuration: configuration)
        userAgent = "Queuecumber/\(appVersion)"
    }

    /// Fetches `feedURL` (already normalised to https).
    /// - Parameter upgradedFromHTTP: the user's original address was http://,
    ///   so a TLS or connection failure means the feed is insecure-only.
    public func fetch(
        _ feedURL: URL,
        validators: Validators = Validators(),
        upgradedFromHTTP: Bool = false,
        policy: NetworkPolicy = NetworkPolicy(wifiOnly: false)
    ) async throws(FeedFetchError) -> FetchResult {
        // A login in the address is sent as Basic auth, never in the URL, and
        // only to the feed's own host (see `RedirectTracker`).
        let credentials = FeedURL.credentials(of: feedURL)
        var request = URLRequest(url: credentials == nil ? feedURL : FeedURL.withoutCredentials(feedURL))
        if let credentials {
            let token = Data("\(credentials.user):\(credentials.password)".utf8).base64EncodedString()
            request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        }
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/rss+xml, application/xml;q=0.9, text/xml;q=0.8, */*;q=0.1", forHTTPHeaderField: "Accept")
        if let etag = validators.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let lastModified = validators.lastModified { request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }
        request.allowsCellularAccess = !policy.wifiOnly
        request.allowsExpensiveNetworkAccess = !policy.wifiOnly

        let redirects = RedirectTracker(credentialHost: credentials == nil ? nil : feedURL.host())
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: redirects)
        } catch let error as URLError {
            throw Self.classify(error.code, upgradedFromHTTP: upgradedFromHTTP)
        } catch {
            throw .network(URLError.Code.unknown.rawValue)
        }

        guard let http = response as? HTTPURLResponse else { throw .network(URLError.Code.badServerResponse.rawValue) }
        switch http.statusCode {
        case 304:
            return .notModified
        case 200..<300:
            let feed: ParsedFeed
            do { feed = try FeedParser.parse(data) } catch let error as FeedParseError { throw .parse(error) } catch { throw .parse(.notAFeed) }
            let newValidators = Validators(
                etag: http.value(forHTTPHeaderField: "ETag"),
                lastModified: http.value(forHTTPHeaderField: "Last-Modified")
            )
            return .updated(feed, newValidators, movedTo: Self.movedTarget(redirects.permanentTarget, from: feedURL))
        default:
            throw .httpStatus(http.statusCode)
        }
    }

    /// Where a feed moved to, as an address to store. A private feed keeps
    /// its login only when it moved within the same host; a move to another
    /// host isn't followed, because the login can't go with it.
    static func movedTarget(_ target: URL?, from feedURL: URL) -> URL? {
        guard let target, let credentials = FeedURL.credentials(of: feedURL) else { return target }
        guard target.host()?.lowercased() == feedURL.host()?.lowercased(),
              var components = URLComponents(url: target, resolvingAgainstBaseURL: false)
        else { return nil }
        components.user = credentials.user
        components.password = credentials.password
        return components.url
    }

    static func classify(_ code: URLError.Code, upgradedFromHTTP: Bool) -> FeedFetchError {
        let insecureSigns: Set<URLError.Code> = [
            .secureConnectionFailed,
            .serverCertificateUntrusted,
            .serverCertificateHasBadDate,
            .serverCertificateNotYetValid,
            .serverCertificateHasUnknownRoot,
            .cannotConnectToHost,
            .appTransportSecurityRequiresSecureConnection,
        ]
        if upgradedFromHTTP && insecureSigns.contains(code) { return .insecureOnly }
        return .network(code.rawValue)
    }
}

/// Keeps redirects on https and remembers whether they were all permanent.
final class RedirectTracker: NSObject, URLSessionTaskDelegate, Sendable {
    private struct State {
        var target: URL?
        var allPermanent = true
    }

    private let state = Mutex(State())
    private let credentialHost: String?

    init(credentialHost: String? = nil) {
        self.credentialHost = credentialHost
        super.init()
    }

    var permanentTarget: URL? {
        state.withLock { $0.allPermanent ? $0.target : nil }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        let secure = FeedURL.secureRedirect(request, credentialHost: credentialHost)
        state.withLock {
            $0.target = secure?.url
            if ![301, 308].contains(response.statusCode) { $0.allPermanent = false }
        }
        return secure
    }
}
