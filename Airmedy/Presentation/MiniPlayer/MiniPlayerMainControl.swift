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
        .overlay {
            MiniPlayerWindowDragRegion(controlsVisible: showsOverlay, mode: mode, volumeExpanded: volumeExpanded)
                .accessibilityHidden(true)
        }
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
                .padding(8)
                .transition(.opacity)
            }
        }
        .overlay(alignment: .topTrailing) {
            MiniPlayerPanelControls(player: player, panel: panel, lyricsLanguageMenu: lyricsLanguageMenu,
                                    selectPanel: selectPanel, controlsVisible: showsOverlay,
                                    volumeExpanded: $volumeExpanded)
                    .environment(\.themePalette, mode == .normal ? ThemePalette(theme: .black) : palette)
                    .environment(\.colorScheme, mode == .normal ? .dark : colorScheme)
                    .padding(8)
                    .opacity(showsOverlay ? 1 : 0)
                    .allowsHitTesting(showsOverlay)
                    .accessibilityHidden(!showsOverlay)
        }
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showsOverlay)
    }
}

/// A native sibling of the controls; no ancestor window-drag recognizer can steal slider tracking.
struct MiniPlayerWindowDragRegion: NSViewRepresentable {
    let controlsVisible: Bool
    let mode: MiniPlayerLayout.Mode
    let volumeExpanded: Bool

    func makeNSView(context: Context) -> DragView { DragView() }

    func updateNSView(_ view: DragView, context: Context) {
        view.controlsVisible = controlsVisible
        view.mode = mode
        view.volumeExpanded = volumeExpanded
    }

    final class DragView: NSView {
        var controlsVisible = false
        var mode: MiniPlayerLayout.Mode = .normal
        var volumeExpanded = false
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let local = convert(point, from: superview)
            if controlsVisible {
                let panelControlsWidth = volumeExpanded ? MiniPlayerPanelControls.expandedWidth : MiniPlayerPanelControls.collapsedWidth
                let exclusions = [
                    CGRect(x: 8, y: 8, width: 60, height: 32),
                    CGRect(x: bounds.width - panelControlsWidth - 8, y: 8, width: panelControlsWidth, height: 32),
                    CGRect(x: 0, y: bounds.height - (mode == .compact ? 80 : 140),
                           width: bounds.width, height: mode == .compact ? 80 : 140),
                    CGRect(x: bounds.width - 60, y: 40, width: 60, height: mode == .compact ? 35 : 0)
                ]
                if exclusions.contains(where: { $0.contains(local) }) { return nil }
            }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            window.isMovable = true
            defer { window.isMovable = false }
            window.performDrag(with: event)
        }
    }
}
