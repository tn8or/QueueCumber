<p align="center"><img src="design/icon.svg" width="160" alt="Queuecumber icon: a cucumber slice with a play button at its centre"></p>

# Queuecumber

A privacy-first podcast player for iPhone that learns what you like and builds your queue for you, without telling anyone.

## What it does

- **Builds your queue automatically.** New episodes are ranked by what you actually listen to: shows you finish move up, shows you skip move down. You can reorder or remove anything, and those changes feed back into the ranking. Autoplay is a toggle.
- **Works in the car.** Full CarPlay support, so the queue is ready when you start driving.
- **Looks at home on iOS.** A native SwiftUI interface in the spirit of Apple Podcasts: Up Next, latest episodes across all shows, and your subscriptions sorted A–Z or by newest episode.
- **Brings your shows along.** Import your subscriptions from Apple Podcasts or any OPML file.

## Privacy promise

- **No telemetry.** No analytics, no crash-reporting SDKs, no third-party SDKs at all.
- **Your history stays yours.** Listening history and ranking live on your device.
- **Sync is optional.** Turn on iCloud sync to share your library across your devices. It uses your own private iCloud database, which the developer cannot read. Turn it off and everything stays on the phone.
- **Wi-Fi only, if you want.** A single switch keeps sync and downloads off mobile data.
- **Open source**, so you can check all of the above.

The only network traffic is fetching the feeds and episodes you subscribe to, podcast search, and (if enabled) iCloud sync.

## Status

Early development. Nothing to install yet.

## Building

Requires Xcode with the iOS 26 SDK or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
xcodegen
open Queuecumber.xcodeproj
```

The Xcode project is generated from `project.yml` and is not checked in.

## Licence

[Mozilla Public License 2.0](LICENSE). Every source file carries the MPL header; please add it to new files too.
