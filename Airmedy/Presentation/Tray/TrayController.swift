import AppKit
import Observation
import SwiftUI

/// App-scoped macOS menu bar integration, ported from desktop `SetupTrayPill`.
/// Left-click toggles the player panel; right-click (or Control-click) opens the
/// native Show Airmedy / Quit menu. Window closure does not affect it.
@MainActor
final class TrayController: NSObject, NSWindowDelegate {
    private static let transition = 0.24

    let preferences: TrayPreferences
    private let appearance: AppearanceState
    private let player: PlaybackModel
    private let spectrum: (any PlaybackSpectrum)?
    private let panelState = TrayPanelState()
    /// Opens a main window when none exists; captured from a SwiftUI scene.
    var openMainWindow: (() -> Void)?

    private var item: NSStatusItem?
    private var itemMode: TrayMode?
    private var pill: TrayPillRenderer?
    private var panel: TrayPanel?
    private var lastClick: (location: NSPoint, time: TimeInterval)?
    private var transitionToken = 0
    private var systemDark = TrayController.systemIsDark
    private var themeObserver: (any NSObjectProtocol)?
    private var running = false

    init(preferences: TrayPreferences, appearance: AppearanceState, player: PlaybackModel,
         spectrum: (any PlaybackSpectrum)? = nil) {
        self.preferences = preferences
        self.appearance = appearance
        self.player = player
        self.spectrum = spectrum
    }

    func start() {
        guard !running else { return }
        running = true
        player.start()
        themeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.systemDark = Self.systemIsDark
                self.sync()
            }
        }
        observe()
    }

    func stop() {
        guard running else { return }
        running = false
        if let themeObserver { DistributedNotificationCenter.default().removeObserver(themeObserver) }
        themeObserver = nil
        removeItem()
        panel?.orderOut(nil)
        panel?.delegate = nil
        panel = nil
        panelState.presented = false
        panelState.mounted = false
        player.stop()
    }

    /// A Dock reopen closes the panel, as on desktop.
    func hidePanel() {
        guard panelState.mounted, let panel else { return }
        transitionToken += 1
        let token = transitionToken
        guard !Self.reduceMotion else {
            panelState.presented = false
            finishHide(panel)
            return
        }
        // The window shadow cannot follow the shrinking SwiftUI content, so drop it.
        // The content's own opacity fades the panel; also fading the window would
        // compound the two and make it vanish early.
        panel.hasShadow = false
        withAnimation(Self.curve) { panelState.presented = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.transition) { [weak self] in
            guard let self, self.transitionToken == token else { return }
            self.finishHide(panel)
        }
    }

    // MARK: - Observation

    private func observe() {
        guard running else { return }
        withObservationTracking { sync() } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
    }

    private func sync() {
        guard running else { return }
        let language = appearance.language
        if preferences.showIcon { install(preferences.mode) } else { removeItem() }
        let panelTheme = resolve(preferences.panelTheme)
        if panelState.theme != panelTheme { panelState.theme = panelTheme }
        if panelState.language != language { panelState.language = language }
        panel?.appearance = NSAppearance(named: panelTheme == .light ? .aqua : .darkAqua)
        guard let pill else { return }
        pill.setTheme(resolve(preferences.theme))
        let snapshot = player.snapshot
        pill.update(title: TrayRules.pillTitle(snapshot.current) { language.localized($0) }, artwork: player.smallArtwork,
                    trackID: snapshot.current?.id ?? "", playing: snapshot.state == .playing,
                    vibrant: snapshot.theme?.vibrant, muted: snapshot.theme?.muted)
    }

    private func resolve(_ theme: AppTheme) -> AppTheme {
        theme.resolved(for: systemDark ? .dark : .light)
    }

    private static var systemIsDark: Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }

    private static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private static var curve: Animation { .timingCurve(0.4, 0, 0.2, 1, duration: transition) }
    private static var timing: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1) }

    // MARK: - Status item

    private func install(_ mode: TrayMode) {
        guard item == nil || itemMode != mode else { return }
        removeItem()
        let item = NSStatusBar.system.statusItem(withLength: mode == .pill ? TrayPillRenderer.width : NSStatusItem.variableLength)
        guard let button = item.button else {
            NSStatusBar.system.removeStatusItem(item)
            return
        }
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.target = self
        button.action = #selector(itemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.toolTip = "Airmedy"
        button.setAccessibilityLabel("Airmedy")
        button.setAccessibilityIdentifier("tray.item")
        if mode == .pill {
            pill = TrayPillRenderer(button: button, spectrum: spectrum)
        } else if let icon = NSImage(named: "TrayIcon")?.copy() as? NSImage {
            icon.size = NSSize(width: 18, height: 18)
            icon.isTemplate = true
            button.image = icon
        }
        self.item = item
        itemMode = mode
    }

    private func removeItem() {
        guard let item else { return }
        hidePanel()
        pill?.stop()
        pill = nil
        NSStatusBar.system.removeStatusItem(item)
        self.item = nil
        itemMode = nil
    }

    @objc private func itemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
            return
        }
        lastClick = (NSEvent.mouseLocation, ProcessInfo.processInfo.systemUptime)
        if panelState.presented { hidePanel() } else { showPanel() }
    }

    private func showMenu() {
        guard let item else { return }
        hidePanel()
        let language = appearance.language
        let menu = NSMenu()
        let show = menu.addItem(withTitle: language.localized("tray.show_airmedy"), action: #selector(showAirmedyAction), keyEquivalent: "")
        show.target = self
        let quit = menu.addItem(withTitle: language.localized("tray.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        quit.target = NSApp
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    @objc private func showAirmedyAction() { showAirmedy() }

    /// Reveals the current player window, restoring it if minimized, or opens the main window.
    func showAirmedy() {
        hidePanel()
        NSApp.unhide(nil)
        let windows = NSApp.windows.filter { !($0 is NSPanel) && $0.canBecomeKey && ($0.isVisible || $0.isMiniaturized) }
        if let window = windows.first(where: \.isKeyWindow) ?? windows.first(where: \.isVisible) ?? windows.first {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            // The status menu can be used while another app is active.
            window.orderFrontRegardless()
        } else {
            openMainWindow?()
        }
        NSApp.activate()
    }

    // MARK: - Panel

    private func showPanel() {
        guard let button = item?.button, let window = button.window, let itemScreen = window.screen else { return }
        let panel = panel ?? makePanel()
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        let click = lastClick?.location ?? NSPoint(x: frame.midX, y: frame.midY)
        let clicked = NSScreen.screens.first { $0.frame.contains(click) } ?? itemScreen
        panel.setFrameOrigin(TrayRules.panelOrigin(item: frame, itemScreen: itemScreen.frame, clickedScreen: clicked.frame,
                                                   clickedVisible: clicked.visibleFrame,
                                                   fallbackMenuBarHeight: window.frame.height, size: TrayPanelView.size))
        transitionToken += 1
        let token = transitionToken
        let wasMounted = panelState.mounted
        panelState.mounted = true
        panel.hasShadow = true
        if !wasMounted { panel.alphaValue = Self.reduceMotion ? 1 : 0 }
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.reduceMotion ? 0 : Self.transition
            context.timingFunction = Self.timing
            panel.animator().alphaValue = 1
        }
        if Self.reduceMotion {
            panelState.presented = true
        } else if wasMounted {
            withAnimation(Self.curve) { panelState.presented = true }
        } else {
            // Let the hidden state render once so the first open scales in.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.transitionToken == token else { return }
                withAnimation(Self.curve) { self.panelState.presented = true }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.transition) { [weak self] in
            guard let self, self.transitionToken == token else { return }
            self.panel?.invalidateShadow()
        }
    }

    private func finishHide(_ panel: NSPanel) {
        panel.orderOut(nil)
        panel.alphaValue = 1
        panelState.mounted = false
    }

    private func makePanel() -> TrayPanel {
        let panel = TrayPanel(contentRect: NSRect(origin: .zero, size: TrayPanelView.size),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.transient, .fullScreenAuxiliary, .moveToActiveSpace]
        panel.appearance = NSAppearance(named: panelState.theme == .light ? .aqua : .darkAqua)
        panel.setAccessibilityIdentifier("tray.panel")
        panel.onCancel = { [weak self] in self?.hidePanel() }
        let host = NSHostingView(rootView: TrayPanelView(player: player, state: panelState) { [weak self] in
            self?.showAirmedy()
        })
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: TrayPanelView.size)
        panel.contentView = host
        panel.delegate = self
        self.panel = panel
        return panel
    }

    func windowDidResignKey(_ notification: Notification) {
        let recentClick = lastClick.map { ProcessInfo.processInfo.systemUptime - $0.time < 0.3 } ?? false
        let overItem = item?.button?.window?.frame.contains(NSEvent.mouseLocation) ?? false
        if TrayRules.hideAfterFocusLoss(focused: false, pointerOverItem: recentClick || overItem) { hidePanel() }
    }
}

/// Borderless, non-activating panel that can take key focus for Escape and
/// focus-loss handling without activating Airmedy.
private final class TrayPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?() } else { super.keyDown(with: event) }
    }
}
