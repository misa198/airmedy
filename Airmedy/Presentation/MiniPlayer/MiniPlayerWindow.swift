import AppKit
import SwiftUI

private struct ShowMiniPlayerKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    var showMiniPlayer: () -> Void {
        get { self[ShowMiniPlayerKey.self] }
        set { self[ShowMiniPlayerKey.self] = newValue }
    }
}

/// App-owned window; closing it unmounts its UI without stopping shared playback.
@MainActor
final class MiniPlayerController: NSObject, NSWindowDelegate {
    private static let placementKey = "layout.miniPlayerPlacement"
    private let player: PlaybackModel
    private let appearance: AppearanceState
    private let preferences: UserDefaults
    private let lyrics: LyricsService?
    private let library: LibraryService?
    private let playlists: PlaylistService?
    private let layout = MiniPlayerLayout()
    private(set) var window: NSWindow?
    private var resize: (frame: CGRect, pointer: CGPoint, edge: MiniPlayerGeometry.Edge, screen: CGRect)?
    private var proposedResizeFrame: CGRect?
    private var panelAnimation: MiniPlayerPanelAnimation?
    private var placement: MiniPlayerPlacement?
    private var applyingFrame = false
    private var onClose: (() -> Void)?

    init(player: PlaybackModel, appearance: AppearanceState, preferences: UserDefaults, lyrics: LyricsService? = nil,
         library: LibraryService? = nil, playlists: PlaylistService? = nil) {
        self.player = player
        self.appearance = appearance
        self.preferences = preferences
        self.lyrics = lyrics
        self.library = library
        self.playlists = playlists
        if let data = preferences.data(forKey: Self.placementKey),
           let saved = try? PropertyListDecoder().decode(MiniPlayerPlacement.self, from: data), saved.isValid {
            placement = saved
        }
    }

    func show(onClose: @escaping () -> Void = {}) {
        self.onClose = onClose
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = MiniPlayerWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 320),
                                      styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        // Keep macOS window corners while extending content through the hidden title bar.
        window.isMovable = false // Only the explicit background drag region may move this window.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 320, height: 155)
        window.hasShadow = true
        window.title = appearance.language.localized("player.mini_player")
        window.setAccessibilityIdentifier("miniPlayer.window")
        if let placement, let frame = restoredFrame(for: placement) {
            layout.mode = placement.mode
            layout.isPinned = placement.isPinned
            window.level = placement.isPinned ? .floating : .normal
            window.setFrame(frame, display: false)
        } else {
            window.center()
        }
        let host = MiniPlayerHostingView(rootView: MiniPlayerView(player: player, layout: layout,
            lyrics: lyrics, library: library, playlists: playlists,
            selectPanel: { [weak self] in self?.selectPanel($0) },
            closePanel: { [weak self] in self?.closePanel() },
            close: { [weak self] in self?.window?.close() },
            togglePin: { [weak self] in self?.togglePin() })
            .modifier(AppAppearance(appearance: appearance))
            .ignoresSafeArea())
        host.sizingOptions = []
        let container = MiniPlayerContentView(frame: NSRect(origin: .zero, size: window.frame.size))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        window.contentView = container
        self.window = window
        window.delegate = self
        panelAnimation = MiniPlayerPanelAnimation(window: window)
        window.makeKeyAndOrderFront(nil)
        if placement == nil { savePlacement(window.frame, on: window.screen) }
        NotificationCenter.default.addObserver(self, selector: #selector(displayConfigurationChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
    }

    func selectPanel(_ panel: MiniPlayerLayout.Panel) {
        guard let window, let screen = window.screen else { return }
        let switchingTabs = layout.panelOpen && panel != layout.selectedPanel
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let target = withAnimation(switchingTabs && !reduceMotion ? .easeInOut(duration: 0.2) : nil) {
            layout.selectPanel(panel, frame: window.frame, screen: screen.visibleFrame)
        }
        if switchingTabs { return }
        panelAnimation?.stop()
        guard target != window.frame else { return }
        savePlacement(target, on: screen)
        if reduceMotion {
            applyFrame(target, to: window)
        } else {
            panelAnimation?.start(to: target)
        }
    }

    private func closePanel() {
        guard layout.panelOpen else { return }
        selectPanel(layout.selectedPanel)
    }

    func togglePin() {
        guard let window else { return }
        layout.isPinned.toggle()
        window.level = layout.isPinned ? .floating : .normal
        placement?.isPinned = layout.isPinned
        persistPlacement()
    }

    func windowDidMove(_ notification: Notification) {
        guard let window, !applyingFrame, resize == nil, panelAnimation?.isRunning != true else { return }
        savePlacement(window.frame, on: window.screen)
    }

    private func savePlacement(_ frame: CGRect, on screen: NSScreen?) {
        guard let screen, let id = screen.miniPlayerDisplayID else { return }
        let area = screen.visibleFrame
        let position = CGPoint(x: frame.minX - area.minX, y: area.maxY - frame.maxY)
        placement = MiniPlayerPlacement(mode: layout.mode, isPinned: layout.isPinned, displayID: id,
                                        topLeft: position, width: min(600, max(320, frame.width)))
        persistPlacement()
    }

    private func persistPlacement() {
        guard let placement, let data = try? PropertyListEncoder().encode(placement) else { return }
        preferences.set(data, forKey: Self.placementKey)
    }

    private func restoredFrame(for placement: MiniPlayerPlacement, panelHeight: CGFloat = 0) -> CGRect? {
        placement.restoredFrame(on: NSScreen.screens.compactMap { screen in
            screen.miniPlayerDisplayID.map { ($0, screen.visibleFrame) }
        }, panelHeight: panelHeight)
    }

    @objc private func displayConfigurationChanged() {
        guard let window, let placement, let frame = restoredFrame(for: placement, panelHeight: layout.panelHeight)
        else { return }
        panelAnimation?.stop()
        resize = nil
        proposedResizeFrame = nil
        layout.resizeEdge = nil
        layout.controlResizeOrigin = nil
        layout.panelHeight = frame.height - layout.controlHeight(width: frame.width)
        applyFrame(frame, to: window)
    }

    private func applyFrame(_ frame: CGRect, to window: NSWindow, animate: Bool = false) {
        applyingFrame = true
        defer { applyingFrame = false }
        window.setFrame(frame, display: true, animate: animate)
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        panelAnimation?.stop()
        guard let window, let screen = window.screen else { return }
        let start = (window as? MiniPlayerWindow)?.resizeMouseDown
        let frame = start?.frame ?? window.frame
        let pointer: CGPoint
        if let start {
            pointer = start.pointer
        } else if let event = NSApp.currentEvent, event.type == .leftMouseDown {
            pointer = window.convertPoint(toScreen: event.locationInWindow)
        } else {
            pointer = NSEvent.mouseLocation
        }
        let edge = MiniPlayerGeometry.nativeResizeEdge(at: pointer, frame: frame)
        resize = (frame, pointer, edge, screen.visibleFrame)
        layout.beginResize(edge)
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard let resize else { return sender.inLiveResize ? sender.frame.size : frameSize }
        let pointer = NSEvent.mouseLocation
        let delta = CGSize(width: pointer.x - resize.pointer.x, height: pointer.y - resize.pointer.y)
        let frame = MiniPlayerGeometry.resize(resize.frame, edge: resize.edge, delta: delta, screen: resize.screen,
                                               mode: layout.mode, panelHeight: layout.panelHeight)
        proposedResizeFrame = frame
        return frame.size
    }

    func windowDidResize(_ notification: Notification) {
        guard resize != nil, let window, let proposedResizeFrame,
              window.frame.origin != proposedResizeFrame.origin else { return }
        window.setFrameOrigin(proposedResizeFrame.origin)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window, let resize else { return }
        self.resize = nil
        proposedResizeFrame = nil
        let target = layout.finishResize(window.frame, screen: resize.screen, bottom: resize.edge == .bottom)
        applyFrame(target, to: window, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        savePlacement(target, on: window.screen)
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        panelAnimation?.invalidate()
        panelAnimation = nil
        resize = nil
        proposedResizeFrame = nil
        window?.contentView = nil
        window?.delegate = nil
        window = nil
        layout.isPinned = false
        layout.mode = .normal
        layout.panelHeight = 0
        layout.selectedPanel = .lyrics
        layout.resizeEdge = nil
        layout.controlResizeOrigin = nil
        let onClose = onClose
        self.onClose = nil
        onClose?()
    }
}

private extension NSScreen {
    var miniPlayerDisplayID: UInt32? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

/// Lay out each visible frame so AppKit never stretches the already-collapsed content.
@MainActor
private final class MiniPlayerPanelAnimation: NSObject {
    private weak var window: NSWindow?
    private var startFrame = CGRect.zero
    private var target = CGRect.zero
    private var duration: TimeInterval = 0
    private var link: CADisplayLink?
    private var startedAt: TimeInterval?
    var isRunning: Bool { link?.isPaused == false }

    init(window: NSWindow) {
        self.window = window
        super.init()
        let link = window.displayLink(target: self, selector: #selector(tick(_:)))
        self.link = link
        link.isPaused = true
        link.add(to: .main, forMode: .common)
    }

    func start(to target: CGRect) {
        guard let window else { return }
        self.target = target
        startFrame = window.frame
        duration = window.animationResizeTime(target)
        startedAt = nil
        link?.isPaused = false
    }

    func stop() {
        link?.isPaused = true
    }

    func invalidate() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let window else { stop(); return }
        let start = startedAt ?? link.timestamp
        startedAt = start
        let progress = duration > 0 ? min(1, max(0, (link.targetTimestamp - start) / duration)) : 1
        let t = progress * progress * (3 - 2 * progress)
        var frame = target
        frame.origin.y = startFrame.minY + (target.minY - startFrame.minY) * t
        frame.size.height = startFrame.height + (target.height - startFrame.height) * t
        if frame != window.frame { window.setFrame(frame, display: false) }
        if progress == 1 { stop() }
    }
}

final class MiniPlayerWindow: NSWindow {
    private var dragOffset: CGPoint?
    weak var dragRegion: MiniPlayerWindowDragRegion.DragView?
    private(set) var resizeMouseDown: (frame: CGRect, pointer: CGPoint)?

    func rememberMouseDown(_ event: NSEvent) {
        // Native tracking can move the pointer inside before live-resize notification arrives.
        resizeMouseDown = (frame, convertPoint(toScreen: event.locationInWindow))
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { close() }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            dragOffset = nil
            if !event.modifierFlags.contains(.control), let dragRegion, dragRegion.window === self,
               dragRegion.canDrag(at: event.locationInWindow),
               frame.insetBy(dx: 4, dy: 4).contains(convertPoint(toScreen: event.locationInWindow)) {
                let pointer = convertPoint(toScreen: event.locationInWindow)
                dragOffset = CGPoint(x: pointer.x - frame.minX, y: pointer.y - frame.minY)
                return
            }
            rememberMouseDown(event)
        } else if let dragOffset {
            if event.type == .leftMouseDragged {
                let pointer = convertPoint(toScreen: event.locationInWindow)
                var proposed = frame
                proposed.origin = CGPoint(x: pointer.x - dragOffset.x, y: pointer.y - dragOffset.y)
                let display = NSScreen.screens.first { $0.frame.contains(pointer) }
                setFrameOrigin(constrainFrameRect(proposed, to: display).origin)
                return
            }
            if event.type == .leftMouseUp {
                self.dragOffset = nil
                return
            }
        }
        super.sendEvent(event)
        if event.type == .leftMouseDown || event.type == .leftMouseUp { resizeMouseDown = nil }
    }
}

// Full-size content overlaps the native title bar; transparent hosts otherwise allow implicit window dragging.
final class MiniPlayerHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { false }
}

private final class MiniPlayerContentView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
}
