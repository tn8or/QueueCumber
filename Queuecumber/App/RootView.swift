// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The app's top-level tabs. Placeholder screens until the real views land.
enum RootTab: String, CaseIterable, Identifiable {
    case upNext
    case latest
    case library

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .upNext: "Up Next"
        case .latest: "Latest"
        case .library: "Library"
        }
    }

    var systemImage: String {
        switch self {
        case .upNext: "list.bullet"
        case .latest: "clock"
        case .library: "square.stack"
        }
    }
}

struct RootView: View {
    @State private var selection: RootTab = .upNext

    var body: some View {
        TabView(selection: $selection) {
            ForEach(RootTab.allCases) { tab in
                Tab(tab.title, systemImage: tab.systemImage, value: tab) {
                    NavigationStack {
                        switch tab {
                        case .upNext:
                            UpNextView()
                        case .latest, .library:
                            ContentUnavailableView(
                                tab.title,
                                systemImage: tab.systemImage,
                                description: Text("Coming soon.")
                            )
                            .navigationTitle(tab.title)
                        }
                    }
                }
            }
        }
        .tabViewBottomAccessory {
            MiniPlayer()
        }
    }
}

#Preview {
    RootView()
        .environment(UITestSeed.makeModel())
}
