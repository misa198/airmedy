import SwiftUI

struct LiquidGlassSelect<Value: Hashable>: View {
    let label: LocalizedStringKey
    @Binding var selection: Value
    let options: [Value]
    let identifier: String
    let glassTrigger: Bool
    let title: (Value, Locale) -> String

    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @State private var showingOptions = false
    /// Titles resolved once per presentation so the popover transition only lays out plain strings;
    /// locale-specific `String(localized:)` lookups are too slow to run per row while animating.
    @State private var rows: [Row] = []

    init(_ label: LocalizedStringKey, selection: Binding<Value>, options: [Value], identifier: String, glassTrigger: Bool = false,
         title: @escaping (Value, Locale) -> String) {
        self.label = label
        _selection = selection
        self.options = options
        self.identifier = identifier
        self.glassTrigger = glassTrigger
        self.title = title
    }

    var body: some View {
        Button {
            rows = options.map { Row(value: $0, title: title($0, locale)) }
            showingOptions = true
        } label: {
            HStack {
                selectedTitle.lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.muted)
            }
            .font(.system(size: 14))
            .foregroundStyle(palette.text)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(palette.text.opacity(glassTrigger ? 0 : 0.05), in: Capsule())
            .contentShape(Capsule())
            .glassEffect(glassTrigger ? .regular.interactive() : .identity, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .accessibilityValue(selectedTitle)
        .accessibilityIdentifier(identifier)
        .popover(isPresented: $showingOptions) {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(rows) { row in
                        let option = row.value
                        Button {
                            showingOptions = false
                            selection = option
                        } label: {
                            HStack(spacing: 10) {
                                Text(verbatim: row.title)
                                Spacer(minLength: 0)
                                if option == selection {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(palette.accent)
                                        .accessibilityHidden(true)
                                }
                            }
                            .font(.system(size: 14))
                            .foregroundStyle(palette.text)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(option == selection ? .isSelected : [])
                    }
                }
                .padding(6)
            }
            .frame(width: 280, height: min(CGFloat(rows.count) * 34 + 12, 360))
            // No presentationBackground: keep the system Liquid Glass popover material.
            .preferredColorScheme(palette.theme.colorScheme)
        }
    }

    private var selectedTitle: Text {
        options.contains(selection) ? Text(verbatim: title(selection, locale)) : Text(label)
    }

    private struct Row: Identifiable {
        let value: Value
        let title: String
        var id: Value { value }
    }
}
