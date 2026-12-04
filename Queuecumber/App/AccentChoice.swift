// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import UIKit

/// The colour of buttons, the tab bar and the player. iOS has no
/// system-wide accent colour that apps can read, so it's a setting here.
/// Cucumber green, from the icon, is the default.
enum AccentChoice: String, CaseIterable, Identifiable {
    case cucumber, blue, teal, orange, pink, purple, graphite

    static let storageKey = "accentColor"

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .cucumber: Color("AccentColor")
        case .blue: .blue
        case .teal: .teal
        case .orange: .orange
        case .pink: .pink
        case .purple: .purple
        case .graphite: .gray
        }
    }

    var name: LocalizedStringKey {
        switch self {
        case .cucumber: "Cucumber"
        case .blue: "Blue"
        case .teal: "Teal"
        case .orange: "Orange"
        case .pink: "Pink"
        case .purple: "Purple"
        case .graphite: "Graphite"
        }
    }

    /// Some UIKit-backed controls (menu pickers, for one) take their color
    /// from the window rather than from SwiftUI's tint, so set it there too.
    @MainActor
    func applyToWindows() {
        let color = UIColor(self.color)
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                window.tintColor = color
            }
        }
    }
}
