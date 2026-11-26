import SwiftUI
import AppKit

struct AppearanceColorPicker: View {
    @Bindable var appearance: AppearanceState

    var body: some View {
        HStack(spacing: 8) {
            ForEach(AppearanceState.presets, id: \.self) { hex in
                Button { appearance.setPrimary(hex) } label: {
                    Circle().fill(ThemeColor(hex)!.color)
                        .frame(width: 20, height: 20)
                        .padding(3)
                        .overlay(Circle().strokeBorder(appearance.primary.hex == hex ? ThemeColor(hex)!.color : .clear, lineWidth: 2))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("appearance.primary_color_preset \(hex)"))
                .accessibilityAddTraits(appearance.primary.hex == hex ? .isSelected : [])
                .accessibilityIdentifier("appearance.preset.\(hex)")
            }
            CustomColorWell(color: Binding(
                get: { appearance.primary.color },
                set: { color in
                    guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
                    appearance.setPrimary(String(format: "#%02X%02X%02X",
                        Int((rgb.redComponent * 255).rounded()),
                        Int((rgb.greenComponent * 255).rounded()),
                        Int((rgb.blueComponent * 255).rounded())))
                }
            ))
            .frame(width: 26, height: 26)
            .overlay {
                Circle()
                    .fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                    .frame(width: 20, height: 20)
                    .padding(3)
                    .overlay(Circle().strokeBorder(
                        AppearanceState.presets.contains(appearance.primary.hex) ? .clear : appearance.primary.color,
                        lineWidth: 2
                    ))
                    .allowsHitTesting(false)
            }
            .accessibilityLabel(Text("appearance.custom_primary_color"))
            .accessibilityAddTraits(AppearanceState.presets.contains(appearance.primary.hex) ? [] : .isSelected)
            .accessibilityIdentifier("appearance.customColor")
        }
    }
}

private struct CustomColorWell: NSViewRepresentable {
    @Binding var color: Color

    func makeCoordinator() -> Coordinator { Coordinator(color: $color) }

    func makeNSView(context: Context) -> NSColorWell {
        let well = InvisibleColorWell()
        well.supportsAlpha = false
        well.target = context.coordinator
        well.action = #selector(Coordinator.colorChanged(_:))
        return well
    }

    func updateNSView(_ well: NSColorWell, context: Context) {
        well.color = NSColor(color)
    }

    final class Coordinator: NSObject {
        @Binding var color: Color

        init(color: Binding<Color>) { _color = color }

        @objc func colorChanged(_ sender: NSColorWell) {
            color = Color(nsColor: sender.color)
        }
    }

    final class InvisibleColorWell: NSColorWell {
        override func draw(_ dirtyRect: NSRect) {}
    }
}
