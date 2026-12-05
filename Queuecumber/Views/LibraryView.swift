// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Storage
import SwiftUI

/// Your shows, your downloads and the settings.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var addingShow = false
    @State private var showingSettings = false

    var body: some View {
        let shows = model.subscriptions()
        List {
            Section {
                NavigationLink {
                    DownloadsView()
                } label: {
                    Label("Downloads", systemImage: "arrow.down.circle")
                }
                .accessibilityIdentifier("library.downloads")
            }
            Section("Shows") {
                ForEach(shows, id: \.key) { show in
                    NavigationLink {
                        ShowView(podcastKey: show.key)
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(url: show.artworkURL, cornerRadius: 6)
                                .frame(width: 48, height: 48)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(show.title).lineLimit(2)
                                if let author = show.author {
                                    Text(author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                    }
                    .accessibilityIdentifier("show-\(show.title)")
                }
            }
        }
        .overlay {
            if shows.isEmpty {
                ContentUnavailableView(
                    "No shows yet",
                    systemImage: "square.stack",
                    description: Text("Tap + to add a show by its feed address.")
                )
            }
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Settings", systemImage: "gearshape") { showingSettings = true }
                    .accessibilityIdentifier("library.settings")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add Show", systemImage: "plus") { addingShow = true }
            }
        }
        .sheet(isPresented: $addingShow) { AddShowView() }
        .sheet(isPresented: $showingSettings) { SettingsView() }
    }
}

/// One show: its settings and its episodes.
struct ShowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let podcastKey: String
    @State private var confirmingUnsubscribe = false

    var body: some View {
        if let show = model.podcast(podcastKey) {
            content(show)
        } else {
            ContentUnavailableView("Show not found", systemImage: "questionmark.square.dashed")
        }
    }

    private func content(_ show: Podcast) -> some View {
        let episodes = model.episodes(of: podcastKey)
        let downloads = model.downloadStates(episodes)
        return List {
            Section {
                HStack(spacing: 16) {
                    ArtworkView(url: show.artworkURL, cornerRadius: 10)
                        .frame(width: 100, height: 100)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(show.title).font(.headline)
                        if let author = show.author {
                            Text(author).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .listRowBackground(Color.clear)
            }

            Section {
                Picker("Downloads", selection: Binding(
                    get: { show.downloadPolicy },
                    set: { model.setDownloadPolicy($0, for: podcastKey) }
                )) {
                    Text("Follow the queue").tag(DownloadPolicy.followQueue)
                    Text("Always").tag(DownloadPolicy.always)
                    Text("Never").tag(DownloadPolicy.never)
                }
                if show.downloadPolicy == .always {
                    Stepper(
                        "Keep the newest \(show.alwaysMaxEpisodes)",
                        value: Binding(
                            get: { show.alwaysMaxEpisodes },
                            set: { model.setDownloadPolicy(.always, maxEpisodes: $0, for: podcastKey) }
                        ),
                        in: 1...20
                    )
                }
                Picker("Speed", selection: Binding(
                    get: { show.playbackSpeed },
                    set: { model.setSpeed($0, for: podcastKey) }
                )) {
                    ForEach(NowPlayingView.speeds, id: \.self) { speed in
                        Text(NowPlayingView.format(speed)).tag(speed)
                    }
                }
            } footer: {
                Text(footer(for: show.downloadPolicy))
            }

            Section("Episodes") {
                ForEach(episodes, id: \.key) { episode in
                    let played = model.isPlayed(episode.key)
                    Button {
                        model.play(episode.key, from: .show)
                    } label: {
                        EpisodeRow(
                            episode: episode,
                            show: show.title,
                            artwork: model.artworkURL(for: episode),
                            isCurrent: model.playback.current?.key == episode.key,
                            download: downloads[episode.key]?.state,
                            played: played
                        )
                    }
                    .buttonStyle(.plain)
                    .episodeActions(episode, download: downloads[episode.key]?.state, played: played, source: .show)
                }
            }

            Section {
                Button("Unsubscribe", role: .destructive) { confirmingUnsubscribe = true }
            }
        }
        .navigationTitle(show.title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh(force: true) }
        .confirmationDialog(
            "Unsubscribe from \(show.title)?",
            isPresented: $confirmingUnsubscribe,
            titleVisibility: .visible
        ) {
            Button("Unsubscribe", role: .destructive) {
                model.unsubscribe(podcastKey)
                dismiss()
            }
        } message: {
            Text("Its episodes leave Up Next. Downloads are deleted after 24 hours.")
        }
    }

    private func footer(for policy: DownloadPolicy) -> String {
        switch policy {
        case .followQueue: String(localized: "Episodes are downloaded when they're near the top of Up Next.")
        case .always: String(localized: "The newest episodes are always downloaded, queued or not.")
        case .never: String(localized: "Nothing is downloaded automatically. You can still download by hand.")
        }
    }
}

/// Everything downloaded or downloading, and the space it takes.
struct DownloadsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = model.downloadedEpisodes()
        List {
            Section {
                LabeledContent("Space used") {
                    Text(model.downloadedBytes(), format: .byteCount(style: .file))
                }
                LabeledContent("Limit") {
                    Text(model.downloadSettings.capBytes, format: .byteCount(style: .file))
                }
            }
            Section {
                ForEach(items, id: \.episode.key) { item in
                    EpisodeRow(
                        episode: item.episode,
                        show: model.showTitle(item.episode.podcastKey),
                        artwork: model.artworkURL(for: item.episode),
                        download: item.record.state
                    )
                    .swipeActions {
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            model.deleteDownload(item.episode.key)
                        }
                    }
                }
            }
        }
        .overlay {
            if items.isEmpty {
                ContentUnavailableView(
                    "No downloads",
                    systemImage: "arrow.down.circle",
                    description: Text("Episodes near the top of Up Next are downloaded on Wi-Fi.")
                )
            }
        }
        .navigationTitle("Downloads")
    }
}
