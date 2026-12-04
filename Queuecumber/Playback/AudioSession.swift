// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation

/// The app's audio session: long-form spoken audio that keeps playing in
/// the background and pauses for calls and other interruptions.
@MainActor
enum AudioSession {
    static func configure() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
    }

    static func activate() {
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    /// Calls `onBegan` when something interrupts playback (a call, Siri)
    /// and `onEnded(shouldResume)` when it's over.
    static func observeInterruptions(
        onBegan: @escaping @MainActor () -> Void,
        onEnded: @escaping @MainActor (Bool) -> Void
    ) -> any NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { notification in
            let info = notification.userInfo ?? [:]
            let type = (info[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = (info[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
            MainActor.assumeIsolated {
                switch type {
                case .began: onBegan()
                case .ended: onEnded(options.contains(.shouldResume))
                default: break
                }
            }
        }
    }
}
