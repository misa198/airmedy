import SwiftUI

struct AppTabSwitcher<Value: Hashable>: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Binding var selection: Value
    let options: [Value]
    let label: LocalizedStringKey
    let title: (Value) -> String

    @Namespace private var tabSpace
    @GestureState private var dragOffset: CGFloat?
    @State private var frames: [Value: CGRect] = [:]

    var body: some View {
        let inset: CGFloat = 3
        let wrapperRadius: CGFloat = 19
        let pillRadius = wrapperRadius - inset
        let pillShape = RoundedRectangle(cornerRadius: pillRadius, style: .circular)
        let spacing: CGFloat = 2
        let pillFrame = self.pillFrame
        let coordinateSpace = tabSpace

        return HStack(spacing: spacing) {
            ForEach(options, id: \.self) { option in
                let selected = selection == option
                Button {
                    selection = option
                } label: {
                    tabLabel(option, height: pillRadius * 2)
                        .foregroundStyle(palette.text)
                        .contentShape(pillShape)
                        .onGeometryChange(for: CGRect.self) { proxy in
                            proxy.frame(in: .named(coordinateSpace))
                        } action: { frame in
                            frames[option] = frame
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .fixedSize()
        .overlay {
            ZStack {
                if let pillFrame {
                    pillShape
                        .fill(palette.text)
                        .frame(width: pillFrame.width, height: pillFrame.height)
                        .position(x: pillFrame.midX, y: pillFrame.midY)
                        .animation(pillAnimation, value: pillFrame)
                }
                HStack(spacing: spacing) {
                    ForEach(options, id: \.self) { option in
                        tabLabel(option, height: pillRadius * 2)
                    }
                }
                // Show the inverted labels only where the moving pill is visible.
                .foregroundStyle(palette.background)
                .blendMode(.sourceAtop)
            }
            .compositingGroup()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .simultaneousGesture(dragGesture)
        .coordinateSpace(.named(tabSpace))
        .onChange(of: options) { _, options in
            frames = frames.filter { options.contains($0.key) }
        }
        .padding(.vertical, inset)
        .padding(.horizontal, inset + 1)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: wrapperRadius, style: .circular))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private var pillAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return dragOffset != nil
            ? .interactiveSpring(duration: 0.15, extraBounce: 0, blendDuration: 0.08)
            : .smooth(duration: 0.3)
    }

    private var pillFrame: CGRect? {
        guard let frame = frames[selection] else { return nil }
        guard let dragOffset else { return frame }
        let left = frames.values.map(\.minX).min() ?? frame.minX
        let right = frames.values.map(\.maxX).max() ?? frame.maxX
        let x = min(max(frame.minX + dragOffset, left), right - frame.width)
        return frame.offsetBy(dx: x - frame.minX, dy: 0)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(tabSpace))
            .updating($dragOffset) { value, offset, _ in
                if dragStartFrame(start: value.startLocation) != nil {
                    offset = value.translation.width
                }
            }
            .onEnded { value in
                guard let frame = dragStartFrame(start: value.startLocation) else { return }
                let center = frame.midX + value.translation.width
                if let nearest = options.min(by: {
                    abs((frames[$0]?.midX ?? .infinity) - center) < abs((frames[$1]?.midX ?? .infinity) - center)
                }) {
                    selection = nearest
                }
            }
    }

    private func dragStartFrame(start: CGPoint) -> CGRect? {
        guard isEnabled, let frame = frames[selection], frame.contains(start) else { return nil }
        return frame
    }

    private func tabLabel(_ option: Value, height: CGFloat) -> some View {
        Text(verbatim: title(option))
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 10)
            .frame(height: height)
    }
}
