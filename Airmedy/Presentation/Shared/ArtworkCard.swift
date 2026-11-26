import AppKit
import SwiftUI

struct ArtworkCard: View {
    static let hoverDuration: TimeInterval = 0.3

    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: NSImage?
    @FocusState private var playFocused: Bool

    let artworkKey: String
    let title: String
    let library: LibraryService?
    let hovering: Bool
    let openAlbum: (() -> Void)?
    let play: () -> Void

    private var hoverAnimation: Animation? {
        reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: Self.hoverDuration)
    }

    var body: some View {
        let showsPlay = hovering || playFocused
        ZStack {
            if let openAlbum {
                Button(action: openAlbum) { artwork }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(title))
            } else {
                artwork
            }

            ZStack {
                palette.background.opacity(0.2)
                    .allowsHitTesting(false)

                Button(action: play) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(palette.background)
                        .frame(width: 40, height: 40)
                        .background(palette.text, in: Circle())
                        .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
                }
                .buttonStyle(.plain)
                .focused($playFocused)
                .accessibilityLabel(Text("player.play"))
                .accessibilityHint(Text(title))
                .offset(y: showsPlay || reduceMotion ? 0 : 16)
                .animation(hoverAnimation, value: showsPlay)
            }
            .opacity(showsPlay ? 1 : 0)
            .animation(hoverAnimation, value: showsPlay)
        }
        .aspectRatio(1, contentMode: .fit)
        .background(palette.text.opacity(0.05))
        // Same cover shape as Home and Recently Added cards: 14 pt corners, inner 1 pt border.
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(palette.separator, lineWidth: 1))
        .task(id: artworkKey) {
            image = nil
            guard !artworkKey.isEmpty, let library else { return }
            do {
                let data = try await library.artwork(for: artworkKey, size: .medium)
                guard !Task.isCancelled else { return }
                image = data.flatMap(NSImage.init(data:))
            } catch is CancellationError {
            } catch {
                image = nil
            }
        }
    }

    private var artwork: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .resizable().scaledToFit()
                    .frame(maxWidth: 50, maxHeight: 50)
                    .foregroundStyle(palette.muted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .scaleEffect(hovering && !reduceMotion ? 1.05 : 1)
        .animation(hoverAnimation, value: hovering)
    }
}
