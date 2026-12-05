// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Storage
import SwiftUI

/// The queue: tap to play, swipe or long press for more, pull to refresh.
struct UpNextView: View {
    @AppStorage(AccentChoice.storageKey) private var accent = AccentChoice.cucumber
    @Environment(AppModel.self) private var model
    @State private var addingShow = false

    var body: some View {
        let downloads = model.downloadStates(model.queue)
        List {
            ForEach(model.queue, id: \.key) { episode in
                let download = downloads[episode.key]?.state
                Button {
                    model.play(episode.key, from: .upNext)
                } label: {
                    EpisodeRow(
                        episode: episode,
                        show: model.showTitle(episode.podcastKey),
                        artwork: model.artworkURL(for: episode),
                        isCurrent: model.playback.current?.key == episode.key,
                        download: download
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("episode-\(episode.guid)")
                // Full swipe skips just this episode; the show isn't held against.
                .swipeActions(edge: .trailing) {
                    Button("Skip", systemImage: "forward") {
                        model.skipEpisode(episode.key)
                    }
                    .tint(.gray)
                    Button("Less", systemImage: "hand.thumbsdown", role: .destructive) {
                        model.removeFromQueue(episode.key)
                    }
                }
                .swipeActions(edge: .leading) {
                    Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                        model.addToQueue(episode.key, .next)
                    }
                    .tint(accent.color)
                }
                // A long press opens the menu; it never starts playback.
                .contextMenu {
                    UpNextMenu(episode: episode, download: download)
                }
            }
        }
        .overlay {
            if model.queue.isEmpty {
                ContentUnavailableView(
                    "Nothing queued",
                    systemImage: "list.bullet",
                    description: Text("Add a show, then pull down to check for episodes.")
                )
            }
        }
        .safeAreaInset(edge: .top) {
            if let problem = model.problem {
                Text(problem)
                    .font(.footnote)
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(.red.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal)
                    .accessibilityIdentifier("problem")
                    .onTapGesture { model.problem = nil }
            }
        }
        .refreshable { await model.refresh(force: true) }
        .navigationTitle("Up Next")
        .toolbar {
            Button("Add Show", systemImage: "plus") { addingShow = true }
        }
        .sheet(isPresented: $addingShow) { AddShowView() }
    }
}

struct EpisodeRow: View {
    let episode: Episode
    let show: String
    let artwork: URL?
    var isCurrent = false
    var download: DownloadState?
    var played = false

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: artwork, cornerRadius: 6)
                .frame(width: 56, height: 56)
            details
            if let download {
                DownloadBadge(state: download)
            }
        }
        .opacity(played ? 0.5 : 1)
        .padding(.vertical, 2)
        // The whole row is tappable, not just the text.
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(show)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(episode.title)
                .font(.body.weight(isCurrent ? .semibold : .regular))
                .lineLimit(2)
            HStack(spacing: 8) {
                if let published = episode.publishedAt {
                    Text(published, format: .relative(presentation: .named))
                }
                if let duration = episode.duration {
                    Text(Duration.seconds(duration), format: .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A small icon for an episode's download state.
struct DownloadBadge: View {
    let state: DownloadState

    var body: some View {
        switch state {
        case .done:
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(.tint)
                .accessibilityLabel("Downloaded")
        case .queued, .downloading:
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Downloading")
        case .failed:
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(.orange)
                .accessibilityLabel("Download failed")
        case .expired:
            EmptyView()
        }
    }
}

/// The long-press menu of an episode in Up Next.
private struct UpNextMenu: View {
    @Environment(AppModel.self) private var model
    let episode: Episode
    let download: DownloadState?

    var body: some View {
        Button("Play", systemImage: "play") { model.play(episode.key, from: .upNext) }
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
            model.addToQueue(episode.key, .next)
        }
        Button("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") {
            model.addToQueue(episode.key, .last)
        }
        Divider()
        if download == .done || download == .queued || download == .downloading {
            Button("Remove Download", systemImage: "trash") { model.deleteDownload(episode.key) }
        } else {
            Button("Download", systemImage: "arrow.down.circle") { model.download(episode.key) }
        }
        Button("Mark as Played", systemImage: "checkmark.circle") { model.markPlayed(episode.key, true) }
        Divider()
        Button("Skip This Episode", systemImage: "forward") { model.skipEpisode(episode.key) }
        Button("Less From This Show", systemImage: "hand.thumbsdown", role: .destructive) {
            model.removeFromQueue(episode.key)
        }
    }
}
