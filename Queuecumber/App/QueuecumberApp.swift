// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BackgroundTasks
import SwiftUI

@main
struct QueuecumberApp: App {
    nonisolated static let refreshTaskIdentifier = "dk.queuecumber.refresh"

    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = UITestSeed.isActive ? UITestSeed.makeModel() : AppModel()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AccentChoice.storageKey) private var accent = AccentChoice.cucumber

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(accent.color)
                .onAppear { accent.applyToWindows() }
                .onChange(of: accent) { _, choice in choice.applyToWindows() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { Self.scheduleRefresh() }
            if phase == .active { Task { await model.syncNow() } }
        }
        // iOS wakes the app now and then to check for new episodes.
        .backgroundTask(.appRefresh(Self.refreshTaskIdentifier)) { [model] in
            Self.scheduleRefresh()
            await model.backgroundRefresh()
        }
        // Downloads finished while the app wasn't running: the model's
        // session (same identifier) receives the events as it starts.
        .backgroundTask(.urlSession(DownloadExecutor.sessionIdentifier)) {}
    }

    /// Asks for the next background refresh in about an hour. iOS decides
    /// when it actually runs, based on how the app is used.
    nonisolated static func scheduleRefresh() {
        guard !ProcessInfo.processInfo.arguments.contains("-UITestSeed") else { return }
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}
