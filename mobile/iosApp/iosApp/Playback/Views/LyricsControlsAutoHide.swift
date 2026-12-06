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

    /// Runs one idle timer. The owner restarts it whenever `enabled`, `paused`, `pressed` or
    /// `collapsed` changes, so releasing a touch starts a fresh delay. Disabling always expands the
    /// controls. Pausing (an inactive scene, such as Control Center or Notification Center pulled
    /// over the app) holds the timer and keeps the current state, since it is not a touch on them.
    func run(enabled: Bool, paused: Bool = false, pressed: Bool, animation: Animation?) async {
        guard enabled else {
            if collapsed { withAnimation(animation) { collapsed = false } }
            return
        }
        guard !paused, !pressed, !collapsed else { return }
        do { try await sleep(Self.delay) } catch { return }
        guard !Task.isCancelled else { return }
        withAnimation(animation) { collapsed = true }
    }

    func reveal(animation: Animation?) {
        withAnimation(animation) { collapsed = false }
    }
}
