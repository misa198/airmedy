import AppKit
import UserNotifications

@MainActor
final class AppLifecycle: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let updates = AppUpdates()
    var bootstrap: AppBootstrap?
    var tray: TrayController?
    var playbackMenuTitle: (() -> String)?
    var audioMenuTitle: (() -> String)?
    private var termination: Task<Void, Never>?

    func applicationWillFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                           willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.identifier.hasPrefix(MacTrackNotifier.requestPrefix) ? [.banner, .list] : []
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                           didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              response.notification.request.identifier.hasPrefix(MacTrackNotifier.requestPrefix) else { return }
        await showMainWindow()
    }

    private func showMainWindow() {
        tray?.hidePanel()
        NSApp.unhide(nil)
        tray?.openMainWindow?()
        NSApp.activate()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        for name in [NSMenu.didAddItemNotification, NSMenu.didChangeItemNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(mainMenuChanged(_:)), name: name, object: nil)
        }
        hideEmptyViewMenu()
        updateEqualizerMenuIcon()
        tray?.start()
        updates.start()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        hideEmptyViewMenu()
        updateEqualizerMenuIcon()
    }

    @objc private func mainMenuChanged(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu else { return }
        if menu === NSApp.mainMenu { hideEmptyViewMenu() }
        updateEqualizerMenuIcon(changedMenu: menu)
    }

    private func updateEqualizerMenuIcon(changedMenu: NSMenu? = nil) {
        guard let title = audioMenuTitle?(), let mainMenu = NSApp.mainMenu,
              let audioMenu = mainMenu.items.first(where: { $0.title == title })?.submenu,
              changedMenu == nil || changedMenu === mainMenu || changedMenu === audioMenu,
              let item = audioMenu.items.first, !item.isSeparatorItem, item.offStateImage == nil else { return }
        // Set the image before AppKit lays out the state column when the menu opens.
        item.offStateImage = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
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
