// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Feeds
import SwiftUI
import UniformTypeIdentifiers

/// Adds shows by feed address, including private (paid) feeds. Several
/// addresses can be pasted at once, or imported from an OPML file exported
/// by another podcast app.
struct AddShowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var adding = false
    @State private var importing = false
    @State private var result: String?
    @FocusState private var editing: Bool

    private var addresses: [String] { FeedListImport.addresses(in: text) }

    var body: some View {
        NavigationStack {
            Form {
                // Messages first, so the keyboard can't hide them.
                if let result {
                    Section { Text(result) }
                }
                if let problem = model.problem {
                    Section {
                        Text(problem).foregroundStyle(.red)
                    }
                }

                Section {
                    TextField("Feed address", text: $text, axis: .vertical)
                        .focused($editing)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(1...8)
                        .accessibilityIdentifier("addShow.address")
                } footer: {
                    Text("Paste a show's RSS feed address, or several at once. Paid shows from services like Patreon or Supporting Cast give you a private address; it stays on this device and in your own iCloud.")
                }

                Section {
                    Button("Import OPML File…", systemImage: "square.and.arrow.down") { importing = true }
                } footer: {
                    Text("Most podcast apps can export your subscriptions as an OPML file.")
                }
            }
            .navigationTitle("Add Shows")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(addresses.count > 1 ? "Add \(addresses.count)" : "Add") { add() }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || adding)
                }
            }
            .overlay { if adding { ProgressView() } }
            .fileImporter(
                isPresented: $importing,
                allowedContentTypes: [UTType(filenameExtension: "opml") ?? .xml, .xml, .plainText]
            ) { picked in
                if case let .success(url) = picked { importFile(url) }
            }
        }
    }

    private func add() {
        editing = false
        let found = addresses
        if found.count > 1 {
            addMany(found)
            return
        }
        // One address found in the text (with a label, quotes or brackets
        // around it): use just that. Otherwise try the text as it is, so an
        // unusable one gets the usual explanation.
        let address = found.first ?? text.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            adding = true
            model.problem = nil
            let added = await model.subscribe(to: address)
            adding = false
            if added && model.problem == nil { dismiss() }
        }
    }

    private func importFile(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            result = String(localized: "Couldn't read that file.")
            return
        }
        let found = FeedListImport.addresses(in: data)
        if found.isEmpty {
            result = String(localized: "No feed addresses in that file.")
        } else {
            addMany(found)
        }
    }

    private func addMany(_ found: [String]) {
        editing = false
        Task {
            adding = true
            model.problem = nil
            result = String(localized: "Adding \(found.count) shows…")
            let outcome = await model.subscribeAll(found)
            adding = false
            if outcome.added > 0 {
                // Done: what didn't work is shown in the banner on Up Next.
                if outcome.failed > 0 && model.problem == nil {
                    model.problem = String(localized: "Added \(outcome.added) shows. \(outcome.failed) couldn't be added or fetched yet; added ones are tried again on the next refresh.")
                }
                dismiss()
            } else {
                result = String(localized: "None of the \(found.count) shows could be added.")
            }
        }
    }
}
