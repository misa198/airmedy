import SwiftUI

struct AppTextField: View {
    @Environment(\.themePalette) private var palette
    @FocusState private var focused: Bool

    let label: LocalizedStringKey
    @Binding var text: String
    var symbol: String? = nil
    var showsLabel = true
    var clearable = true
    var fieldIdentifier: String? = nil
    var autoFocus = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if showsLabel {
                Text(label)
                    .textCase(.uppercase)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }

            HStack(spacing: 8) {
                if let symbol {
                    Image(systemName: symbol)
                        .foregroundStyle(palette.muted)
                        .accessibilityHidden(true)
                }

                TextField(label, text: $text)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .focusEffectDisabled()
                    .accessibilityIdentifier(fieldIdentifier ?? "", isEnabled: fieldIdentifier != nil)

                if clearable && !text.isEmpty {
                    Button("common.clear_text", systemImage: "xmark.circle.fill") {
                        text = ""
                        focused = true
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.muted)
                    .frame(width: 20, height: 24)
                    .accessibilityIdentifier("\(fieldIdentifier ?? "").clear", isEnabled: fieldIdentifier != nil)
                }
            }
            .appInputSurface(palette.text.opacity(0.06))
            .simultaneousGesture(TapGesture().onEnded { focused = true })
            .background {
                if focused {
                    InputOutsideClickMonitor { focused = false }
                        .accessibilityHidden(true)
                }
            }
        }
        .defaultFocus($focused, autoFocus)
    }
}

extension View {
    func appInputSurface(_ fill: Color) -> some View {
        padding(.horizontal, 12)
            .frame(height: 36)
            .background(fill, in: .rect(cornerRadius: 8))
            .contentShape(.rect(cornerRadius: 8))
    }
}
