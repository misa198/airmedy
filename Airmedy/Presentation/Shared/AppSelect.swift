import SwiftUI

struct AppSelect<Value: Hashable>: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @State private var showingOptions = false
    @FocusState private var focusedOption: Value?

    let label: LocalizedStringKey
    @Binding var selection: Value
    let options: [Value]
    var showsLabel = false
    var identifier: String? = nil
    let title: (Value) -> LocalizedStringKey

    var body: some View {
        HStack(spacing: 8) {
            if showsLabel { Text(label).accessibilityHidden(true) }
            Button {
                showingOptions = true
            } label: {
                HStack(spacing: 8) {
                    Text(title(selection)).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.muted)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(AppSelectButtonStyle(filled: true, expanded: showingOptions))
            .focusEffectDisabled()
            .disabled(options.isEmpty)
            .accessibilityLabel(Text(label))
            .accessibilityValue(Text(title(selection)))
            .accessibilityIdentifier(identifier ?? "", isEnabled: identifier != nil)
            .popover(isPresented: $showingOptions, arrowEdge: .bottom) {
                optionList
                    .presentationBackground(palette.surface)
                    .environment(\.locale, locale)
                    .preferredColorScheme(palette.theme.colorScheme)
            }
        }
    }

    private var optionList: some View {
        VStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                Button {
                    choose(option)
                } label: {
                    HStack(spacing: 8) {
                        Text(title(option))
                        Spacer(minLength: 0)
                        Image(systemName: "checkmark")
                            .opacity(option == selection ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(AppSelectButtonStyle())
                .focusable()
                .focusEffectDisabled()
                .focused($focusedOption, equals: option)
                .onKeyPress(.return) {
                    choose(option)
                    return .handled
                }
                .accessibilityAddTraits(option == selection ? .isSelected : [])
            }
        }
        .padding(6)
        .frame(minWidth: 180)
        .fixedSize()
        .defaultFocus($focusedOption, selection, priority: .userInitiated)
        .onMoveCommand { direction in
            guard let focusedOption, let index = options.firstIndex(of: focusedOption) else { return }
            if direction == .down, index + 1 < options.count { self.focusedOption = options[index + 1] }
            if direction == .up, index > 0 { self.focusedOption = options[index - 1] }
        }
        .onExitCommand { showingOptions = false }
    }

    private func choose(_ option: Value) {
        selection = option
        showingOptions = false
    }
}

private struct AppSelectButtonStyle: ButtonStyle {
    @Environment(\.themePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @State private var hovered = false
    var filled = false
    var expanded = false

    func makeBody(configuration: Configuration) -> some View {
        let highlighted = isEnabled && (isFocused || hovered || expanded || configuration.isPressed)
        let opacity = highlighted ? 0.14 : (filled ? 0.06 : 0)
        configuration.label
            .foregroundStyle(palette.text)
            .appInputSurface(palette.text.opacity(opacity))
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovered = $0 }
    }
}
