import AppKit
import SwiftUI

struct MiniPlayerMainControl: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var hovering = false
    @State private var volumeExpanded = false
    let player: PlaybackModel
    let mode: MiniPlayerLayout.Mode
    let showsTransition: Bool
    let size: CGSize
    let isPinned: Bool
    let panel: MiniPlayerLayout.Panel?
    let lyricsLanguageMenu: LyricsAuxiliaryMenu?
    let languageMenuOpen: Bool
    let selectPanel: (MiniPlayerLayout.Panel) -> Void
    let close: () -> Void
    let togglePin: () -> Void

    private var showsOverlay: Bool { hovering || voiceOverEnabled || languageMenuOpen }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                if mode == .normal {
                    MiniPlayerNormalControl(player: player, showsOverlay: showsOverlay)
                        .transition(.identity)
                } else {
                    MiniPlayerCompactControl(player: player)
                        .transition(.identity)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(mode == .compact ? "miniPlayer.control.compact" : "miniPlayer.control.normal")
            // Keep the layer mounted so reversing a fast fade cannot revive an outgoing normal view.
            .opacity(showsTransition ? 0 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.1), value: showsTransition)
            .allowsHitTesting(!showsTransition)
            .accessibilityHidden(showsTransition)

            MiniPlayerTransitionControl()
                .opacity(showsTransition ? 1 : 0)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.1), value: showsTransition)
                .allowsHitTesting(false)
                .accessibilityHidden(!showsTransition)
        }
        .frame(maxWidth: .infinity)
        .frame(height: showsTransition ? size.height : min(size.height, mode == .compact ? 155 : size.width))
        .clipped()
        .overlay(alignment: .topLeading) {
            if showsOverlay {
                LiquidGlassButtonGroup {
                    Button("common.close", systemImage: "xmark", action: close)
                        .help(Text("common.close"))
                        .accessibilityIdentifier("miniPlayer.close")
                    Button(isPinned ? "player.unpin_window" : "player.pin_window",
                           systemImage: isPinned ? "pin.slash" : "pin", action: togglePin)
                        .help(Text(isPinned ? "player.unpin_window" : "player.pin_window"))
                        .accessibilityIdentifier("miniPlayer.pin")
                }
                .environment(\.themePalette, mode == .normal ? ThemePalette(theme: .black) : palette)
                .environment(\.colorScheme, mode == .normal ? .dark : colorScheme)
                .miniPlayerControlBounds()
                .padding(8)
                .transition(.opacity)
            }
        }
        .overlay(alignment: .topTrailing) {
            MiniPlayerPanelControls(player: player, panel: panel, mode: mode, lyricsLanguageMenu: lyricsLanguageMenu,
                                    selectPanel: selectPanel, controlsVisible: showsOverlay,
                                    volumeExpanded: $volumeExpanded)
                    .environment(\.themePalette, mode == .normal ? ThemePalette(theme: .black) : palette)
                    .environment(\.colorScheme, mode == .normal ? .dark : colorScheme)
                    .padding(8)
                    .opacity(showsOverlay ? 1 : 0)
                    .allowsHitTesting(showsOverlay)
                    .accessibilityHidden(!showsOverlay)
        }
        .overlayPreferenceValue(MiniPlayerControlBounds.self) { anchors in
            GeometryReader { geometry in
                MiniPlayerWindowDragRegion(exclusions: anchors.map { geometry[$0] })
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showsOverlay)
    }
}

private struct MiniPlayerControlBounds: PreferenceKey {
    static let defaultValue: [Anchor<CGRect>] = []
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    func miniPlayerControlBounds(visible: Bool = true) -> some View {
        anchorPreference(key: MiniPlayerControlBounds.self, value: .bounds) { visible ? [$0] : [] }
    }
}

struct MiniPlayerWindowDragRegion: NSViewRepresentable {
    let exclusions: [CGRect]

    func makeNSView(context: Context) -> DragView { DragView() }

    func updateNSView(_ view: DragView, context: Context) {
        view.exclusions = exclusions
    }

    final class DragView: NSView {
        var exclusions: [CGRect] = []
        override var isFlipped: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            (window as? MiniPlayerWindow)?.dragRegion = self
        }

        func canDrag(at windowPoint: CGPoint) -> Bool {
            let point = convert(windowPoint, from: nil)
            return bounds.contains(point) && !exclusions.contains { $0.contains(point) }
        }
    }
}
