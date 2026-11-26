import AppKit

@MainActor
final class AppLifecycle: NSObject, NSApplicationDelegate {
    let updates = AppUpdates()
    var bootstrap: AppBootstrap?
    var tray: TrayController?
    var playbackMenuTitle: (() -> String)?
    private var termination: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        for name in [NSMenu.didAddItemNotification, NSMenu.didChangeItemNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(mainMenuChanged(_:)), name: name, object: nil)
        }
        hideEmptyViewMenu()
        tray?.start()
        updates.start()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        hideEmptyViewMenu()
    }

    @objc private func mainMenuChanged(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu, menu === NSApp.mainMenu else { return }
        hideEmptyViewMenu()
    }

    private func hideEmptyViewMenu() {
        // SwiftUI keeps a separator-only View menu immediately before custom commands.
        guard let title = playbackMenuTitle?(), let menu = NSApp.mainMenu,
              let index = menu.items.firstIndex(where: { $0.title == title }), index > 0
        else { return }
        let item = menu.item(at: index - 1)
        guard let item, !item.isHidden, let submenu = item.submenu,
              submenu.items.allSatisfy(\.isSeparatorItem)
        else { return }
        item.isHidden = true
    }

    /// URL-scheme launches (e.g. `airmedy://auth?token=…`) arrive here even with no window open.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let bootstrap else { return }
        let lastFm = bootstrap.lastFm
        for url in urls where LastFmService.isCallback(url) {
            if LastFmService.token(in: url) == nil {
                // Shape only: never log the token value.
                let token = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "token" }?.value
                bootstrap.lastFmLog.error("Rejected Last.fm callback: tokenLength=\(token?.count ?? -1)")
            }
            Task { await lastFm.handleCallback(url) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        tray?.hidePanel()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let bootstrap else {
            tray?.stop()
            return .terminateNow
        }
        guard termination == nil else { return .terminateLater }
        termination = Task {
            do {
                try await bootstrap.shutdown()
                tray?.stop()
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                let alert = NSAlert(error: error)
                alert.runModal()
                termination = nil
                sender.reply(toApplicationShouldTerminate: false)
            }
        }
        return .terminateLater
    }
}
