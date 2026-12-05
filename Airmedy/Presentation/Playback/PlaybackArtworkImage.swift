import AppKit
import SwiftUI

/// Starts a fixed artwork blend when the incoming track is still crossfading.
enum PlaybackArtworkBlend {
    static func duration(for crossfade: PlaybackCrossfade?, currentID: String?,
                         at now: ContinuousClock.Instant) -> Double? {
        guard let crossfade, crossfade.incomingID == currentID else { return nil }
        let remaining = crossfade.duration - crossfade.startedAt.duration(to: now) / .seconds(1)
        return remaining > 0.05 ? 4 : nil
    }
}

struct FullscreenArtworkBlend: Equatable {
    let previous: NSImage
    let start: ContinuousClock.Instant
    let duration: Double
    var end: ContinuousClock.Instant { start + .seconds(duration) }

    func remainingOpacity(at time: ContinuousClock.Instant) -> Double {
        min(1, max(0, time.duration(to: end) / .seconds(duration)))
    }
}

/// Fades in artwork that arrives during a playback crossfade.
/// Other artwork changes swap immediately.
struct PlaybackArtworkImage<Placeholder: View>: View {
    @Environment(AppearanceState.self) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let image: NSImage?
    let crossfade: PlaybackCrossfade?
    let currentID: String?
    @ViewBuilder let placeholder: () -> Placeholder
    @State private var outgoing: Layer?
    @State private var revision = 0

    private struct Layer { let image: NSImage? }

    var body: some View {
        ZStack {
            if let outgoing {
                content(outgoing.image).transition(.identity)
            }
            content(image)
                .id(revision)
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
        }
        .onChange(of: image) { previous, _ in
            guard appearance.artworkCrossfade, !reduceMotion,
                  let duration = PlaybackArtworkBlend.duration(for: crossfade, currentID: currentID, at: .now) else {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    outgoing = nil
                    revision &+= 1
                }
                return
            }
            let blend = revision &+ 1
            withAnimation(.linear(duration: duration)) {
                outgoing = Layer(image: previous)
                revision = blend
            } completion: {
                if revision == blend { outgoing = nil }
            }
        }
    }

    @ViewBuilder
    private func content(_ image: NSImage?) -> some View {
        if let image {
            Image(nsImage: image).resizable().scaledToFill()
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        } else {
            placeholder()
        }
    }
}
