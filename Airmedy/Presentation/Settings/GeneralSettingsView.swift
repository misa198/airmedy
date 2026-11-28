import AppKit
import ServiceManagement
import SwiftUI

struct GeneralSettingsView: View {
    let appearance: AppearanceState
    @Environment(TrayPreferences.self) private var tray: TrayPreferences?

    var body: some View {
        ScrollView {
            VStack(spacing: 32) {
                BehaviorSettingsSection()
                AppearanceSettingsSection(appearance: appearance)
                if let tray { TraySettingsSection(preferences: tray) }
            }
            .settingsPageLayout()
        }
    }
}

private struct BehaviorSettingsSection: View {
    @Environment(AppUpdates.self) private var updates: AppUpdates?
    @State private var loginStatus: SMAppService.Status = .notRegistered
    @State private var loginError: String?

    private let loginItemsAvailable = ProcessInfo.processInfo.environment["AIRMEDY_UI_TEST_PREFERENCES"] == nil

    var body: some View {
        SettingsSection("settings.behavior.title", symbol: "gearshape") {
            PlaybackSettingCard {
                PlaybackSettingRow("settings.behavior.start_at_login") {
                    Text("settings.behavior.start_at_login_desc")
                    if loginStatus == .requiresApproval {
                        Button("settings.behavior.approve_login_item") {
                            SMAppService.openSystemSettingsLoginItems()
                        }
                        .buttonStyle(.link)
                    }
                    if let loginError {
                        Text(loginError)
                    }
                } control: {
                    Toggle("settings.behavior.start_at_login", isOn: Binding(
                        get: { loginStatus == .enabled || loginStatus == .requiresApproval },
                        set: setStartAtLogin
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(!loginItemsAvailable)
                    .accessibilityIdentifier("behavior.startAtLogin")
                }

                PlaybackSettingDivider()

                PlaybackSettingRow("settings.updates.automatic") {
                    if updates?.isAvailable != true {
                        Text("settings.updates.unavailable")
                    }
                } control: {
                    Toggle("settings.updates.automatic", isOn: Binding(
                        get: { updates?.automaticallyChecks ?? false },
                        set: { updates?.setAutomaticallyChecks($0) }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(updates?.isAvailable != true)
                    .accessibilityIdentifier("updates.automatic")
                }
            }
        }
        .onAppear(perform: refreshLoginStatus)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLoginStatus()
        }
    }

    private func refreshLoginStatus() {
        guard loginItemsAvailable else { return }
        loginStatus = SMAppService.mainApp.status
    }

    private func setStartAtLogin(_ enabled: Bool) {
        loginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            loginError = error.localizedDescription
        }
        refreshLoginStatus()
    }
}
