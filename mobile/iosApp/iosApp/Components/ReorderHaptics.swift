import UIKit

/// Haptics shared by every drag-to-reorder list: one tick when a row lifts,
/// and one each time the dragged row passes another row.
@MainActor
enum ReorderHaptics {
    private static let generator = UISelectionFeedbackGenerator()

    static func lift() {
        generator.selectionChanged()
        generator.prepare()
    }

    static func pass() {
        generator.selectionChanged()
        generator.prepare()
    }
}
