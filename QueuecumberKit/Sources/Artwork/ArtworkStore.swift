// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Where artwork comes from. The network in the app, a fake in tests.
public protocol ArtworkSource: Sendable {
    /// The image at `url`, at most `limit` bytes.
    func data(for url: URL, limit: Int) async throws -> Data
}

public enum ArtworkError: Error, Equatable, Sendable {
    case badResponse
    case tooLarge
}

/// Fetches artwork over https with no cookies, no cache and the same
/// minimal User-Agent as feeds.
public final class ArtworkFetcher: ArtworkSource {
    private let session: URLSession
    private let userAgent: String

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

    public func data(for url: URL, limit: Int) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        // Downloaded to a file rather than into memory, and cancelled as
        // soon as it passes the limit, so an oversized (or endless) image
        // costs neither memory nor much data.
        let guardrail = SizeLimit(limit: Int64(limit))
        let (file, response): (URL, URLResponse)
        do {
            (file, response) = try await session.download(for: request, delegate: guardrail)
        } catch {
            if guardrail.exceeded { throw ArtworkError.tooLarge }
            throw error
        }
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              http.url?.scheme == "https"
        else { throw ArtworkError.badResponse }
        let data = try Data(contentsOf: file)
        guard data.count <= limit else { throw ArtworkError.tooLarge }
        return data
    }
}

/// Cancels a download once it passes `limit` bytes, or as soon as the
/// server announces a larger size.
private final class SizeLimit: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let limit: Int64
    private let lock = NSLock()
    private var tripped = false

    init(limit: Int64) { self.limit = limit }

    var exceeded: Bool { lock.withLock { tripped } }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > limit || totalBytesExpectedToWrite > limit {
            lock.withLock { tripped = true }
            downloadTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

/// Downloads show and episode artwork once, scales it down and keeps it in
/// a cache folder, so lists and the lock screen don't fetch it again.
///
/// Only https is used: an http address is tried as https, and anything else
/// (or an address with a login in it) is skipped. A failed address is not
/// tried again for an hour.
public actor ArtworkStore {
    /// Longest side of a stored image, in pixels. Enough for the full player
    /// on a large iPhone at 3x and for the lock screen.
    public static let maxPixelSize = 1000
    public static let maxBytes = 10 * 1024 * 1024
    public static let retryAfter: TimeInterval = 3600

    public nonisolated let directory: URL
    private let source: any ArtworkSource
    private let clock: @Sendable () -> Date
    private var inFlight: [URL: Task<URL?, Never>] = [:]
    private var failedAt: [URL: Date] = [:]

    public init(
        directory: URL,
        source: any ArtworkSource,
        clock: @escaping @Sendable () -> Date = Date.init
    ) {
        self.directory = directory
        self.source = source
        self.clock = clock
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// The https address to fetch `url` from, or nil if it can't be fetched
    /// securely.
    public static func secureURL(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil
        else { return nil }
        components.scheme = "https"
        if components.port == 80 { components.port = nil }
        components.fragment = nil
        return components.url
    }

    /// The local file for `url` if it has already been downloaded.
    public nonisolated func cachedFile(for url: URL) -> URL? {
        guard let secure = Self.secureURL(url) else { return nil }
        let file = fileURL(for: secure)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// The local file for `url`, downloading it first if needed. Nil when
    /// it can't be fetched or isn't an image.
    public func file(for url: URL) async -> URL? {
        guard let secure = Self.secureURL(url) else { return nil }
        let file = fileURL(for: secure)
        if FileManager.default.fileExists(atPath: file.path) { return file }
        if let failed = failedAt[secure], clock().timeIntervalSince(failed) < Self.retryAfter { return nil }
        if let running = inFlight[secure] { return await running.value }

        let task = Task { await self.download(secure, to: file) }
        inFlight[secure] = task
        let result = await task.value
        inFlight[secure] = nil
        if result == nil {
            failedAt[secure] = clock()
        } else {
            failedAt[secure] = nil
        }
        return result
    }

    /// Deletes everything downloaded.
    public func removeAll() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        failedAt = [:]
    }

    private nonisolated func fileURL(for secureURL: URL) -> URL {
        let digest = SHA256.hash(data: Data(secureURL.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name).appendingPathExtension("jpg")
    }

    private func download(_ url: URL, to file: URL) async -> URL? {
        guard let data = try? await source.data(for: url, limit: Self.maxBytes),
              data.count <= Self.maxBytes,
              Self.writeScaled(data, to: file)
        else { return nil }
        return file
    }

    /// Scales the image down to `maxPixelSize` and saves it as JPEG.
    static func writeScaled(_ data: Data, to file: URL) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return false }

        let temporary = file.deletingLastPathComponent()
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("tmp")
        guard let destination = CGImageDestinationCreateWithURL(
            temporary as CFURL, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return false }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: temporary)
            return false
        }
        do {
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: temporary, to: file)
            return true
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            return FileManager.default.fileExists(atPath: file.path)
        }
    }
}
