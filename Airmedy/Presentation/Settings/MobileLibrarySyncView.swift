import Observation
import SwiftUI

/// Desktop `MobileLibrarySyncView.vue`: choose the whole library or a selection of one kind,
/// start or cancel a plan and follow the mobile's receipts.
@MainActor
@Observable
final class MobileLibrarySyncModel {
    enum Mode: Hashable { case all, selected }

    struct Item: Identifiable, Equatable {
        let id: String
        let label: String
        let detail: String
    }

    static let kinds: [MobileSyncScope.Kind] = [.artists, .albums, .genres, .playlists]

    let deviceID: String
    private let pairing: PairingService
    private let sync: MobileLibrarySyncService
    private let library: LibraryService
    private let playlists: PlaylistService
    private(set) var device: TrustedMobileDevice?
    private(set) var plan: MobileSyncPlan?
    private(set) var items: [MobileSyncScope.Kind: [Item]] = [:]
    private(set) var preparing = false
    private(set) var loaded = false
    private var host = ""
    var mode = Mode.all
    var kind = MobileSyncScope.Kind.artists
    var query = ""
    var selection: [MobileSyncScope.Kind: Set<String>] = [:]
    var replacePrompt = false
    var storageShortfall: MobileSyncStorageShortfall?
    var failure: String?

    init(deviceID: String, pairing: PairingService, sync: MobileLibrarySyncService, library: LibraryService,
         playlists: PlaylistService) {
        self.deviceID = deviceID
        self.pairing = pairing
        self.sync = sync
        self.library = library
        self.playlists = playlists
    }

    var inProgress: Bool { preparing || plan?.isActive == true }

    var scope: MobileSyncScope {
        mode == .all ? .all : MobileSyncScope(kind: kind, selectedIDs: (selection[kind] ?? []).sorted())
    }

    var canSync: Bool {
        device?.online == true && !inProgress && !host.isEmpty && (mode == .all || !(selection[kind] ?? []).isEmpty)
    }

    var progress: Double {
        guard let plan else { return 0 }
        if plan.status == .complete { return 1 }
        guard plan.total > 0 else { return 0 }
        return Double(plan.completed) / Double(plan.total)
    }

    var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var visibleItems: [Item] {
        let needle = searchTerm
        let all = items[kind] ?? []
        guard !needle.isEmpty else { return all }
        return all.filter { $0.label.localizedStandardContains(needle) }
    }

    func isSelected(_ id: String) -> Bool { selection[kind]?.contains(id) == true }

    func toggle(_ id: String) {
        guard !inProgress else { return }
        if selection[kind, default: []].remove(id) == nil { selection[kind, default: []].insert(id) }
    }

    func load() async {
        do {
            device = try await pairing.trustedDevices().first { $0.deviceID == deviceID }
            let status = await pairing.status()
            host = status.addresses.first?.ip ?? ""
            if let plan = try await sync.status(deviceID: deviceID) { apply(plan) }
            async let artists = library.allArtists()
            async let albums = library.allAlbums()
            async let genres = library.allGenres()
            async let playlistRows = playlists.playlists()
            items = [
                .artists: try await artists.map { Item(id: $0.id, label: $0.name, detail: "") },
                .albums: try await albums.map { album in
                    Item(id: album.id, label: album.title, detail: album.artists.map(\.name).joined(separator: ", "))
                },
                .genres: try await genres.map { Item(id: $0.id, label: $0.name, detail: "") },
                .playlists: try await playlistRows.filter { !$0.isFavorites && !$0.isSmart }
                    .map { Item(id: $0.id, label: $0.name, detail: "") },
            ]
        } catch {
            failure = error.localizedDescription
        }
        loaded = true
    }

    func observeSync() async {
        for await plan in await sync.updates() where plan.deviceID == deviceID {
            if Task.isCancelled { return }
            apply(plan)
        }
    }

    func observeDevice() async {
        for await event in await pairing.updates() where event == .devicesChanged {
            if Task.isCancelled { return }
            device = try? await pairing.trustedDevices().first { $0.deviceID == deviceID }
        }
    }

    /// Ignores older snapshots of the same plan so progress never moves backwards.
    private func apply(_ updated: MobileSyncPlan) {
        if let current = plan, current.id == updated.id,
           (!current.isActive && updated.isActive) || updated.completed < current.completed { return }
        plan = updated
        if updated.scope.kind == .all {
            mode = .all
        } else {
            mode = .selected
            kind = updated.scope.kind
            selection = [updated.scope.kind: Set(updated.scope.selectedIDs)]
        }
        if updated.storageShortfall != nil { storageShortfall = updated.storageShortfall }
    }

    func start(replace: Bool = false) {
        guard canSync else { return }
        if !replace, let plan, plan.isActive, !plan.scope.sameSelection(as: scope) {
            replacePrompt = true
            return
        }
        preparing = true
        storageShortfall = nil
        let scope = scope
        Task {
            do {
                apply(try await sync.sync(deviceID: deviceID, scope: scope, host: host, replace: replace))
            } catch MobileSyncError.replaceRequired {
                replacePrompt = true
            } catch is CancellationError {
            } catch {
                failure = error.localizedDescription
            }
            preparing = false
        }
    }

    func cancel() {
        Task {
            do {
                if let plan = try await sync.cancel(deviceID: deviceID) { apply(plan) }
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

struct MobileLibrarySyncView: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @State private var model: MobileLibrarySyncModel
    let back: () -> Void

    init(deviceID: String, pairing: PairingService, sync: MobileLibrarySyncService, library: LibraryService,
         playlists: PlaylistService, back: @escaping () -> Void) {
        _model = State(initialValue: MobileLibrarySyncModel(deviceID: deviceID, pairing: pairing, sync: sync,
                                                            library: library, playlists: playlists))
        self.back = back
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            LiquidGlassIconButton(title: "mobile_sync.back", systemImage: "chevron.backward", action: back)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("mobile_sync.back")

            header
            SettingsCard {
                scopePicker
                if let plan = model.plan, plan.storageShortfall == nil { progress(plan) }
                if model.mode == .selected { selectionList }
            }
            .frame(maxHeight: model.mode == .selected ? .infinity : nil, alignment: .top)
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .settingsPageLayout()
        .task { await model.load() }
        .task { await model.observeSync() }
        .task { await model.observeDevice() }
        .sheet(isPresented: $model.replacePrompt) {
            AppDialog(title: "mobile_sync.replace_title", confirmLabel: "mobile_sync.replace",
                      onCancel: { model.replacePrompt = false },
                      onConfirm: { model.replacePrompt = false; model.start(replace: true) }) {
                Text("mobile_sync.replace_desc").foregroundStyle(palette.muted)
            }
        }
        .sheet(item: Binding(get: { model.storageShortfall.map(ShortfallAlert.init) }, set: { if $0 == nil { model.storageShortfall = nil } })) { alert in
            AppModal(title: "mobile_sync.insufficient_storage_title") {
                Text("mobile_sync.insufficient_storage_description \(bytes(alert.value.requiredBytes)) \(bytes(alert.value.availableBytes))")
                    .foregroundStyle(palette.muted)
                    .accessibilityIdentifier("mobile_sync.storage_error")
            } actions: {
                AppButton(title: "common.close", prominent: true) { model.storageShortfall = nil }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .alert("common.error", isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })) {
            Button("common.ok") { model.failure = nil }
        } message: { Text(model.failure ?? "") }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            HStack(spacing: 12) {
                Group {
                    if let name = model.device?.displayName { Text(verbatim: name) } else { Text("mobile_sync.title") }
                }
                .font(.system(size: 28, weight: .bold))
                .lineLimit(2)
                OnlineBadge(online: model.device?.online == true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if model.plan?.isActive == true {
                Button("common.cancel", systemImage: "xmark", action: model.cancel)
                    .buttonStyle(SettingsActionStyle())
                    .disabled(model.preparing)
                    .accessibilityIdentifier("mobile_sync.cancel")
            }
            Button { model.start() } label: {
                Label("mobile_sync.sync", systemImage: "arrow.triangle.2.circlepath")
                    .symbolEffect(.rotate, isActive: model.inProgress)
            }
            .buttonStyle(SettingsActionStyle(primary: true, weight: .regular))
            .disabled(!model.canSync)
            .accessibilityIdentifier("mobile_sync.sync")
        }
    }

    private var scopePicker: some View {
        Picker("mobile_sync.title", selection: $model.mode) {
            Text(verbatim: localized("mobile_sync.entire_library")).tag(MobileLibrarySyncModel.Mode.all)
            Text(verbatim: localized("mobile_sync.selected_items")).tag(MobileLibrarySyncModel.Mode.selected)
        }
        .pickerStyle(.radioGroup)
        .labelsHidden()
        .disabled(model.inProgress)
        .accessibilityIdentifier("mobile_sync.scope")
    }

    private func progress(_ plan: MobileSyncPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(model.preparing ? "mobile_sync.preparing" : plan.status == .complete ? "mobile_sync.complete" : "mobile_sync.pending")
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                if !model.preparing {
                    Text(model.progress, format: .percent.precision(.fractionLength(0)))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(palette.muted)
                }
            }
            if model.preparing {
                ProgressView().progressViewStyle(.linear)
            } else {
                ProgressView(value: model.progress).progressViewStyle(.linear)
            }
            Group {
                if let date = plan.lastCompletedAt {
                    Text("settings.mobile_pairing.last_synced \(date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale)))")
                } else {
                    Text(model.inProgress ? "settings.sync.syncing" : "settings.mobile_pairing.never_synced")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(palette.muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("mobile_sync.progress")
    }

    private var selectionList: some View {
        let tableShape = RoundedRectangle(cornerRadius: 10)
        let stripe = Color(nsColor: LibraryTableStyle.alternating(palette))
        let visibleItems = model.visibleItems

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                AppTabSwitcher(selection: $model.kind, options: MobileLibrarySyncModel.kinds,
                               label: "mobile_sync.selected_items", title: kindTitle)
                Spacer(minLength: 0)
                LiquidGlassInput(placeholder: searchPlaceholder, text: $model.query, kind: .search)
                    .frame(maxWidth: 260)
            }
            List {
                ForEach(visibleItems.enumerated(), id: \.element.id) { index, item in
                    selectionRow(item)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(index.isMultiple(of: 2) ? stripe : Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 38)
            .frame(minHeight: 240, maxHeight: .infinity)
            .clipShape(tableShape)
            .overlay { tableShape.strokeBorder(palette.separator).allowsHitTesting(false) }
            .disabled(model.inProgress)
            .overlay {
                if model.inProgress {
                    ProgressView().controlSize(.small)
                } else if model.loaded && visibleItems.isEmpty && !model.searchTerm.isEmpty {
                    EmptyPlaceholder(systemImage: "magnifyingglass", message: "library.no_results")
                }
            }
            .accessibilityIdentifier("mobile_sync.selection")
        }
        .disabled(model.inProgress)
    }

    private func selectionRow(_ item: MobileLibrarySyncModel.Item) -> some View {
        let isSelected = model.isSelected(item.id)
        let selection = Binding(get: { model.isSelected(item.id) }, set: { selected in
            if model.isSelected(item.id) != selected { model.toggle(item.id) }
        })

        return Button {
            model.toggle(item.id)
        } label: {
            Toggle(isOn: .constant(isSelected)) {
                HStack {
                    Text(verbatim: item.label)
                        .lineLimit(1)
                        .padding(.leading, 3)
                    Spacer()
                    Text(verbatim: item.detail).lineLimit(1).foregroundStyle(palette.muted)
                }
            }
            .toggleStyle(.checkbox)
            .allowsHitTesting(false)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(StaticButtonStyle())
        .accessibilityRepresentation {
            Toggle(isOn: selection) { Text(verbatim: item.label) }
                .toggleStyle(.checkbox)
                .accessibilityHint(Text(verbatim: item.detail))
        }
    }

    private var searchPlaceholder: String {
        String(format: localized("mobile_sync.search_placeholder"), locale: locale, kindTitle(model.kind))
    }

    private func kindTitle(_ kind: MobileSyncScope.Kind) -> String {
        let key: String.LocalizationValue = switch kind {
        case .all: "mobile_sync.entire_library"
        case .artists: "mobile_sync.artists"
        case .albums: "mobile_sync.albums"
        case .genres: "mobile_sync.genres"
        case .playlists: "mobile_sync.playlists"
        }
        return localized(key)
    }

    private func localized(_ key: String.LocalizationValue) -> String {
        String(localized: LocalizedStringResource(key, locale: locale))
    }

    private func bytes(_ value: Int64) -> String {
        Measurement(value: Double(value) / 1_048_576, unit: UnitInformationStorage.megabytes)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...1)))
                .locale(locale))
    }

    private struct ShortfallAlert: Identifiable {
        let value: MobileSyncStorageShortfall
        var id: Int64 { value.requiredBytes ^ value.availableBytes }
    }
}
