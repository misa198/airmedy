import SwiftUI

/// Re-evaluates descendant table geometry at each step of the drawer animation.
struct DrawerContentInset: AnimatableModifier {
    var width: CGFloat
    let targetWidth: CGFloat
    let interpolatesLayout: Bool

    init(width: CGFloat, interpolatesLayout: Bool = true) {
        self.width = width
        targetWidth = width
        self.interpolatesLayout = interpolatesLayout
    }

    var animatableData: CGFloat {
        get { width }
        set { width = newValue }
    }

    func body(content: Content) -> some View {
        // Grids receive destination geometry immediately; tables track the drawer's width.
        content.padding(.trailing, interpolatesLayout ? width : targetWidth)
    }
}
