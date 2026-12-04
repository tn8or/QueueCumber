// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Adds a show by pasting its feed address, including private (paid) feeds.
struct AddShowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var adding = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Feed address", text: $address, axis: .vertical)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    Text("Paste the show's RSS feed address. Paid shows from services like Patreon or Supporting Cast give you a private address; it stays on this device and in your own iCloud.")
                }
                if let problem = model.problem {
                    Section {
                        Text(problem).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Add Show")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        Task {
                            adding = true
                            model.problem = nil
                            let added = await model.subscribe(to: address.trimmingCharacters(in: .whitespacesAndNewlines))
                            adding = false
                            if added && model.problem == nil { dismiss() }
                        }
                    }
                    .disabled(address.isEmpty || adding)
                }
            }
            .overlay { if adding { ProgressView() } }
        }
    }
}
