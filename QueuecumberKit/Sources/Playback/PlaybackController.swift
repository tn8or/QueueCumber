// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation
import Storage

/// The part of a media player the controller needs. `AVPlayer` in the app,
/// a fake in tests. Platform-neutral, so iPhone, iPad and Apple TV share it.
@MainActor
public protocol PlayerEngine: AnyObject {
    /// Seconds into the current item.
    var currentTime: TimeInterval { get }
    /// Length of the current item, once known.
    var duration: TimeInterval? { get }
    /// Called when the current item plays to its end.
    var onFinish: (@MainActor () -> Void)? { get set }

    func load(_ url: URL, startAt: TimeInterval)
    func play(rate: Float)
    func pause()
    func seek(to time: TimeInterval)
    func unload()
}

/// User settings for playback (device-local).
public struct PlaybackSettings: Codable, Equatable, Sendable {
    /// Start the next episode in the queue when one ends. Off by default.
    public var autoplay = false
    public var skipBack: TimeInterval = 15
    public var skipForward: TimeInterval = 30
    /// Next/previous (headphones, car, lock screen) jump between episodes
    /// instead of skipping time.
    public var buttonsSkipEpisodes = false
    /// An episode counts as played within its last `completionTail`
    /// seconds, or past `completionFraction` of its length.
    public var completionTail: TimeInterval = 120
    /// The tail rule only applies to episodes longer than this; shorter
    /// ones (trailers, bonus bits) would otherwise count as played the
    /// moment they start. They use `completionFraction` alone.
    public var completionTailMinimumLength: TimeInterval = 10 * 60
    public var completionFraction: Double = 0.9

    public init() {}

    public static let speedRange: ClosedRange<Double> = 0.5...3.0
}

public enum SleepTimer: Equatable, Sendable {
    case after(TimeInterval)
    case endOfEpisode
}

/// Plays episodes from the queue and keeps the library up to date: where
/// you are, what you finished, and what you skipped. The app calls `tick()`
/// every few seconds while playing.
@MainActor
@Observable
public final class PlaybackController {
    public private(set) var current: Episode?
    public private(set) var isPlaying = false
    public private(set) var speed: Double = 1
    public private(set) var sleepTimer: SleepTimer?
    public var settings: PlaybackSettings
    /// Called whenever the controller takes an episode out of the queue or
    /// moves to another episode on its own (for example when one ends), so
    /// the app can refresh what it shows.
    @ObservationIgnored public var onQueueChange: (@MainActor () -> Void)?

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let engine: any PlayerEngine
    @ObservationIgnored private let mediaURL: (Episode) -> URL
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var sleepDeadline: Date?
    @ObservationIgnored private var completedThisPlay = false
    /// `.started` is recorded once per opened episode, not on every resume,
    /// so the ranking isn't skewed by pauses.
    @ObservationIgnored private var startedThisPlay = false

    /// - Parameter mediaURL: where to play an episode from: its downloaded
    ///   file when there is one, otherwise its enclosure URL.
    public init(
        library: Library,
        engine: any PlayerEngine,
        settings: PlaybackSettings = PlaybackSettings(),
        mediaURL: @escaping (Episode) -> URL = { $0.enclosureURL },
        clock: @escaping () -> Date = Date.init
    ) {
        self.library = library
        self.engine = engine
        self.settings = settings
        self.mediaURL = mediaURL
        self.clock = clock
        engine.onFinish = { [weak self] in self?.handleFinish() }
    }

    // MARK: Starting and stopping

    /// Plays an episode from where it was left (from the start if it was
    /// finished).
    public func play(_ episodeKey: String) throws {
        if current?.key == episodeKey {
            resume()
            return
        }
        try open(episodeKey, playing: true)
    }

    /// Makes `episodeKey` the current episode, playing or paused.
    private func open(_ episodeKey: String, playing: Bool) throws {
        try saveCurrentPosition()
        guard let episode = try library.episode(episodeKey) else { return }
        let state = try library.playState(episodeKey)
        let start = state?.completedAt == nil ? (state?.position ?? 0) : 0
        speed = try library.podcast(episode.podcastKey)?.playbackSpeed ?? 1

        current = episode
        completedThisPlay = false
        startedThisPlay = false
        isPlaying = false
        engine.load(mediaURL(episode), startAt: start)
        if playing { resume() }
    }

    /// Plays the first episode in the queue.
    public func playQueue() throws {
        if let first = try library.queue().first {
            try play(first.episodeKey)
        }
    }

    public func resume() {
        guard let episode = current, !isPlaying else { return }
        engine.play(rate: Float(speed))
        isPlaying = true
        if !startedThisPlay {
            startedThisPlay = true
            try? library.record(ListeningEvent(
                episodeKey: episode.key, podcastKey: episode.podcastKey, kind: .started, at: clock(),
                position: engine.currentTime
            ))
        }
    }

    public func pause() {
        guard isPlaying else { return }
        engine.pause()
        isPlaying = false
        try? saveCurrentPosition()
    }

    public func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    // MARK: Moving around

    public func skipForward() {
        seek(by: settings.skipForward)
    }

    public func skipBack() {
        seek(by: -settings.skipBack)
    }

    public func seek(to time: TimeInterval) {
        guard current != nil else { return }
        let upper = engine.duration ?? .greatestFiniteMagnitude
        engine.seek(to: min(max(0, time), upper))
        try? saveCurrentPosition()
    }

    private func seek(by delta: TimeInterval) {
        seek(to: engine.currentTime + delta)
    }

    /// The "next" button on headphones, in the car or on the lock screen.
    public func nextCommand() throws {
        if settings.buttonsSkipEpisodes {
            try skipToNextEpisode()
        } else {
            skipForward()
        }
    }

    /// The "previous" button: back in time, or to the start of the episode.
    public func previousCommand() {
        if settings.buttonsSkipEpisodes {
            seek(to: 0)
        } else {
            skipBack()
        }
    }

    /// Leaves the current episode for the next one in the queue. An
    /// unfinished episode leaves the queue and counts as skipped, which
    /// lowers the show's ranking, unless `holdAgainstShow` is false
    /// ("Skip this episode").
    public func skipToNextEpisode(holdAgainstShow: Bool = true) throws {
        guard let episode = current else { return try playQueue() }
        if !completedThisPlay, try library.playState(episode.key)?.completedAt == nil {
            try saveCurrentPosition()
            try library.record(ListeningEvent(
                episodeKey: episode.key, podcastKey: episode.podcastKey,
                kind: holdAgainstShow ? .skipped : .dismissed, at: clock(),
                position: engine.currentTime
            ))
        }
        try library.removeFromQueue(episode.key)
        try advance(autoplay: true)
        onQueueChange?()
    }

    // MARK: Speed and sleep

    /// Sets the playback speed for the current episode's show.
    public func setSpeed(_ newSpeed: Double) throws {
        let clamped = min(max(newSpeed, PlaybackSettings.speedRange.lowerBound), PlaybackSettings.speedRange.upperBound)
        speed = clamped
        if isPlaying { engine.play(rate: Float(clamped)) }
        if let show = current?.podcastKey {
            try library.setPlaybackSpeed(clamped, for: show)
        }
    }

    public func setSleepTimer(_ timer: SleepTimer?) {
        sleepTimer = timer
        if case let .after(seconds) = timer {
            sleepDeadline = clock().addingTimeInterval(seconds)
        } else {
            sleepDeadline = nil
        }
    }

    // MARK: Periodic work

    /// Saves the position, marks the episode played once it's past the
    /// completion point, and runs the sleep timer.
    public func tick() throws {
        guard let episode = current else { return }
        if isPlaying { try saveCurrentPosition() }
        if !completedThisPlay, isPastCompletionPoint() {
            try complete(episode)
        }
        if let deadline = sleepDeadline, clock() >= deadline {
            pause()
            setSleepTimer(nil)
        }
    }

    // MARK: Internals

    private func isPastCompletionPoint() -> Bool {
        guard let duration = engine.duration, duration > 0 else { return false }
        let time = engine.currentTime
        let inTail = duration > settings.completionTailMinimumLength && duration - time <= settings.completionTail
        return inTail || time / duration >= settings.completionFraction
    }

    /// Marks the episode played and takes it out of the queue, once per play.
    private func complete(_ episode: Episode) throws {
        completedThisPlay = true
        try library.markCompleted(episode.key, at: clock())
        try library.record(ListeningEvent(
            episodeKey: episode.key, podcastKey: episode.podcastKey, kind: .finished, at: clock(),
            position: engine.currentTime
        ))
        try library.removeFromQueue(episode.key)
        onQueueChange?()
    }

    private func handleFinish() {
        guard let episode = current else { return }
        if !completedThisPlay { try? complete(episode) }
        let stopHere = sleepTimer == .endOfEpisode
        if stopHere { setSleepTimer(nil) }
        try? advance(autoplay: settings.autoplay && !stopHere)
        onQueueChange?()
    }

    /// Moves on from the current episode: the next in the queue, playing or
    /// paused, or nothing when the queue is empty.
    private func advance(autoplay: Bool) throws {
        let leaving = current
        current = nil
        isPlaying = false
        let next = try library.queue().first { $0.episodeKey != leaving?.key }
        guard let next else {
            engine.unload()
            return
        }
        try open(next.episodeKey, playing: autoplay)
    }

    private func saveCurrentPosition() throws {
        guard let episode = current else { return }
        // A finished episode is left at the start for next time.
        if completedThisPlay { return }
        try library.savePosition(engine.currentTime, for: episode.key, at: clock())
    }
}
