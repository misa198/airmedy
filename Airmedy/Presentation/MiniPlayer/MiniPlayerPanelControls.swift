import AppKit
import SwiftUI

struct MiniPlayerPanelControls: View {
    enum Tab: String, CaseIterable {
        case lyrics, queue

        var title: LocalizedStringKey {
            switch self {
            case .lyrics: "player.lyrics"
            case .queue: "player.queue"
            }
        }

        var systemImage: String {
            switch self {
            case .lyrics: "quote.bubble"
            case .queue: "list.bullet"
            }
        }
    }

    let player: PlaybackModel
    let panel: MiniPlayerLayout.Panel?
    let mode: MiniPlayerLayout.Mode
    let lyricsLanguageMenu: LyricsAuxiliaryMenu?
    let selectPanel: (MiniPlayerLayout.Panel) -> Void
    let controlsVisible: Bool
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var volumeExpanded: Bool
    @State private var editingVolume = false
    @State private var interaction = 0

    private static let volumeViewportWidth: CGFloat = 100.8 + 8 + 10
    static let expandedWidth = volumeViewportWidth + 32
    static let collapsedWidth: CGFloat = 88

    var body: some View {
        let showsLanguageMenu = !volumeExpanded && lyricsLanguageMenu != nil
        let volume = player.snapshot.muted ? 0 : player.snapshot.volume
        ZStack(alignment: .trailing) {
            Color.clear
                .frame(width: volumeExpanded ? Self.expandedWidth : Self.collapsedWidth, height: 32)
                .glassEffect(in: Capsule())
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: volumeExpanded)

            ZStack(alignment: .trailing) {
                LiquidGlassTabGroup(selection: Binding(
                    get: { panel == .lyrics ? Tab.lyrics : (panel == .queue ? Tab.queue : nil) },
                    set: { tab in
                        switch tab {
                        case .lyrics: selectPanel(.lyrics)
                        case .queue: selectPanel(.queue)
                        case nil:
                            if let panel { selectPanel(panel) }
                        }
                    }
                ), options: [.lyrics, .queue], title: { $0.title }, systemImage: { $0.systemImage },
                   identifier: { "miniPlayer.\($0.rawValue)" }, wrapsInGlass: false,
                   usesThemeSelection: mode == .compact)
                    .opacity(volumeExpanded ? 0 : 1)
                    .allowsHitTesting(!volumeExpanded)
                    .accessibilityHidden(volumeExpanded)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: volumeExpanded)

                AppSlider(value: Binding(
                        get: { player.snapshot.muted ? 0 : player.snapshot.volume },
                        set: { player.volume($0); interaction &+= 1 }
                    ), allowsScrollWheel: true, label: "player.volume", onEditingChanged: { editing in
                        editingVolume = editing
                        interaction &+= 1
                    })
                    .accessibilityIdentifier("miniPlayer.volumeSlider")
                    .padding(.leading, 8)
                    .padding(.trailing, 10)
                    .frame(width: Self.volumeViewportWidth, height: 28)
                    .frame(width: volumeExpanded ? Self.volumeViewportWidth : 0, height: 28, alignment: .trailing)
                    .clipped()
                    .allowsHitTesting(volumeExpanded)
                    .accessibilityHidden(!volumeExpanded)
            }
            .frame(width: Self.volumeViewportWidth, height: 28, alignment: .trailing)
            .padding(.trailing, 30)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: volumeExpanded)

            Button {
                volumeExpanded.toggle()
                interaction &+= 1
            } label: {
                volumeIcon(volume: player.snapshot.volume, muted: player.snapshot.muted, filled: true)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.text)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .background {
                if controlsVisible {
                    MiniPlayerVolumeScroll { delta in
                        player.adjustVolume(by: delta)
                        if volumeExpanded { interaction &+= 1 }
                    }
                    .accessibilityHidden(true)
                }
            }
            .help(Text("player.volume"))
            .accessibilityLabel(Text("player.volume"))
            .accessibilityValue(Text(volume, format: .percent.precision(.fractionLength(0))))
            .accessibilityIdentifier("miniPlayer.volume")
            .padding(.trailing, 2)
        }
        .frame(width: volumeExpanded ? Self.expandedWidth : Self.collapsedWidth, height: 32, alignment: .trailing)
        .miniPlayerControlBounds(visible: controlsVisible)
        .overlay(alignment: .trailing) {
            if showsLanguageMenu, let lyricsLanguageMenu {
                lyricsLanguageMenu
                    .miniPlayerControlBounds(visible: controlsVisible)
                    .padding(.trailing, Self.collapsedWidth + 6)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showsLanguageMenu)
        .task(id: interaction) {
            guard volumeExpanded, !editingVolume else { return }
            do {
                try await Task.sleep(for: .seconds(5))
                try Task.checkCancellation()
                volumeExpanded = false
            } catch {
                return // A new interaction or unmount cancels the countdown.
            }
        }
    }
}

private struct MiniPlayerVolumeScroll: NSViewRepresentable {
    let adjust: (Double) -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.adjust = adjust }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.uninstall() }

    final class MonitorView: NSView {
        var adjust: ((Double) -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return uninstall() }
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      self.bounds.contains(self.convert(event.locationInWindow, from: nil)),
                      abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),
                      event.momentumPhase.isEmpty, let adjust = self.adjust else { return event }
                adjust(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.001 : 0.01))
                return nil
            }
        }

        func uninstall() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
