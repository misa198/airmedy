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
            // A recreated view, such as a row switching layout, shows a decoded thumbnail in its first frame.
            if let loaded = state.displayed(for: url, retainsArtworkWhileLoading: retainsArtworkWhileLoading)
                ?? LocalArtworkImageState.cached(at: url, maxPixelSize: maxPixelSize) {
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
            let image = await LocalArtworkImageState.thumbnail(at: url, maxPixelSize: maxPixelSize)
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

    static func cached(at url: URL?, maxPixelSize: Int) -> (url: URL, image: CGImage)? {
        guard let url, let image = LocalArtworkThumbnailCache.shared.image(at: url, maxPixelSize: maxPixelSize) else { return nil }
        return (url, image)
    }

    @concurrent static func thumbnail(at url: URL, maxPixelSize: Int) async -> CGImage? {
        let cache = LocalArtworkThumbnailCache.shared
        if let image = cache.image(at: url, maxPixelSize: maxPixelSize) { return image }
        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        cache.insert(image, at: url, maxPixelSize: maxPixelSize)
        return image
    }

    func displayed(for url: URL?, retainsArtworkWhileLoading: Bool) -> (url: URL, image: CGImage)? {
        guard let url, let loaded, loaded.url == url || retainsArtworkWhileLoading else { return nil }
        return loaded
    }

    mutating func resolve(_ image: CGImage?, for url: URL?) {
        loaded = if let url, let image { (url, image) } else { nil }
    }
}

/// Decoded thumbnails by file and size, evicted by the system under memory pressure.
/// Artwork files are content-addressed or written once per edit, so a URL keeps its image.
final class LocalArtworkThumbnailCache: @unchecked Sendable {
    static let shared = LocalArtworkThumbnailCache()

    // NSCache is thread-safe.
    private let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()

    func image(at url: URL, maxPixelSize: Int) -> CGImage? {
        cache.object(forKey: Self.key(url, maxPixelSize))
    }

    func insert(_ image: CGImage, at url: URL, maxPixelSize: Int) {
        cache.setObject(image, forKey: Self.key(url, maxPixelSize), cost: image.bytesPerRow * image.height)
    }

    private static func key(_ url: URL, _ maxPixelSize: Int) -> NSString {
        "\(maxPixelSize)|\(url.path)" as NSString
    }
}
