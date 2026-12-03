// swift-tools-version: 6.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import PackageDescription

let package = Package(
    name: "QueuecumberKit",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [
        .library(name: "Feeds", targets: ["Feeds"]),
    ],
    targets: [
        .target(name: "Feeds"),
        .testTarget(
            name: "FeedsTests",
            dependencies: ["Feeds"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
