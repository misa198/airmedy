import SwiftUI

struct LiquidGlassTabGroup<Value: Hashable>: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedIndex = 0
    @Binding var selection: Value?
    let options: [Value]
    let title: (Value) -> LocalizedStringKey
    let systemImage: (Value) -> String
    let identifier: (Value) -> String
    var wrapsInGlass = true
    var buttonSize: CGFloat = 28
    var iconSize: CGFloat = 12
    var allowsDeselection = true
    var usesThemeSelection = false

    var body: some View {
        if wrapsInGlass {
            buttons
                .padding(2)
                .glassEffect(.clear.interactive(), in: Capsule())
        } else {
            buttons
        }
    }

    private var buttons: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                Button {
                    selection = allowsDeselection && selection == option ? nil : option
                } label: {
                    Image(systemName: systemImage(option))
                        .font(.system(size: iconSize, weight: .medium))
                        .foregroundStyle(palette.text)
                        .frame(width: buttonSize, height: buttonSize)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(Text(title(option)))
                .accessibilityLabel(Text(title(option)))
                .accessibilityIdentifier(identifier(option))
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
        .background(alignment: .leading) {
            selectionPill
                .foregroundStyle(usesThemeSelection ? palette.text : .white)
        }
        .overlay {
            HStack(spacing: 0) {
                ForEach(options, id: \.self) { option in
                    Image(systemName: systemImage(option))
                        .font(.system(size: iconSize, weight: .medium))
                        .frame(width: buttonSize, height: buttonSize)
                }
            }
            .foregroundStyle(usesThemeSelection ? palette.background : .black)
            .mask(alignment: .leading) { selectionPill }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onChange(of: selection, initial: true) { oldValue, value in
            guard let value, let index = options.firstIndex(of: value) else { return }
            // A newly opened selection appears in place; only active-to-active changes slide.
            withAnimation(reduceMotion || oldValue == nil ? nil : .easeInOut(duration: 0.2)) {
                selectedIndex = index
            }
        }
    }

    private var selectionPill: some View {
        Circle()
            .frame(width: buttonSize, height: buttonSize)
            .scaleEffect(selection == nil ? 0.01 : 1)
            .opacity(selection == nil ? 0 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: selection != nil)
            .offset(x: CGFloat(selectedIndex) * buttonSize)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
