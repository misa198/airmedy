import SwiftUI

struct LibraryPageLayout<Actions: View, Content: View>: View {
    @Environment(\.themePalette) private var palette
    let title: Text
    var separatorOpacity = 1.0
    @ViewBuilder let actions: Actions
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                title
                    .font(.system(size: 30, weight: .bold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                actions
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {
                palette.separator.opacity(separatorOpacity).frame(height: 1)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

extension LibraryPageLayout where Actions == EmptyView {
    init(title: Text, @ViewBuilder content: () -> Content) {
        self.init(title: title, actions: { EmptyView() }, content: content)
    }
}

struct LibraryFilterMenu: View {
    @State private var isPresented = false
    let accessibilityID: String
    let items: [LiquidGlassContextMenu.Item]

    static func compactItem(_ compact: Binding<Bool>) -> LiquidGlassContextMenu.Item {
        .init(title: "track_table.compact", icon: "line.3.horizontal", isSelected: compact.wrappedValue) {
            compact.wrappedValue.toggle()
        }
    }

    var body: some View {
        LiquidGlassIconButton(title: "track_table.columns", systemImage: "line.3.horizontal.decrease") {
            isPresented = true
        }
        .accessibilityIdentifier(accessibilityID)
        .liquidGlassMenuPopover(isPresented: $isPresented, items: items)
    }
}
