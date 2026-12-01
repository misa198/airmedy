import ImageIO
import SwiftUI

/// A downsampled local artwork file, decoded off the main actor.
struct LocalArtworkImage<Placeholder: View>: View {
    let url: URL?
    var maxPixelSize = 512
    var retainsArtworkWhileLoading = false
    var replacementAnimation: Animation? = nil
    var onResolved: ((URL) -> Void)? = nil
    @ViewBuilder var placeholder: () -> Placeholder

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var state = LocalArtworkImageState()

    var body: some View {
        ZStack {
            if let loaded = state.displayed(for: url, retainsArtworkWhileLoading: retainsArtworkWhileLoading) {
                Image(decorative: loaded.image, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .id(loaded.url)
                    .transition(.opacity)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else {
                state.resolve(nil, for: nil)
                return
            }
            let size = maxPixelSize
            let image = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                let options = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: size,
                    kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
            }.value
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : replacementAnimation) {
                state.resolve(image, for: url)
            }
            onResolved?(url)
        }
    }
}

struct LocalArtworkImageState {
    private var loaded: (url: URL, image: CGImage)?

    func displayed(for url: URL?, retainsArtworkWhileLoading: Bool) -> (url: URL, image: CGImage)? {
        guard let url, let loaded, loaded.url == url || retainsArtworkWhileLoading else { return nil }
        return loaded
    }

    mutating func resolve(_ image: CGImage?, for url: URL?) {
        loaded = if let url, let image { (url, image) } else { nil }
    }
}
