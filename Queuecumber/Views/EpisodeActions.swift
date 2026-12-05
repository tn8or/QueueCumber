// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Storage
import SwiftUI

/// Swipe actions and a long-press menu for an episode outside Up Next:
/// queue it, download it, mark it played.
struct EpisodeActions: ViewModifier {
    @Environment(AppModel.self) private var model
    @AppStorage(AccentChoice.storageKey) private var accent = AccentChoice.cucumber
    let episode: Episode
    let download: DownloadState?
    let played: Bool
    /// Where the list is, for the listening history.
    let source: ListeningSource

    private var isDownloaded: Bool { download == .done || download == .queued || download == .downloading }

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading) {
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    model.addToQueue(episode.key, .next)
                }
                .tint(accent.color)
                Button("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") {
                    model.addToQueue(episode.key, .last)
                }
                .tint(.indigo)
            }
            .swipeActions(edge: .trailing) {
                downloadButton
            }
            .contextMenu {
                Button("Play", systemImage: "play") { model.play(episode.key, from: source) }
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    model.addToQueue(episode.key, .next)
                }
                Button("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") {
                    model.addToQueue(episode.key, .last)
                }
                downloadButton
                if played {
                    Button("Mark as Unplayed", systemImage: "circle") { model.markPlayed(episode.key, false) }
                } else {
                    Button("Mark as Played", systemImage: "checkmark.circle") { model.markPlayed(episode.key, true) }
                }
            }
    }

    @ViewBuilder private var downloadButton: some View {
        if isDownloaded {
            Button("Remove Download", systemImage: "trash", role: .destructive) {
                model.deleteDownload(episode.key)
            }
        } else {
            Button("Download", systemImage: "arrow.down.circle") {
                model.download(episode.key)
            }
            .tint(.green)
        }
    }
}

extension View {
    func episodeActions(_ episode: Episode, download: DownloadState?, played: Bool, source: ListeningSource) -> some View {
        modifier(EpisodeActions(episode: episode, download: download, played: played, source: source))
    }
}
