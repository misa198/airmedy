import SwiftUI

/// Phone Lyrics collapses the fullscreen player controls after `delay` without a touch on them
/// (Android `LyricsControlsAutoHideState`). Scrolling the lyrics does not count as an interaction.
@MainActor
@Observable
final class LyricsControlsAutoHide {
    static let delay = Duration.seconds(5)

    private(set) var collapsed = false
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    /// Runs one idle timer. The owner restarts it whenever `enabled`, `pressed` or `collapsed`
    /// changes, so releasing a touch starts a fresh delay. Disabling always expands the controls.
    func run(enabled: Bool, pressed: Bool, animation: Animation?) async {
        guard enabled else {
            if collapsed { withAnimation(animation) { collapsed = false } }
            return
        }
        guard !pressed, !collapsed else { return }
        do { try await sleep(Self.delay) } catch { return }
        guard !Task.isCancelled else { return }
        withAnimation(animation) { collapsed = true }
    }

    func reveal(animation: Animation?) {
        withAnimation(animation) { collapsed = false }
    }
}
