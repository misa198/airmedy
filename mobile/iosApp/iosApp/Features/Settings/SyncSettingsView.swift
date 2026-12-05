import SharedLogic
import SwiftUI
import UIKit

/// Pairs this phone with Airmedy Desktop and shows the session and library sync state.
struct SyncSettingsView: View {
    @Environment(SyncModel.self) private var sync
    @Environment(\.airmedyColors) private var colors
    @State private var isScannerPresented = false
    @State private var isRevokeConfirmationPresented = false
    private static let helpURL = URL(string: "https://airmedy.pages.dev/faq/mobile-sync")!

    var body: some View {
        ThemedList {
            if let desktop = sync.desktop {
                pairedSections(desktop)
            } else if sync.isPairing {
                SettingsHeroSection(title: Text("sync_waiting_title"), description: Text("sync_waiting_description")) {
                    ProgressView().controlSize(.large)
                }
            } else {
                unpairedSections
            }
        }
        .settingsPage(.sync)
        .toolbar {
            if sync.desktop == nil && !sync.isPairing {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isScannerPresented = true
                    } label: {
                        Label("sync_add_device", systemImage: "plus")
                    }
                    .tint(colors.textMain)
                    .foregroundStyle(colors.textMain)
                    .accessibilityIdentifier("sync.addDevice")
                }
            }
        }
        .onAppear { sync.onSyncScreenVisible() }
        .sheet(isPresented: $isScannerPresented) {
            PairingScannerSheet { code in
                isScannerPresented = false
                sync.pair(code)
            }
        }
        .alert(
            Text("settings_sync"),
            isPresented: Binding(get: { sync.failure != nil }, set: { if !$0 { sync.clearFailure() } }),
            presenting: sync.failure
        ) { _ in
            Button("ok") { sync.clearFailure() }
        } message: { failure in
            Text(failure.message)
        }
        .confirmationDialog(
            Text("sync_revoke_confirm_title"),
            isPresented: $isRevokeConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("sync_revoke", role: .destructive) { sync.unpair() }
            Button("cancel", role: .cancel) {}
        } message: {
            Text("sync_revoke_confirm_description")
        }
    }

    // MARK: Unpaired

    @ViewBuilder
    private var unpairedSections: some View {
        SettingsHeroSection(title: Text("sync_empty_title"), description: Text("sync_empty_description")) {
            SettingsHeroSymbol(systemName: "powerplug")
        }

        Section {
            helpLink
        }
    }

    // MARK: Paired

    @ViewBuilder
    private func pairedSections(_ desktop: PairedDesktop) -> some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "desktopcomputer")
                    .font(.title2)
                    .foregroundStyle(colors.textMain)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(desktop.displayName)
                        .font(.headline)
                        .foregroundStyle(colors.textMain)
                    Text("sync_device_type_desktop")
                        .font(.subheadline)
                        .foregroundStyle(colors.textMuted)
                }
                Spacer()
                ConnectionBadge(isConnected: sync.isConnected)
            }
            .accessibilityElement(children: .combine)
            Text(statusDescription)
                .font(.subheadline)
                .foregroundStyle(colors.textMuted)
        }

        Section {
            SyncProgressRow(state: sync.librarySync, isAwaitingPlan: sync.isAwaitingPlan)
        }

        Section {
            if let lastSyncedAt = sync.lastSyncedAt {
                Text(localizedFormat("sync_last_synced", lastSyncedAt.formatted(date: .abbreviated, time: .shortened)))
                    .foregroundStyle(colors.textMuted)
            } else {
                Text("sync_never_synced")
                    .foregroundStyle(colors.textMuted)
            }
        }

        if sync.libraryAnalysis.isEnabled, sync.libraryAnalysis.totalTracks > 0 {
            Section {
                LabeledContent {
                    Text(Double(sync.libraryAnalysis.percent) / 100, format: .percent)
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(colors.textMain)
                } label: {
                    Text("sync_library_analysis")
                }
                .accessibilityIdentifier("sync.libraryAnalysis")
            }
        }

        Section {
            Button("sync_revoke", role: .destructive) { isRevokeConfirmationPresented = true }
                .disabled(sync.librarySync.isRunning)
                .accessibilityIdentifier("sync.revoke")
        }
    }

    private var statusDescription: LocalizedStringKey {
        if sync.isConnected { return "sync_paired_device_description" }
        if sync.incompatibility == SyncIncompatibility.mobileoutdated { return "sync_incompatible_update_app" }
        if sync.incompatibility == SyncIncompatibility.desktopoutdated { return "sync_incompatible_update_desktop" }
        return "sync_ready_to_connect_description"
    }

    private var helpLink: some View {
        Link(destination: Self.helpURL) {
            Label {
                Text("sync_help")
            } icon: {
                Image(systemName: "info.circle")
            }
            .foregroundStyle(colors.textMain)
        }
    }
}

private struct ConnectionBadge: View {
    let isConnected: Bool
    @Environment(\.airmedyColors) private var colors

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(isConnected ? colors.success : colors.textMuted)
                .frame(width: 8, height: 8)
            Text(isConnected ? "sync_status_online" : "sync_status_offline")
                .font(.caption.weight(.semibold))
                .foregroundStyle(isConnected ? colors.success : colors.textMuted)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(colors.glass))
        .animation(.easeInOut(duration: 0.25), value: isConnected)
        .accessibilityIdentifier("sync.connectionBadge")
    }
}

private struct SyncProgressRow: View {
    let state: LibrarySyncState
    let isAwaitingPlan: Bool
    @Environment(\.airmedyColors) private var colors

    var body: some View {
        switch state {
        case .running(_, let completed, let total):
            VStack(alignment: .leading, spacing: 8) {
                Text(total == 0 ? "sync_progress_connecting" : "sync_progress_syncing")
                    .foregroundStyle(colors.textMain)
                if total > 0 {
                    ProgressView(value: Double(completed), total: Double(total))
                        .tint(colors.primary)
                    Text(Double(completed) / Double(total), format: .percent.precision(.fractionLength(0)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(colors.textMuted)
                } else {
                    ProgressView().frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .accessibilityIdentifier("sync.progress")
        case .failed(_, let required?, let available?):
            VStack(alignment: .leading, spacing: 4) {
                Text("sync_insufficient_storage_title").foregroundStyle(colors.textMain)
                Text(localizedFormat("sync_insufficient_storage_description", bytes(required), bytes(available)))
                    .font(.subheadline)
                    .foregroundStyle(colors.textMuted)
            }
        case .failed:
            Label("sync_notification_failed", systemImage: "exclamationmark.triangle")
                .foregroundStyle(colors.textMain)
        case .completed:
            Label("sync_notification_complete", systemImage: "checkmark.circle")
                .foregroundStyle(colors.textMain)
        case .idle:
            if isAwaitingPlan {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("sync_notification_waiting").foregroundStyle(colors.textMain)
                }
            }
        }
    }

    private func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
}

extension PairingFailure {
    var message: LocalizedStringKey {
        switch self {
        case is PairingFailureAlreadyPaired: "sync_error_already_paired"
        case is PairingFailureInvalidQr: "sync_error_invalid_qr"
        case is PairingFailureTimedOut: "sync_error_timeout"
        case is PairingFailureRejected: "sync_error_rejected"
        case is PairingFailureExpired: "sync_error_expired"
        case is PairingFailureInvalidResponse: "sync_error_invalid_response"
        default: "sync_error_transport"
        }
    }
}

#Preview {
    NavigationStack {
        SyncSettingsView()
    }
    .environment(SyncModel())
}
