import SwiftUI

extension View {
    func rootTabHeader(_ tab: AppTab) -> some View {
        rootTabHeader { Text(tab.title) }
    }

    func rootTabHeader<Title: View>(title: () -> Title) -> some View {
        modifier(RootTabHeader(title: title()))
    }
}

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
            .safeAreaInset(edge: .top, spacing: 0) {
                title
                    .font(.largeTitle.bold())
                    .foregroundStyle(colors.textMain)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                    .background {
                        if isScrolled {
                            Rectangle()
                                .fill(.thinMaterial)
                                .ignoresSafeArea(edges: .top)
                        } else {
                            colors.background.ignoresSafeArea(edges: .top)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if isScrolled {
                            Divider()
                        }
                    }
                    .animation(.easeInOut(duration: 0.2), value: isScrolled)
            }
            .toolbarVisibility(.hidden, for: .navigationBar)
    }
}
