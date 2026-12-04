// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Artwork

/// Serves one PNG (or fails) and counts the requests.
actor FakeArtworkSource: ArtworkSource {
    private(set) var requests: [URL] = []
    var failing = false
    let png: Data

    init(width: Int = 2000, height: Int = 1500) {
        png = Self.makePNG(width: width, height: height)
    }

    func setFailing(_ value: Bool) { failing = value }

    func data(for url: URL, limit: Int) async throws -> Data {
        requests.append(url)
        try await Task.sleep(for: .milliseconds(20))
        if failing { throw ArtworkError.badResponse }
        return png
    }

    static func makePNG(width: Int, height: Int) -> Data {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }
}

/// A clock tests can move.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ start: Date) { current = start }
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}

struct ArtworkStoreTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("artwork-\(UUID().uuidString)")
    let art = URL(string: "https://example.com/art.jpg")!

    @Test(arguments: [
        ("https://example.com/a.jpg", "https://example.com/a.jpg"),
        ("http://example.com/a.jpg", "https://example.com/a.jpg"),
        ("HTTP://example.com:80/a.jpg#x", "https://example.com/a.jpg"),
    ])
    func usesHTTPSOnly(input: String, expected: String) {
        #expect(ArtworkStore.secureURL(URL(string: input)!)?.absoluteString == expected)
    }

    @Test(arguments: ["ftp://example.com/a.jpg", "file:///tmp/a.jpg", "https://user:pass@example.com/a.jpg", "data:image/png;base64,AAAA"])
    func refusesEverythingElse(input: String) {
        #expect(ArtworkStore.secureURL(URL(string: input)!) == nil)
    }

    @Test func downloadsOnceAndScalesDown() async throws {
        let source = FakeArtworkSource()
        let store = ArtworkStore(directory: directory, source: source)
        #expect(store.cachedFile(for: art) == nil)

        let file = try #require(await store.file(for: art))
        #expect(store.cachedFile(for: art) == file)
        #expect(await store.file(for: art) == file)
        #expect(await source.requests.count == 1)

        let image = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == ArtworkStore.maxPixelSize)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 750)
    }

    @Test func httpAndHTTPSShareOneFile() async throws {
        let source = FakeArtworkSource()
        let store = ArtworkStore(directory: directory, source: source)
        _ = await store.file(for: URL(string: "http://example.com/art.jpg")!)
        #expect(await source.requests == [art])
        #expect(store.cachedFile(for: art) != nil)
    }

    @Test func simultaneousRequestsFetchOnce() async throws {
        let source = FakeArtworkSource()
        let store = ArtworkStore(directory: directory, source: source)
        let art = art
        let files = await withTaskGroup(of: URL?.self) { group in
            for _ in 0..<8 { group.addTask { await store.file(for: art) } }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(files.allSatisfy { $0 != nil })
        #expect(await source.requests.count == 1)
    }

    @Test func failuresWaitAnHourBeforeTryingAgain() async throws {
        let source = FakeArtworkSource()
        await source.setFailing(true)
        let clock = TestClock(Date(timeIntervalSince1970: 1_796_191_200))
        let store = ArtworkStore(directory: directory, source: source, clock: { clock.now })

        #expect(await store.file(for: art) == nil)
        clock.advance(59 * 60)
        #expect(await store.file(for: art) == nil)
        #expect(await source.requests.count == 1)

        await source.setFailing(false)
        clock.advance(60)
        #expect(await store.file(for: art) != nil)
        #expect(await source.requests.count == 2)
    }

    @Test func notAnImageIsNotStored() {
        let file = directory.appendingPathComponent("x.jpg")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(!ArtworkStore.writeScaled(Data("<html>".utf8), to: file))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}
