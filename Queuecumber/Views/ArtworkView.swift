// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import UIKit

/// Square show or episode artwork, with a placeholder until it has loaded
/// (or when there is none).
struct ArtworkView: View {
    @Environment(AppModel.self) private var model
    let url: URL?
    var cornerRadius: CGFloat = 8
    @State private var image: UIImage?

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    GeometryReader { geometry in
                        Image(systemName: "waveform")
                            .resizable()
                            .scaledToFit()
                            .foregroundStyle(.tint)
                            .padding(geometry.size.width * 0.28)
                    }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .accessibilityHidden(true)
            .task(id: url) { await load() }
    }

    private func load() async {
        guard let url else {
            image = nil
            return
        }
        if let file = model.artwork.cachedFile(for: url) {
            image = UIImage(contentsOfFile: file.path)
            return
        }
        image = nil
        let file = await model.artwork.file(for: url)
        // The view may have moved on to another address while this one
        // downloaded; a late result must not replace the newer image.
        guard !Task.isCancelled, let file else { return }
        image = UIImage(contentsOfFile: file.path)
    }
}
