import AppKit
import SwiftUI
import Observation

struct LiquidGlassContextMenu: ViewModifier {
    struct Item {
        let title: LocalizedStringKey
        let icon: String
        var isEnabled = true
        var dividerBefore = false
        var sectionTitle: LocalizedStringKey? = nil
        var isSelected = false
        var trailingIcon: String? = nil
        var submenu: [Item] = []
        var role: ButtonRole? = nil
        var help: LocalizedStringKey? = nil
        var action: () -> Void = {}
    }

    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    let items: [Item]
    @State private var presenter = LiquidGlassContextMenuPresenter()

    func body(content: Content) -> some View {
        content
            .overlay {
                if !items.isEmpty {
                    ContextClickTarget { point in
                        presenter.present(at: point, reduceMotion: reduceMotion) { [weak presenter] in
                            LiquidGlassContextMenuItems(items: items, close: { presenter?.close() })
                                .environment(\.themePalette, palette)
                                .environment(\.locale, locale)
                                .preferredColorScheme(palette.theme.colorScheme)
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            .accessibilityActions {
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    Button(item.title, role: item.role, action: item.action)
                        .disabled(!item.isEnabled)
                }
            }
            .onDisappear { presenter.closeImmediately() }
    }
}

struct LiquidGlassContextMenuItems: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.liquidGlassMenuCollapsing) private var collapsing
    let items: [LiquidGlassContextMenu.Item]
    var drawsSurface = true
    var returnToParent: (() -> Void)? = nil
    let close: () -> Void
    @FocusState private var focusedItem: Int?
    @State private var openSubmenu: Int?

    var body: some View {
        VStack(spacing: 2) {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                if index > 0 && item.dividerBefore {
                    Divider().overlay(palette.separator).padding(.horizontal, 8).padding(.vertical, 4)
                }
                if let sectionTitle = item.sectionTitle {
                    Text(sectionTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.top, 4)
                        .accessibilityAddTraits(.isHeader)
                }
                menuRow(item, at: index)
                    .disabled(!item.isEnabled)
                    .focusable(item.isEnabled)
                    .focusEffectDisabled()
                    .focused($focusedItem, equals: index)
            }
        }
        .padding(6)
        .frame(minWidth: 240)
        .fixedSize(horizontal: true, vertical: true)
        .background(drawsSurface && reduceTransparency ? palette.surface : .clear, in: .rect(cornerRadius: 16))
        .glassEffect(drawsSurface ? .regular : .identity, in: .rect(cornerRadius: 16))
        .defaultFocus($focusedItem, nextFocus(from: nil, movingDown: true), priority: .userInitiated)
        .onMoveCommand { direction in
            switch direction {
            case .down: focusedItem = nextFocus(from: focusedItem, movingDown: true)
            case .up: focusedItem = nextFocus(from: focusedItem, movingDown: false)
            case .right:
                if let focusedItem, items.indices.contains(focusedItem), !items[focusedItem].submenu.isEmpty {
                    openSubmenu = focusedItem
                }
            case .left: returnToParent?()
            @unknown default: break
            }
        }
        .onExitCommand(perform: returnToParent ?? close)
        // Dismiss an open submenu through its own popover transition while the parent menu collapses.
        .onChange(of: collapsing) { _, collapsing in
            if collapsing { openSubmenu = nil }
        }
    }

    func nextFocus(from current: Int?, movingDown: Bool) -> Int? {
        let enabled = items.indices.filter { items[$0].isEnabled }
        if movingDown {
            return enabled.first { $0 > (current ?? -1) } ?? enabled.first
        }
        return enabled.last { $0 < (current ?? items.endIndex) } ?? enabled.last
    }

    @ViewBuilder private func menuRow(_ item: LiquidGlassContextMenu.Item, at index: Int) -> some View {
        if item.submenu.isEmpty {
            menuItem(item) {
                close()
                item.action()
            }
        } else {
            menuItem(item) { openSubmenu = index }
                .popover(isPresented: submenuPresentation(at: index), arrowEdge: .trailing) {
                    LiquidGlassContextMenuItems(items: item.submenu, drawsSurface: false, returnToParent: {
                        openSubmenu = nil
                        focusedItem = index
                    }, close: close)
                    .environment(\.locale, locale)
                }
        }
    }

    private func submenuPresentation(at index: Int) -> Binding<Bool> {
        Binding(get: { openSubmenu == index }, set: { presented in
            if presented { openSubmenu = index }
            else if openSubmenu == index { openSubmenu = nil }
        })
    }

    private func menuItem(_ item: LiquidGlassContextMenu.Item, action: @escaping () -> Void) -> some View {
        Button(role: item.role, action: action) {
            HStack {
                Label { Text(item.title) } icon: {
                    Image(systemName: item.icon).frame(width: 20)
                }
                Spacer(minLength: 0)
                if let icon = item.submenu.isEmpty ? item.trailingIcon ?? (item.isSelected ? "checkmark" : nil) : "chevron.right" {
                    Group {
                        if icon == "checkmark" {
                            Image(systemName: icon)
                        } else {
                            Image(systemName: icon).foregroundStyle(palette.muted)
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            .font(.system(size: 13))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(LiquidGlassContextMenuButtonStyle())
        .help(Text(item.help ?? ""))
        .accessibilityAddTraits(item.isSelected ? .isSelected : [])
    }
}

private struct LiquidGlassContextMenuButtonStyle: ButtonStyle {
    @Environment(\.themePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let foreground = configuration.role == .destructive ? Color.red : palette.text
        configuration.label
            .foregroundStyle(foreground.opacity(isEnabled ? 1 : 0.4))
            .background(palette.text.opacity(isEnabled && (hovered || isFocused || configuration.isPressed) ? 0.1 : 0),
                        in: .rect(cornerRadius: 10))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
            .onHover { hovered = $0 }
    }
}

struct ContextClickTarget: NSViewRepresentable {
    let open: (CGPoint) -> Void

    func makeNSView(context: Context) -> ClickView { ClickView() }

    func updateNSView(_ view: ClickView, context: Context) { view.open = open }

    final class ClickView: NSView {
        var open: ((CGPoint) -> Void)?
        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard acceptsFirstMouse(for: NSApp.currentEvent) else { return nil }
            return super.hitTest(point)
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            guard let event else { return false }
            return event.type == .rightMouseDown
                || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        }

        override func rightMouseDown(with event: NSEvent) {
            _ = menu(for: event)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard acceptsFirstMouse(for: event), let window else { return nil }
            let location = event.locationInWindow
            let point = event.window?.convertPoint(toScreen: location) ?? location
            // Let AppKit finish routing the click and any window activation before the panel takes key focus.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                self.open?(point)
            }
            return nil
        }

        override func mouseDown(with event: NSEvent) {
            _ = menu(for: event)
        }
    }
}

@MainActor
final class LiquidGlassContextMenuPresenter: NSObject {
    @Observable final class Expansion {
        var expanded = false
        var closing = false
    }

    private(set) var panel: NSPanel?
    private var expansion = Expansion()
    private var eventMonitor: Any?
    private var outsideAppMonitor: Any?
    private var reduceMotion = false
    private var closing = false
    private var onDismiss: (() -> Void)?

    func present<Menu: View>(at point: CGPoint, reduceMotion: Bool, onDismiss: (() -> Void)? = nil,
                             @ViewBuilder content: () -> Menu) {
        closeImmediately()
        self.reduceMotion = reduceMotion
        let expansion = Expansion()
        self.expansion = expansion
        let menu = content()
        let size = NSHostingView(rootView: menu.padding(20)).fittingSize
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        guard let screen else {
            onDismiss?()
            return
        }
        self.onDismiss = onDismiss
        let frame = Self.frame(at: point, size: size, visibleFrame: screen.visibleFrame)
        let anchor = UnitPoint(x: min(1, max(0, (point.x - frame.minX) / frame.width)),
                               y: min(1, max(0, (frame.maxY - point.y) / frame.height)))
        let panel = MenuPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.contentView = NSHostingView(rootView: LiquidGlassContextMenuSurface(
            expansion: expansion, reduceMotion: reduceMotion, anchor: anchor, menu: menu
        ).task {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.22)) {
                expansion.expanded = true
            }
        })
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        NotificationCenter.default.addObserver(self, selector: #selector(menuWindowResignedKey),
                                               name: NSWindow.didResignKeyNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(dismissMenu),
                                               name: NSApplication.didResignActiveNotification, object: nil)
        let dismissalEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: dismissalEvents) { [weak self, weak panel] event in
            guard let self, let panel, !Self.belongsToMenu(event.window, panel: panel) else { return event }
            self.close()
            return event.type == .scrollWheel ? event : nil
        }
        outsideAppMonitor = NSEvent.addGlobalMonitorForEvents(matching: dismissalEvents) { [weak self] _ in
            self?.close()
        }
    }

    static func frame(at point: CGPoint, size: CGSize, visibleFrame: CGRect) -> CGRect {
        let bounds = visibleFrame.insetBy(dx: 8, dy: 8)
        return CGRect(x: max(bounds.minX, min(point.x - 20, bounds.maxX - size.width)),
                      y: max(bounds.minY, min(point.y + 20 - size.height, bounds.maxY - size.height)),
                      width: size.width, height: size.height)
    }

    @objc private func dismissMenu() { close() }

    @objc private func menuWindowResignedKey(_ notification: Notification) {
        guard let panel, Self.belongsToMenu(notification.object as? NSWindow, panel: panel) else { return }
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel,
                  !Self.belongsToMenu(NSApp.keyWindow, panel: panel) else { return }
            self.close()
        }
    }

    private static func belongsToMenu(_ window: NSWindow?, panel: NSPanel) -> Bool {
        var current = window
        while let window = current {
            if window === panel { return true }
            current = window.parent
        }
        return false
    }

    func close() {
        guard let panel, !closing else { return }
        closing = true
        guard !reduceMotion else { return closeImmediately() }
        panel.ignoresMouseEvents = true
        expansion.closing = true
        // Open submenus observe the collapse and close with their native popover transition.
        withAnimation(.easeIn(duration: 0.14), completionCriteria: .removed) {
            expansion.expanded = false
        } completion: { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel else { return }
            self.finishClose(panel, remainingChecks: 6)
        }
    }

    /// Keeps the transparent panel until a dismissing submenu leaves, so ordering out the parent
    /// does not cut the submenu transition short. Bounded in case a child window never hides.
    private func finishClose(_ panel: NSPanel, remainingChecks: Int) {
        guard remainingChecks > 0, panel.childWindows?.contains(where: \.isVisible) == true else {
            return closeImmediately()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel else { return }
            self.finishClose(panel, remainingChecks: remainingChecks - 1)
        }
    }

    func afterDismiss(_ action: @escaping () -> Void) {
        guard panel != nil else { return action() }
        let previous = onDismiss
        onDismiss = {
            previous?()
            action()
        }
    }

    func closeImmediately() {
        let onDismiss = self.onDismiss
        self.onDismiss = nil
        NotificationCenter.default.removeObserver(self)
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        if let outsideAppMonitor { NSEvent.removeMonitor(outsideAppMonitor) }
        outsideAppMonitor = nil
        panel?.orderOut(nil)
        panel = nil
        closing = false
        onDismiss?()
    }

    private final class MenuPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }
}

struct LiquidGlassContextMenuSurface<Menu: View>: View {
    let expansion: LiquidGlassContextMenuPresenter.Expansion
    let reduceMotion: Bool
    let anchor: UnitPoint
    let menu: Menu

    var body: some View {
        menu
            .padding(20)
            .scaleEffect(expansion.expanded || reduceMotion ? 1 : 0.55, anchor: anchor)
            .opacity(expansion.expanded ? 1 : 0)
            .allowsHitTesting(expansion.expanded)
            .environment(\.liquidGlassMenuCollapsing, expansion.closing)
    }
}

extension EnvironmentValues {
    @Entry var liquidGlassMenuCollapsing = false
}

final class NativeMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func invoke() { run() }
}
