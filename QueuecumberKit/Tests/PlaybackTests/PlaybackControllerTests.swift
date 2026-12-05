// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Feeds
import Foundation
import Playback
import Storage
import Testing

/// A player that does nothing but remember what it was told.
@MainActor
final class FakeEngine: PlayerEngine {
    var currentTime: TimeInterval = 0
    var duration: TimeInterval?
    var onFinish: (@MainActor () -> Void)?

    private(set) var loaded: URL?
    private(set) var loadedAt: TimeInterval?
    private(set) var rate: Float?
    private(set) var playing = false

    func load(_ url: URL, startAt: TimeInterval) {
        loaded = url
        loadedAt = startAt
        currentTime = startAt
        playing = false
    }

    func play(rate: Float) {
        self.rate = rate
        playing = true
    }

    func pause() { playing = false }
    func seek(to time: TimeInterval) { currentTime = time }

    func unload() {
        loaded = nil
        playing = false
    }

    /// Plays to the end.
    func finish() {
        if let duration { currentTime = duration }
        playing = false
        onFinish?()
    }
}

@MainActor
struct PlaybackControllerTests {
    private let now = Date(timeIntervalSince1970: 1_796_191_200)
    let library: Library
    let engine = FakeEngine()
    let keys: [String]
    let showKey: String

    init() throws {
        library = try Library.inMemory()
        showKey = try library.subscribe(to: "https://example.com/feed", now: now)
        let feed = ParsedFeed(
            title: "Show",
            author: nil,
            artworkURL: nil,
            podcastGUID: nil,
            episodes: (0..<3).map { index in
                ParsedEpisode(
                    guid: "g\(index)",
                    title: "Episode \(index)",
                    publishedAt: Date(timeIntervalSince1970: 1_796_000_000 + Double(index) * 86_400),
                    duration: 3600,
                    enclosure: Enclosure(url: URL(string: "https://cdn.example.com/\(index).mp3")!, length: nil, mimeType: "audio/mpeg"),
                    summary: nil
                )
            }
        )
        try library.apply(.updated(feed, Validators(), movedTo: nil), to: showKey, now: now)
        keys = try library.episodes(of: showKey).map(\.key).reversed() // oldest first
        try library.setQueue(keys)
    }

    private func controller(_ configure: (inout PlaybackSettings) -> Void = { _ in }) -> PlaybackController {
        var settings = PlaybackSettings()
        configure(&settings)
        let fixed = now
        return PlaybackController(library: library, engine: engine, settings: settings, clock: { fixed })
    }

    @Test func defaults() {
        let settings = PlaybackSettings()
        #expect(!settings.autoplay)
        #expect(settings.skipBack == 15)
        #expect(settings.skipForward == 30)
        #expect(settings.completionTail == 120)
        #expect(settings.completionFraction == 0.9)
    }

    @Test func playsFromWhereItWasLeftAtTheShowsSpeed() throws {
        try library.savePosition(600, for: keys[1], at: now)
        try library.setPlaybackSpeed(1.5, for: showKey)
        let player = controller()
        try player.play(keys[1])
        #expect(engine.loaded?.absoluteString == "https://cdn.example.com/1.mp3")
        #expect(engine.loadedAt == 600)
        #expect(engine.rate == 1.5)
        #expect(player.isPlaying)
        #expect(try library.listeningEvents().map(\.kind) == [.started])
    }

    @Test func pausingAndResumingRecordsOneStart() throws {
        let player = controller()
        try player.play(keys[0])
        player.pause()
        player.resume()
        player.togglePlayPause()
        player.togglePlayPause()
        #expect(try library.listeningEvents().filter { $0.kind == .started }.count == 1)
    }

    @Test func finishedEpisodeStartsFromTheTop() throws {
        try library.savePosition(3500, for: keys[0], at: now)
        try library.markCompleted(keys[0], at: now)
        try controller().play(keys[0])
        #expect(engine.loadedAt == 0)
    }

    @Test func pauseAndTickSavePosition() throws {
        let player = controller()
        try player.play(keys[0])
        engine.duration = 3600
        engine.currentTime = 300
        try player.tick()
        #expect(try library.playState(keys[0])?.position == 300)
        engine.currentTime = 320
        player.pause()
        #expect(try library.playState(keys[0])?.position == 320)
        #expect(!engine.playing)
    }

    @Test func skipsFifteenBackAndThirtyForwardWithinTheEpisode() throws {
        let player = controller()
        try player.play(keys[0])
        engine.duration = 3600
        engine.currentTime = 10
        player.skipBack()
        #expect(engine.currentTime == 0)
        player.skipForward()
        #expect(engine.currentTime == 30)
        engine.currentTime = 3590
        player.skipForward()
        #expect(engine.currentTime == 3600)
    }

    @Test(arguments: [(3480.0, true), (3240.0, true), (3200.0, false)])
    func countsAsPlayedInTheLast120SecondsOrPast90Percent(position: Double, played: Bool) throws {
        let player = controller()
        try player.play(keys[0])
        engine.duration = 3600
        engine.currentTime = position
        try player.tick()
        #expect((try library.playState(keys[0])?.completedAt != nil) == played)
        #expect(try library.queue().map(\.episodeKey).contains(keys[0]) == !played)
    }

    @Test(arguments: [(30.0, false), (100.0, false), (108.0, true)])
    func shortEpisodesOnlyCountAt90Percent(position: Double, played: Bool) throws {
        let player = controller()
        try player.play(keys[0])
        engine.duration = 120
        engine.currentTime = position
        try player.tick()
        #expect((try library.playState(keys[0])?.completedAt != nil) == played)
    }

    @Test func playedOnlyOncePerPlay() throws {
        let player = controller()
        try player.play(keys[0])
        engine.duration = 3600
        engine.currentTime = 3500
        try player.tick()
        try player.tick()
        engine.finish()
        #expect(try library.listeningEvents().filter { $0.kind == .finished }.count == 1)
    }

    @Test func withoutAutoplayTheNextEpisodeWaitsPaused() throws {
        let player = controller()
        try player.play(keys[0])
        engine.duration = 3600
        engine.finish()
        #expect(player.current?.key == keys[1])
        #expect(!player.isPlaying)
        #expect(!engine.playing)
        #expect(try library.playState(keys[0])?.completedAt != nil)
    }

    @Test func reportsQueueChangesWhenAnEpisodeEndsOnItsOwn() throws {
        let player = controller()
        var changes = 0
        player.onQueueChange = { changes += 1 }
        try player.play(keys[0])
        engine.duration = 3600
        engine.finish()
        #expect(changes >= 1)
        #expect(try library.queue().map(\.episodeKey) == [keys[1], keys[2]])
    }

    @Test func autoplayStartsTheNextEpisode() throws {
        let player = controller { $0.autoplay = true }
        try player.play(keys[0])
        engine.duration = 3600
        engine.finish()
        #expect(player.current?.key == keys[1])
        #expect(player.isPlaying)
    }

    @Test func emptyQueueStopsAtTheEnd() throws {
        try library.setQueue([keys[0]])
        let player = controller { $0.autoplay = true }
        try player.play(keys[0])
        engine.duration = 3600
        engine.finish()
        #expect(player.current == nil)
        #expect(engine.loaded == nil)
    }

    @Test func skippingAnUnfinishedEpisodeRecordsItAndRemovesItFromTheQueue() throws {
        let player = controller()
        try player.play(keys[0])
        engine.duration = 3600
        engine.currentTime = 200
        try player.skipToNextEpisode()
        #expect(try library.listeningEvents().map(\.kind).contains(.skipped))
        #expect(try library.queue().map(\.episodeKey) == [keys[1], keys[2]])
        #expect(try library.playState(keys[0])?.position == 200)
        #expect(player.current?.key == keys[1])
    }

    @Test func eventsCarryTheirContext() throws {
        let player = controller()
        player.context = { ListeningContext(route: .headphones, device: .phone, timeZone: "Europe/Copenhagen") }
        try player.play(keys[0], source: .upNext)
        engine.duration = 3600
        engine.currentTime = 200
        try player.skipToNextEpisode(source: .player)
        let events = try library.listeningEvents()
        let started = try #require(events.first { $0.kind == .started && $0.episodeKey == keys[0] })
        #expect(started.source == .upNext)
        #expect(started.queuePosition == 0)
        let skipped = try #require(events.first { $0.kind == .skipped })
        #expect(skipped.source == .player)
        #expect(skipped.position == 200)
        #expect(skipped.duration == 3600)
        #expect(skipped.fractionHeard == 200.0 / 3600)
        #expect(skipped.queuePosition == 0)
        #expect(skipped.speed == 1)
        #expect(skipped.route == .headphones)
        #expect(skipped.device == .phone)
        #expect(skipped.timeZone == "Europe/Copenhagen")
    }

    @Test func choosingAnotherEpisodeMidwayRecordsASwitchAndKeepsItQueued() throws {
        let player = controller()
        try player.play(keys[0], source: .upNext)
        engine.duration = 3600
        engine.currentTime = 2000
        try player.play(keys[2], source: .latest)
        let events = try library.listeningEvents()
        let switched = try #require(events.first { $0.kind == .switched })
        #expect(switched.episodeKey == keys[0])
        #expect(switched.source == .latest)
        #expect(switched.position == 2000)
        #expect(!events.contains { $0.kind == .skipped })
        #expect(try library.queue().map(\.episodeKey).contains(keys[0]))
    }

    @Test func noSwitchIsRecordedForAnEpisodeThatNeverPlayed() throws {
        let player = controller() // autoplay off
        try player.play(keys[0])
        engine.duration = 3600
        engine.finish()
        // keys[1] is now loaded, paused, and was never started.
        #expect(player.current?.key == keys[1])
        try player.play(keys[2])
        #expect(try !library.listeningEvents().contains { $0.kind == .switched })
    }

    @Test func takingAnEpisodeOutOfTheQueueRecordsItsContext() throws {
        let player = controller()
        try library.savePosition(600, for: keys[1], at: now)
        let episode = try #require(try library.episode(keys[1]))
        try player.record(.dismissed, for: episode, source: .upNext)
        let event = try #require(try library.listeningEvents().first)
        #expect(event.kind == .dismissed)
        #expect(event.position == 600)
        #expect(event.duration == 3600)
        #expect(event.queuePosition == 1)
        #expect(event.source == .upNext)
    }

    @Test func skippingWithoutHoldingItAgainstTheShowRecordsADismissal() throws {
        let player = controller()
        try player.play(keys[0])
        engine.duration = 3600
        engine.currentTime = 200
        try player.skipToNextEpisode(holdAgainstShow: false)
        let kinds = try library.listeningEvents().map(\.kind)
        #expect(kinds.contains(.dismissed))
        #expect(!kinds.contains(.skipped))
        #expect(player.current?.key == keys[1])
    }

        @Test func buttonsSkipTimeByDefaultAndEpisodesWhenSet() throws {
        let player = controller()
        try player.play(keys[0])
        engine.duration = 3600
        try player.nextCommand()
        #expect(engine.currentTime == 30)
        #expect(player.current?.key == keys[0])

        player.settings.buttonsSkipEpisodes = true
        try player.nextCommand()
        #expect(player.current?.key == keys[1])
    }

    @Test func speedIsClampedAndSavedForTheShow() throws {
        let player = controller()
        try player.play(keys[0])
        try player.setSpeed(5)
        #expect(player.speed == 3)
        #expect(engine.rate == 3)
        #expect(try library.podcast(showKey)?.playbackSpeed == 3)
    }

    @Test func sleepTimerPausesAfterItsTime() throws {
        var clock = now
        let player = PlaybackController(library: library, engine: engine, clock: { clock })
        try player.play(keys[0])
        engine.duration = 3600
        player.setSleepTimer(.after(15 * 60))
        clock = now.addingTimeInterval(14 * 60)
        try player.tick()
        #expect(player.isPlaying)
        clock = now.addingTimeInterval(15 * 60)
        try player.tick()
        #expect(!player.isPlaying)
        #expect(player.sleepTimer == nil)
    }

    @Test func sleepTimerAtEndOfEpisodeStopsAutoplay() throws {
        let player = controller { $0.autoplay = true }
        try player.play(keys[0])
        engine.duration = 3600
        player.setSleepTimer(.endOfEpisode)
        engine.finish()
        #expect(!player.isPlaying)
        #expect(player.sleepTimer == nil)
    }
}
