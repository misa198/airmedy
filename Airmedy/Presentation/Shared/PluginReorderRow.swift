import SwiftUI

struct PluginReorderRow<Content: View, Trailing: View>: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var gestureActive = false
    @FocusState private var handleFocused: Bool

    let id: String
    let name: String
    let index: Int
    let ids: [String]
    let disabled: Bool
    @Binding var drag: VerticalReorderDrag?
    let move: (String, Int) -> Void
    var accessibilityPrefix = "settings.lyricsPlugins"
    @ViewBuilder let content: Content
    @ViewBuilder let trailing: Trailing

    private let rowHeight: CGFloat = 56
    private var reorderAnimation: Animation? { reduceMotion ? nil : .easeOut(duration: 0.18) }
    private var activeDrag: VerticalReorderDrag? { drag?.ids == ids ? drag : nil }

    var body: some View {
        let lifted = activeDrag?.source == index
        let neighborOffset = activeDrag?.neighborOffset(at: index) ?? 0
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                handle
                content.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: rowHeight)
            .contentShape(Rectangle())
            .highPriorityGesture(reorderGesture, isEnabled: !disabled && ids.count > 1)
            trailing
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(lifted ? palette.separator : .clear, in: RoundedRectangle(cornerRadius: 10))
        .background(lifted ? palette.surface : .clear, in: RoundedRectangle(cornerRadius: 10))
        .offset(y: neighborOffset)
        .animation(reorderAnimation, value: neighborOffset)
        .offset(y: lifted ? activeDrag?.offset ?? 0 : 0)
        .zIndex(lifted ? 1 : 0)
        .onChange(of: gestureActive) { _, active in
            if !active, drag.map({ $0.ids[$0.source] }) == id {
                withAnimation(reorderAnimation) { drag = nil }
            }
        }
        .opacity(disabled ? 0.6 : 1)
    }

    private var handle: some View {
        Image(.gripVertical)
            .resizable()
            .frame(width: 16, height: 16)
            .foregroundStyle(handleFocused ? palette.text : palette.muted.opacity(0.7))
            .frame(width: 24, height: 28, alignment: .leading)
            .contentShape(Rectangle())
            .focusable(ids.count > 1)
            .focusEffectDisabled()
            .focused($handleFocused)
            .onTapGesture { handleFocused = true }
            .onKeyPress(.upArrow) { reorder(by: -1) }
            .onKeyPress(.downArrow) { reorder(by: 1) }
            .help(Text("settings.integrations.lyrics_plugins.reorder \(name)"))
            .accessibilityElement()
            .accessibilityLabel(Text("settings.integrations.lyrics_plugins.reorder \(name)"))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: _ = reorder(by: 1)
                case .decrement: _ = reorder(by: -1)
                @unknown default: break
                }
            }
            .accessibilityIdentifier("\(accessibilityPrefix).reorder.\(id)")
    }

    private var reorderGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($gestureActive) { _, active, _ in active = true }
            .onChanged { value in
                let translation = value.translation.height
                if var current = activeDrag, current.source == index {
                    current.translation = translation
                    drag = current
                } else if drag == nil, abs(translation) >= 4 {
                    drag = VerticalReorderDrag(ids: ids, source: index, stride: rowHeight, translation: translation)
                }
            }
            .onEnded { value in
                guard var current = activeDrag, current.source == index else { return }
                current.translation = value.translation.height
                withAnimation(reorderAnimation) {
                    drag = nil
                    if !disabled, current.destination != index { move(id, current.destination) }
                }
            }
    }

    private func reorder(by offset: Int) -> KeyPress.Result {
        let target = index + offset
        guard !disabled, drag == nil, ids.indices.contains(target) else { return .ignored }
        withAnimation(reorderAnimation) { move(id, target) }
        return .handled
    }
}
