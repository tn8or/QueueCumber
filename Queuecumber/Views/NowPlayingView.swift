// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVKit
import Playback
import SwiftUI

/// The full player: progress, skip buttons, speed and sleep timer.
struct NowPlayingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @Environment(\.verticalSizeClass) private var verticalSizeClass

    static let speeds: [Double] = [0.8, 1.0, 1.2, 1.5, 1.75, 2.0, 2.5, 3.0]

    private var showsVideo: Bool { model.playback.current?.isVideo == true }

    var body: some View {
        Group {
            if showsVideo && verticalSizeClass == .compact {
                // Phone turned sideways: just the picture, edge to edge.
                VideoSurface(player: model.engine.player)
                    .ignoresSafeArea()
                    .background(.black)
                    .statusBarHidden()
                    .accessibilityIdentifier("nowPlaying.fullScreenVideo")
            } else {
                player
            }
        }
        .onAppear { OrientationLock.allowLandscape(showsVideo) }
        .onChange(of: showsVideo) { _, video in OrientationLock.allowLandscape(video) }
        .onDisappear { OrientationLock.allowLandscape(false) }
    }

    private var player: some View {
        NavigationStack {
            VStack(spacing: 24) {
                if let episode = model.playback.current {
                    if episode.isVideo {
                        VideoSurface(player: model.engine.player)
                            .aspectRatio(16 / 9, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else {
                        ArtworkView(url: model.artworkURL(for: episode), cornerRadius: 16)
                            .frame(maxWidth: 320)
                            .frame(maxWidth: .infinity)
                            .shadow(radius: 8, y: 4)
                    }

                    VStack(spacing: 4) {
                        Text(episode.title).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                            .accessibilityIdentifier("nowPlaying.title")
                        Text(model.showTitle(episode.podcastKey)).foregroundStyle(.secondary)
                    }

                    ProgressSection()

                    HStack(spacing: 40) {
                        Button { model.skipBack() } label: { Image(systemName: "gobackward.\(Int(model.playbackSettings.skipBack))") }
                            .accessibilityLabel("Back \(Int(model.playbackSettings.skipBack)) seconds")
                        Button { model.togglePlayPause() } label: {
                            Image(systemName: model.playback.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 64))
                        }
                        .accessibilityLabel(model.playback.isPlaying ? "Pause" : "Play")
                        .accessibilityIdentifier("nowPlaying.playPause")
                        Button { model.skipForward() } label: { Image(systemName: "goforward.\(Int(model.playbackSettings.skipForward))") }
                            .accessibilityLabel("Forward \(Int(model.playbackSettings.skipForward)) seconds")
                            .accessibilityIdentifier("nowPlaying.skipForward")
                    }
                    .font(.title)

                    HStack {
                        speedMenu
                        Spacer()
                        sleepMenu
                        Spacer()
                        Button("Next Episode", systemImage: "forward.end") { model.skipToNextEpisode() }
                            .labelStyle(.iconOnly)
                    }
                    .font(.body)
                } else {
                    ContentUnavailableView("Not Playing", systemImage: "play.slash")
                }
                Spacer(minLength: 0)
            }
            .padding()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "chevron.down") { dismiss() }
                        .accessibilityIdentifier("nowPlaying.close")
                }
            }
        }
    }

    private var speedMenu: some View {
        Menu {
            ForEach(Self.speeds, id: \.self) { speed in
                Button {
                    model.setSpeed(speed)
                } label: {
                    if speed == model.playback.speed {
                        Label(Self.format(speed), systemImage: "checkmark")
                    } else {
                        Text(Self.format(speed))
                    }
                }
            }
        } label: {
            Text(Self.format(model.playback.speed)).monospacedDigit()
        }
        .accessibilityLabel("Playback speed")
        .accessibilityValue(Self.format(model.playback.speed))
        .accessibilityIdentifier("nowPlaying.speed")
    }

    private var sleepMenu: some View {
        Menu {
            Button("Off") { model.setSleepTimer(nil) }
            ForEach([15, 30, 45, 60], id: \.self) { minutes in
                Button("\(minutes) minutes") { model.setSleepTimer(.after(TimeInterval(minutes * 60))) }
            }
            Button("End of Episode") { model.setSleepTimer(.endOfEpisode) }
        } label: {
            Image(systemName: model.playback.sleepTimer == nil ? "moon.zzz" : "moon.zzz.fill")
        }
        .accessibilityLabel("Sleep timer")
    }

    static func format(_ speed: Double) -> String {
        speed.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }
}

/// Elapsed and remaining time with a scrubber, refreshed every second.
private struct ProgressSection: View {
    @Environment(AppModel.self) private var model
    @State private var scrubbing: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            // Until the player has loaded the item (say, a position synced
            // from another device, not yet played here), use the length
            // the feed gives, so the scrubber isn't drawn as full.
            let duration = model.engine.duration ?? model.playback.current?.duration ?? 0
            let elapsed = scrubbing ?? model.engine.currentTime
            VStack(spacing: 4) {
                Slider(
                    value: Binding(get: { elapsed }, set: { scrubbing = $0 }),
                    in: 0...max(duration, 1),
                    onEditingChanged: { editing in
                        if !editing, let target = scrubbing {
                            model.seek(to: target)
                            scrubbing = nil
                        }
                    }
                )
                .disabled(duration == 0)
                HStack {
                    Text(Duration.seconds(elapsed), format: .time(pattern: .hourMinuteSecond))
                    Spacer()
                    Text("-\(Duration.seconds(max(0, duration - elapsed)).formatted(.time(pattern: .hourMinuteSecond)))")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }
}
