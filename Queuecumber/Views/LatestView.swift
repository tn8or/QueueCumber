// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// New episodes from every show, newest first. Tap to play; swipe to queue
/// or download.
struct LatestView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let episodes = model.latestEpisodes()
        let downloads = model.downloadStates(episodes)
        List(episodes, id: \.key) { episode in
            let played = model.isPlayed(episode.key)
            Button {
                model.play(episode.key, from: .latest)
            } label: {
                EpisodeRow(
                    episode: episode,
                    show: model.showTitle(episode.podcastKey),
                    artwork: model.artworkURL(for: episode),
                    isCurrent: model.playback.current?.key == episode.key,
                    download: downloads[episode.key]?.state,
                    played: played
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("latest-\(episode.guid)")
            .episodeActions(episode, download: downloads[episode.key]?.state, played: played, source: .latest)
        }
        .overlay {
            if episodes.isEmpty {
                ContentUnavailableView(
                    "No episodes yet",
                    systemImage: "clock",
                    description: Text("New episodes from your shows show up here.")
                )
            }
        }
        .refreshable { await model.refresh(force: true) }
        .navigationTitle("Latest")
    }
}
