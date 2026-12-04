---
layout: page
title: Developers
permalink: /developers.html
---
<!-- This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/. -->

Queuecumber is open source under the [Mozilla Public License 2.0](https://github.com/tn8or/QueueCumber/blob/main/LICENSE). The code lives at [github.com/tn8or/QueueCumber](https://github.com/tn8or/QueueCumber).

## Architecture

How the app is put together, the data model, sync design and download rules: **[Architecture]({{ '/ARCHITECTURE.html' | relative_url }})**.

## Building

You need Xcode with the iOS 26 SDK or later, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
xcodegen
open Queuecumber.xcodeproj
```

The Xcode project is generated from `project.yml` and isn't checked in.

The non-UI code is a Swift package, `QueuecumberKit`, which you can test on its own:

```sh
swift test --package-path QueuecumberKit
```

## Project layout

| Path | What |
|---|---|
| `Queuecumber/` | The app: SwiftUI views, player, CarPlay |
| `QueuecumberKit/` | Feeds, storage, queue, downloads, sync, search, import |
| `design/` | Icon source artwork |
| `docs/` | This site (Jekyll, published by GitHub Pages) |

## Building your own copy

If you ship a fork, please:

- use your own bundle identifier, iCloud container and `DEVELOPMENT_TEAM` (in `project.yml`);
- register your own free [Podcast Index](https://api.podcastindex.org) API key and put it in a git-ignored `Secrets.xcconfig`. The repository contains no key: Podcast Index's terms don't allow keys in open-source projects, so the official builds get theirs at build time;
- change the `User-Agent` to your app's name.

## Contributing

- Every source file starts with the MPL 2.0 header; please add it to new files.
- No analytics, crash reporting or other third-party SDKs.
- Pull requests run the full test suite in CI. Branches in this repository build on the project's self-hosted Mac; pull requests from forks build on a GitHub-hosted runner, after a maintainer approves the run. Setting the repository variable `CI_RUNNER` to `github` sends every run to GitHub-hosted runners, for when the Mac is away.
