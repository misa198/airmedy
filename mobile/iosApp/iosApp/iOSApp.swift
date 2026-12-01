import SwiftUI

@main
struct iOSApp: App {
    @State private var router = AppRouter()
    @State private var themePreferences = ThemePreferences()
    /// App-scoped: pairing and the desktop session outlive any one screen.
    @State private var syncModel = SyncModel()

    var body: some Scene {
        WindowGroup {
            AppShellView(router: router)
                .environment(themePreferences)
                .environment(syncModel)
                .airmedyTheme(themePreferences.themeMode)
                .onOpenURL(perform: open)
        }
    }

    /// An `airmedy://pair/v2` link copied from the desktop opens Sync Settings and pairs.
    private func open(_ url: URL) {
        guard url.scheme == "airmedy", url.host == "pair" else { return }
        router.select(.settings)
        router.popToRoot(.settings)
        router.push(SettingsRoute.sync, in: .settings)
        syncModel.openPairingLink(url.absoluteString)
    }
}
