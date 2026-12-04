// swift-tools-version: 6.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import PackageDescription

let package = Package(
    name: "QueuecumberKit",
    platforms: [.iOS("26.0"), .tvOS("26.0"), .macOS("26.0")],
    products: [
        .library(name: "Feeds", targets: ["Feeds"]),
        .library(name: "Storage", targets: ["Storage"]),
        .library(name: "Downloads", targets: ["Downloads"]),
        .library(name: "Refresh", targets: ["Refresh"]),
        .library(name: "Queue", targets: ["Queue"]),
        .library(name: "Playback", targets: ["Playback"]),
        .library(name: "Artwork", targets: ["Artwork"]),
        .library(name: "Sync", targets: ["Sync"]),
    ],
    dependencies: [
        // The only third-party dependency (MIT). See docs/ARCHITECTURE.md.
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.12.1"),
    ],
    targets: [
        .target(name: "Feeds"),
        .target(
            name: "Storage",
            dependencies: ["Feeds", .product(name: "GRDB", package: "GRDB.swift")]
        ),
        .target(
            name: "Downloads",
            dependencies: ["Storage"]
        ),
        .target(
            name: "Refresh",
            dependencies: ["Feeds", "Storage", "Queue"]
        ),
        .target(name: "Queue"),
        .target(
            name: "Playback",
            dependencies: ["Storage"]
        ),
        .target(name: "Artwork"),
        .target(
            name: "Sync",
            dependencies: ["Storage"]
        ),
        .testTarget(
            name: "SyncTests",
            dependencies: ["Sync", "Storage"]
        ),
        .testTarget(
            name: "ArtworkTests",
            dependencies: ["Artwork"]
        ),
        .testTarget(
            name: "FeedsTests",
            dependencies: ["Feeds"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "PlaybackTests",
            dependencies: ["Playback", "Storage", "Feeds"]
        ),
        .testTarget(
            name: "QueueTests",
            dependencies: ["Queue"]
        ),
        .testTarget(
            name: "StorageTests",
            dependencies: ["Storage", "Feeds"]
        ),
        .testTarget(
            name: "DownloadsTests",
            dependencies: ["Downloads", "Storage", "Feeds"]
        ),
        .testTarget(
            name: "RefreshTests",
            dependencies: ["Refresh", "Storage", "Feeds", "Queue"]
        ),
    ]
)
