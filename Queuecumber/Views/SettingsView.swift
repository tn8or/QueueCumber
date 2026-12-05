// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CloudKit
import Downloads
import Playback
import SwiftUI

/// Playback, download, sync and appearance settings. Saved on this device only.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AccentChoice.storageKey) private var accent = AccentChoice.cucumber
    @State private var accountStatus: CKAccountStatus?
    @State private var confirmingRemoval = false

    static let skipChoices: [TimeInterval] = [10, 15, 30, 45, 60]
    static let capChoices: [Int64] = [1, 2, 5, 10, 20].map { $0 * 1_000_000_000 }
    static let keepChoices: [Int?] = [nil, 3, 7, 14, 30]

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section("Playback") {
                    Toggle("Play next episode automatically", isOn: $model.playbackSettings.autoplay)
                    Picker("Skip back", selection: $model.playbackSettings.skipBack) {
                        ForEach(Self.skipChoices, id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                    }
                    // Menu pickers keep the colour they were made with; make them anew when it changes.
                    .id(accent)
                    Picker("Skip forward", selection: $model.playbackSettings.skipForward) {
                        ForEach(Self.skipChoices, id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                    }
                    .id(accent)
                    Toggle("Next/previous buttons skip episodes", isOn: $model.playbackSettings.buttonsSkipEpisodes)
                }

                Section {
                    Toggle("Download Up Next automatically", isOn: $model.downloadSettings.autoDownload)
                    Toggle("Only on Wi-Fi", isOn: $model.downloadSettings.wifiOnly)
                    Picker("Storage limit", selection: $model.downloadSettings.capBytes) {
                        ForEach(Self.capChoices, id: \.self) { bytes in
                            Text(bytes, format: .byteCount(style: .file)).tag(bytes)
                        }
                    }
                    .id(accent)
                    Picker("Keep manual downloads", selection: $model.downloadSettings.keepManualDays) {
                        ForEach(Self.keepChoices, id: \.self) { days in
                            if let days {
                                Text("\(days) days").tag(days as Int?)
                            } else {
                                Text("Until played").tag(days)
                            }
                        }
                    }
                    .id(accent)
                } header: {
                    Text("Downloads")
                } footer: {
                    Text("The top \(model.downloadSettings.queueDepth) episodes in Up Next are kept downloaded. Played episodes are removed a day later. Downloads you start yourself use any connection.")
                }

                Section("Appearance") {
                    Picker("Color", selection: $accent) {
                        ForEach(AccentChoice.allCases) { choice in
                            Label {
                                Text(choice.name)
                            } icon: {
                                Image(systemName: "circle.fill")
                                    .foregroundStyle(choice.color)
                            }
                            .tag(choice)
                        }
                    }
                    .pickerStyle(.navigationLink)
                    .accessibilityIdentifier("settings.accent")
                }

                Section {
                    Toggle("Sync with iCloud", isOn: $model.syncSettings.enabled)
                        .accessibilityIdentifier("settings.icloud")
                    if model.syncSettings.enabled {
                        Toggle("Share Up Next between devices", isOn: $model.syncSettings.shareQueue)
                        if let note = accountNote {
                            Text(note).foregroundStyle(.secondary)
                        }
                        if let error = model.cloudSync?.lastError {
                            Text(error).foregroundStyle(.secondary)
                        }
                        Button("Remove iCloud Data", role: .destructive) { confirmingRemoval = true }
                    }
                } header: {
                    Text("iCloud")
                } footer: {
                    Text("Your shows, what you've played and your listening history sync through your own iCloud account, encrypted. Downloads stay on each device. With Up Next shared, every device that shares it plays from the same list.")
                }
                .task(id: model.syncSettings.enabled) {
                    accountStatus = await model.cloudSync?.accountStatus()
                }
                .confirmationDialog(
                    "Remove Queuecumber's data from iCloud?",
                    isPresented: $confirmingRemoval,
                    titleVisibility: .visible
                ) {
                    Button("Remove iCloud Data", role: .destructive) {
                        Task { await model.removeICloudData() }
                    }
                } message: {
                    Text("Sync turns off on all your devices. What's on each device stays.")
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    Link("Privacy policy", destination: URL(string: "https://queuecumber.dk/privacy.html")!)
                    Link("Source code", destination: URL(string: "https://github.com/tn8or/QueueCumber")!)
                }
            }
            .tint(accent.color)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("settings.done")
                }
            }
        }
    }

    private var accountNote: String? {
        switch accountStatus {
        case .noAccount: String(localized: "Sign in to iCloud in the Settings app to sync.")
        case .restricted: String(localized: "iCloud is restricted on this device.")
        case .temporarilyUnavailable: String(localized: "iCloud is temporarily unavailable.")
        default: nil
        }
    }
}
