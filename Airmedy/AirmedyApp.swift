import SwiftUI

@main
struct AirmedyApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycle.self) private var lifecycle
    @State private var appearance: AppearanceState
    @State private var storage: AppBootstrap
    @State private var tray: TrayController
    @State private var appPlayer: PlaybackModel
    @State private var miniPlayer: MiniPlayerController
    @State private var lyricsSelection = LyricsAuxiliarySelection()
    @State private var pendingSettings: SettingsCategory?

    init() {
        // Use thin native overlay scrollers throughout the app without changing system preferences.
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["AppleShowScrollBars"] = "WhenScrolling"
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)

        let appearance = AppearanceState(preferences: Self.layoutPreferences)
        _appearance = State(initialValue: appearance)
        let storage = AppBootstrap(store: SQLiteStore(), url: Self.testDatabaseURL) {
            Locale(identifier: appearance.language.rawValue)
        }
        _storage = State(initialValue: storage)
        let appPlayer = PlaybackModel(service: storage.playback, library: storage.library, canFindLyrics: true)
        _appPlayer = State(initialValue: appPlayer)
        _miniPlayer = State(initialValue: MiniPlayerController(player: appPlayer, appearance: appearance,
                                                               preferences: Self.layoutPreferences,
                                                               lyrics: storage.lyrics, library: storage.library, playlists: storage.playlists))
        let tray = TrayController(preferences: TrayPreferences(preferences: Self.layoutPreferences), appearance: appearance,
                                  player: appPlayer, spectrum: storage.spectrum)
        _tray = State(initialValue: tray)
        // `lifecycle` reads `self`, so assign it only after every stored property is initialized.
        lifecycle.bootstrap = storage
        lifecycle.tray = tray
        lifecycle.playbackMenuTitle = { appearance.language.localized("menu.playback") }
        lifecycle.audioMenuTitle = { appearance.language.localized("menu.audio") }
        storage.start()
    }

    private static var testDatabaseURL: URL? {
        #if DEBUG
        // UI journeys and hosted unit tests must never touch the user's native store.
        if let suite = ProcessInfo.processInfo.environment["AIRMEDY_UI_TEST_PREFERENCES"] {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("AirmedyUITests-" + suite.replacingOccurrences(of: "/", with: "_"), isDirectory: true)
                .appendingPathComponent("storage.sqlite")
        }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("AirmedyTests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
                .appendingPathComponent("storage.sqlite")
        }
        #endif
        return nil
    }

    private static var layoutPreferences: UserDefaults {
        #if DEBUG
        if let suite = ProcessInfo.processInfo.environment["AIRMEDY_UI_TEST_PREFERENCES"],
           let preferences = UserDefaults(suiteName: suite) {
            return preferences
        }
        #endif
        return .standard
    }

    var body: some Scene {
        Window("Airmedy", id: "main") {
            Group {
                switch storage.status {
                case .ready:
                    ContentView(preferences: Self.layoutPreferences, library: storage.library, analysis: storage.analysis,
                                analytics: storage.analytics, playback: storage.playback,
                                lastFm: storage.lastFm, lyricsPlugins: storage.lyricsPlugins, lyrics: storage.lyrics,
                                artistArtworkPlugins: storage.artistArtworkPlugins, lyricsSelection: lyricsSelection,
                                playlists: storage.playlists, search: storage.search,
                                pairing: storage.pairing, mobileSync: storage.mobileSync,
                                dataDirectory: storage.dataDirectory, pendingSettings: $pendingSettings)
                        .modifier(MiniPlayerWindowSwitch(miniPlayer: miniPlayer))
                case .loading:
                    StorageStartupView(error: nil, retry: storage.start)
                case .failed(let error):
                    StorageStartupView(error: error, retry: storage.start)
                }
            }
                .modifier(AppAppearance(appearance: appearance))
                .environment(lifecycle.updates)
                .environment(tray.preferences)
                .background(TrayWindowOpener(tray: tray))
                .frame(minWidth: 1000, minHeight: 768)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
        .windowResizability(.contentMinSize)
        // AppLifecycle handles airmedy://auth without opening the main window.
        .handlesExternalEvents(matching: [])
        .commands {
            CommandGroup(after: .appInfo) {
                Button(appearance.language.localized("menu.check_for_updates"), action: lifecycle.updates.check)
                    .disabled(!lifecycle.updates.canCheck)
            }
            CommandGroup(replacing: .toolbar) {}
            CommandGroup(replacing: .sidebar) {}
            PlaybackCommands(language: appearance.language, player: appPlayer, ready: playbackReady)
            SettingsCommands(language: appearance.language, pendingSettings: $pendingSettings)
        }

        Window(appearance.language.localized("settings.equalizer.title"), id: "equalizer") {
            PlaybackEqualizerSection(model: appPlayer)
                .frame(width: 640)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(AppAppearance(appearance: appearance))
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()
    }

    private var playbackReady: Bool {
        if case .ready = storage.status { return true }
        return false
    }
}

private struct PlaybackCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    let language: AppLanguage
    let player: PlaybackModel
    let ready: Bool

    var body: some Commands {
        CommandMenu(language.localized("menu.playback")) {
            item("menu.play_pause", .space, [], player.toggle)
            Divider()
            item("menu.next_track", .rightArrow, .command, player.next)
            item("menu.previous_track", .leftArrow, .command, player.previous)
            Divider()
            item("menu.fast_forward", .rightArrow, [.command, .option], player.fastForward)
            item("menu.rewind", .leftArrow, [.command, .option], player.rewind)
            Divider()
            item("menu.increase_volume", .upArrow, .command, player.volumeUp)
            item("menu.decrease_volume", .downArrow, .command, player.volumeDown)
            item("menu.mute", .downArrow, [.command, .option], player.mute)
            Divider()
            item("menu.shuffle", "s", .command, player.shuffle)
            item("menu.repeat", "r", .command, player.repeatMode)
        }
        CommandMenu(language.localized("menu.audio")) {
            Button(language.localized("settings.equalizer.title")) {
                openWindow(id: "equalizer")
            }
            .disabled(!ready)
            Divider()
            Toggle(language.localized("settings.playback.prevent_sleep"), isOn: Binding(
                get: { player.snapshot.preventSleep }, set: player.preventSleep
            ))
            .disabled(!ready)
            Toggle(language.localized("settings.playback.crossfade"), isOn: Binding(
                get: { player.snapshot.crossfadeSeconds > 0 },
                set: { player.crossfade($0 ? PlaybackModel.defaultCrossfadeSeconds : 0) }
            ))
            .disabled(!ready)
            Toggle(language.localized("settings.normalization.title"), isOn: Binding(
                get: { player.snapshot.normalizationEnabled }, set: player.normalizationEnabled
            ))
            .disabled(!ready || !player.snapshot.analysisEnabled)
        }
    }

    private func item(_ key: String, _ shortcut: KeyEquivalent,
                      _ modifiers: EventModifiers, _ action: @escaping () -> Void) -> some View {
        Button(language.localized(key), action: action)
            .keyboardShortcut(shortcut, modifiers: modifiers)
            .disabled(!ready)
    }
}

private struct MiniPlayerWindowSwitch: ViewModifier {
    let miniPlayer: MiniPlayerController
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    func body(content: Content) -> some View {
        content.environment(\.showMiniPlayer, {
            let openWindow = openWindow
            miniPlayer.show(onClose: { openWindow(id: "main") })
            dismissWindow(id: "main")
        })
    }
}

/// Lets the menu bar's Show Airmedy reopen the main window after it closes.
private struct TrayWindowOpener: View {
    let tray: TrayController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear.onAppear {
            let openWindow = openWindow
            tray.openMainWindow = { openWindow(id: "main") }
        }
    }
}

private struct SettingsCommands: Commands {
    @FocusedValue(\.mainLayout) private var layout
    @Environment(\.openWindow) private var openWindow
    let language: AppLanguage
    @Binding var pendingSettings: SettingsCategory?

    private let navigationCategories: [SettingsCategory] = [.library, .integrations, .playback, .mobileDevices]

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("sidebar.settings") {
                showSettings(.general)
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandMenu(language.localized("menu.navigation")) {
            ForEach(navigationCategories) { category in
                Button {
                    showSettings(category)
                } label: {
                    Label(language.localized(category.titleKey), systemImage: category.symbol)
                        .labelStyle(.titleAndIcon)
                }
            }
        }
    }

    private func showSettings(_ category: SettingsCategory) {
        if let layout {
            layout.showSettings(category)
        } else {
            pendingSettings = category
            openWindow(id: "main")
        }
    }
}
