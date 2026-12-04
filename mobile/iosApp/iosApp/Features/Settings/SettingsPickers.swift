import SwiftUI

/// A labeled row whose current value opens a menu of options.
struct SettingsMenuPicker<Value: Hashable>: View {
    let label: Text
    let options: [Value]
    @Binding var selection: Value
    let title: (Value) -> Text

    @Environment(\.airmedyColors) private var colors

    var body: some View {
        LabeledContent {
            Menu {
                Picker(selection: $selection) {
                    ForEach(options, id: \.self) { option in
                        title(option).tag(option)
                    }
                } label: {
                    label
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 6) {
                    title(selection)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(colors.textMain)
            }
            .menuOrder(.fixed)
        } label: {
            label
        }
    }
}

/// An inline single-choice list with a checkmark beside the selected option.
struct SettingsRadioList<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let title: (Value) -> Text

    @Environment(\.airmedyColors) private var colors

    var body: some View {
        ForEach(options, id: \.self) { option in
            let selected = option == selection
            Button {
                selection = option
            } label: {
                HStack {
                    title(option)
                        .foregroundStyle(colors.textMain)
                    Spacer()
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(colors.textMain)
                        .opacity(selected ? 1 : 0)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}
