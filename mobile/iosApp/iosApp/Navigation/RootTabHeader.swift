import SwiftUI

extension View {
    func rootTabHeader(_ tab: AppTab) -> some View {
        rootTabHeader { Text(tab.title) }
    }

    func rootTabHeader<Title: View>(title: () -> Title) -> some View {
        modifier(RootTabHeader(title: title()))
    }
}

/// Places a root tab's large title inside the navigation bar rather than
/// hiding the bar. The bar stays on screen across pushes and pops, so the
/// pushed screen's back and trailing buttons cross-fade in place instead of
/// sliding away with the outgoing view.
private struct RootTabHeader<Title: View>: ViewModifier {
    let title: Title
    @Environment(\.airmedyColors) private var colors
    @State private var isScrolled = false

    func body(content: Content) -> some View {
        content
            .scrollEdgeEffectHidden(true, for: .top)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 1
            } action: { _, isScrolled in
                self.isScrolled = isScrolled
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    title
                        .font(.largeTitle.bold())
                        .foregroundStyle(colors.textMain)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.leading, 4)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .sharedBackgroundVisibility(.hidden)
            }
            .toolbarBackground(isScrolled ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(colors.background), for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
            .animation(.easeInOut(duration: 0.2), value: isScrolled)
    }
}
