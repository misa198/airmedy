import SwiftUI

extension View {
    func liquidGlassMenuPopover(
        isPresented: Binding<Bool>,
        items: [LiquidGlassContextMenu.Item],
        colorScheme: ColorScheme? = nil
    ) -> some View {
        modifier(LiquidGlassMenuPopoverModifier(isPresented: isPresented, items: items, colorScheme: colorScheme))
    }
}

private struct LiquidGlassMenuPopoverModifier: ViewModifier {
    @Environment(\.locale) private var locale
    @Binding var isPresented: Bool
    let items: [LiquidGlassContextMenu.Item]
    let colorScheme: ColorScheme?

    func body(content: Content) -> some View {
        content.popover(isPresented: $isPresented, arrowEdge: .bottom) {
            LiquidGlassMenuPopover(items: items) { isPresented = false }
                .environment(\.locale, locale)
                .preferredColorScheme(colorScheme)
        }
    }
}

private struct LiquidGlassMenuPopover: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var height: CGFloat = 0
    let items: [LiquidGlassContextMenu.Item]
    let close: () -> Void

    var body: some View {
        LiquidGlassContextMenuItems(items: items, drawsSurface: false, close: close)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { newHeight in
                withAnimation(reduceMotion || height == 0 ? nil : .smooth(duration: 0.28)) {
                    height = newHeight
                }
            }
            .modifier(MenuPopoverFrame(height: height))
            .onDisappear { height = 0 }
    }
}

private struct MenuPopoverFrame: ViewModifier, Animatable {
    var height: CGFloat

    var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }

    func body(content: Content) -> some View {
        content
            .frame(height: height > 0 ? height : nil, alignment: .top)
            .clipped()
            // Animate the frame so the top row stays anchored during resizing.
            .transaction { $0.animation = nil }
    }
}
