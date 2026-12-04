import UIKit

/// Combines independent requests to disable the system idle timer.
///
/// Library sync and the lyrics panel both keep the screen awake. Each owner holds its own
/// request, so one releasing it, or a dismissed player disappearing after a new one appears,
/// does not restore auto-lock while another request is still active.
@MainActor
final class IdleTimerHolds {
    static let shared = IdleTimerHolds { UIApplication.shared.isIdleTimerDisabled = $0 }

    private let apply: (Bool) -> Void
    private var owners: Set<AnyHashable> = []

    init(apply: @escaping (Bool) -> Void) {
        self.apply = apply
    }

    var isHeld: Bool { !owners.isEmpty }

    func set(_ held: Bool, for owner: AnyHashable) {
        if held {
            owners.insert(owner)
        } else {
            owners.remove(owner)
        }
        // Apply on every request so a value reset outside these holds is restored.
        apply(isHeld)
    }
}
