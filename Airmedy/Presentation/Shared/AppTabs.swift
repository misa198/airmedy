import SwiftUI

struct AppTabs<Value: Hashable>: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Binding var selection: Value?
    let options: [Value]
    let identifier: String
    let title: (Value) -> String
    let systemImage: (Value) -> String
    var textColor: Color? = nil
    var activeTextColor: Color? = nil

    var body: some View {
        let foreground = textColor ?? palette.text
        HStack(spacing: 1) {
            ForEach(options, id: \.self) { option in
                Button {
                    if let index = options.firstIndex(of: option) { select(index: index) }
                } label: {
                    Image(systemName: systemImage(option))
                        .font(.system(size: 16))
                        .foregroundStyle(selection == option
                                         ? (activeTextColor ?? palette.background) : foreground.opacity(0.6))
                        .frame(width: 32, height: 32)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(title(option))
                .accessibilityLabel(title(option))
                .accessibilityIdentifier(title(option))
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
        .background(alignment: .leading) {
            if let selection, let index = options.firstIndex(of: selection) {
                Capsule()
                    .fill(foreground)
                    .frame(width: 32, height: 32)
                    .shadow(color: .black.opacity(0.1), radius: 2, y: 1)
                    .offset(x: CGFloat(index) * 33)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    .allowsHitTesting(false)
            }
        }
        .padding(4)
        .background(Capsule().fill(reduceTransparency ? (activeTextColor ?? palette.surface) : foreground.opacity(0.05)))
        .overlay { Capsule().strokeBorder(foreground.opacity(0.08), lineWidth: 1).allowsHitTesting(false) }
        .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.3), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }

    func select(index: Int) {
        guard options.indices.contains(index) else { return }
        let option = options[index]
        selection = selection == option ? nil : option
    }
}
