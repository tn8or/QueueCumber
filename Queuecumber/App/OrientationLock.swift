// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import UIKit

/// The app is portrait, except while the player shows a video: then the
/// phone may turn to landscape for a full-screen picture.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    fileprivate static var allowed: UIInterfaceOrientationMask = .portrait

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        Self.allowed
    }
}

@MainActor
enum OrientationLock {
    /// Allows landscape (a video is on screen) or goes back to portrait.
    static func allowLandscape(_ allow: Bool) {
        let mask: UIInterfaceOrientationMask = allow ? .allButUpsideDown : .portrait
        guard AppDelegate.allowed != mask else { return }
        AppDelegate.allowed = mask
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
            if !allow {
                // Turn back to portrait straight away, not at the next rotation.
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
            }
        }
    }
}
