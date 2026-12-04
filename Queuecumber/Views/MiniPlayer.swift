// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The bar above the tabs: what's playing, play/pause, and a tap for the
/// full player.
struct MiniPlayer: View {
    @Environment(AppModel.self) private var model
    @State private var showingPlayer = false

    var body: some View {
        HStack(spacing: 12) {
            if let episode = model.playback.current {
                ArtworkView(url: model.artworkURL(for: episode), cornerRadius: 6)
                    .frame(width: 36, height: 36)
            }
            VStack(alignment: .leading, spacing: 2) {
                if let episode = model.playback.current {
                    Text(episode.title).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text(model.showTitle(episode.podcastKey)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text("Not Playing").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("miniPlayer.info")
            .accessibilityValue(UITestSeed.isActive ? model.debugStatus : "")
            .accessibilityAddTraits(.isButton)

            Button {
                model.skipBack()
            } label: {
                Image(systemName: "gobackward.\(Int(model.playbackSettings.skipBack))")
            }
            .accessibilityLabel("Back \(Int(model.playbackSettings.skipBack)) seconds")
            .disabled(model.playback.current == nil)

            Button {
                model.togglePlayPause()
            } label: {
                Image(systemName: model.playback.isPlaying ? "pause.fill" : "play.fill")
            }
            .accessibilityLabel(model.playback.isPlaying ? "Pause" : "Play")
            .accessibilityIdentifier("miniPlayer.playPause")
            .disabled(model.playback.current == nil)
        }
        .font(.title3)
        .padding(.horizontal)
        .contentShape(Rectangle())
        .onTapGesture { if model.playback.current != nil { showingPlayer = true } }
        .sheet(isPresented: $showingPlayer) { NowPlayingView() }
    }
}
