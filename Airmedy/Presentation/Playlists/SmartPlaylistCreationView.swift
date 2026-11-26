import SwiftUI

struct SmartPlaylistCreationView: View {
    private enum Tab: String, CaseIterable {
        case filters = "playlists.smart.tab_filters"
        case mood = "playlists.smart.tab_mood"
    }
    private enum MoodStatus { case loading, disabled, ready, failed }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette
    @State private var tab: Tab = .filters
    @State private var name = ""
    @State private var filters = SmartPlaylistFilterDraft()
    @State private var mood = MoodPlaylistSelection()
    @State private var moodStatus: MoodStatus = .loading
    @State private var moodGrid: MoodDensityGrid?
    @State private var moodRetry = 0
    @State private var limit = SmartPlaylistLimit()
    @State private var limitCount = "25"
    @State private var liveUpdating = true
    @State private var saveFailed = false
    @State private var pendingSave: SmartPlaylistConfig?

    let playlists: PlaylistService
    let analysis: AnalysisService?
    let finished: (Playlist) -> Void
    private let editing: Playlist?
    private let canEditRules: Bool

    init(playlists: PlaylistService, analysis: AnalysisService?, editing: Playlist? = nil,
         locale: Locale, finished: @escaping (Playlist) -> Void) {
        self.playlists = playlists
        self.analysis = analysis
        self.editing = editing
        self.finished = finished
        _name = State(initialValue: editing?.name ?? "")
        if let config = editing?.smartConfig {
            _limit = State(initialValue: config.limit)
            _limitCount = State(initialValue: config.limit.count.formatted(.number.grouping(.never).locale(locale)))
            _liveUpdating = State(initialValue: config.liveUpdating)
            if let selection = MoodPlaylistSelection(config: config) {
                _tab = State(initialValue: .mood)
                _mood = State(initialValue: selection)
                canEditRules = true
            } else if let draft = SmartPlaylistFilterDraft(root: config.root, locale: locale) {
                _filters = State(initialValue: draft)
                canEditRules = true
            } else {
                canEditRules = false
            }
        } else {
            canEditRules = true
        }
    }

    var body: some View {
        AppModal(title: editing == nil ? "playlists.smart.new_smart_playlist" : "playlists.smart.edit_smart_playlist",
                 width: 720) {
            if canEditRules {
                form
            } else {
                Text("playlists.smart.unsupported_rules").foregroundStyle(palette.muted)
            }
        } actions: {
            AppButton(title: "common.cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(saving)
            AppButton(title: editing == nil ? "common.create" : "common.save", prominent: true, action: submit)
                .keyboardShortcut(.defaultAction)
                .disabled(saving || configToCreate == nil)
                .accessibilityIdentifier("playlists.smart.confirm")
        }
        .interactiveDismissDisabled(saving)
        .task(id: tab == .mood ? moodRetry : nil) {
            if tab == .mood { await loadMood() }
        }
        .task(id: pendingSave) {
            if let pendingSave { await save(pendingSave) }
        }
    }

    @ViewBuilder private var form: some View {
        AppTextField(label: "sidebar.playlist_name", text: $name, showsLabel: false,
                     fieldIdentifier: "playlists.smart.name", autoFocus: true)
            .disabled(saving)

        AppSelect(label: "playlists.smart.mode", selection: Binding(get: { tab }, set: selectTab),
                  options: Tab.allCases, identifier: "playlists.smart.mode") { option in
            LocalizedStringKey(option.rawValue)
        }
        .frame(width: 200)
        .disabled(saving)

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if tab == .filters {
                    SmartPlaylistFilters(draft: $filters)
                } else {
                    moodContent
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 410)
        .disabled(saving)

        settings.disabled(saving)

        if saveFailed {
            Text("playlists.smart.save_failed").font(.callout).foregroundStyle(palette.warning)
        }
        if saving { ProgressView().frame(maxWidth: .infinity) }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var saving: Bool { pendingSave != nil }

    private var parsedLimitCount: Int? {
        SmartPlaylistNumberInput.limitCount(limitCount, locale: locale)
    }

    private var configToCreate: SmartPlaylistConfig? {
        guard canEditRules, !trimmedName.isEmpty else { return nil }
        var configuredLimit = limit
        if limit.enabled {
            guard let count = parsedLimitCount else { return nil }
            configuredLimit.count = count
        }
        switch tab {
        case .filters:
            return try? filters.config(locale: locale, limit: configuredLimit, liveUpdating: liveUpdating)
        case .mood:
            guard moodStatus == .ready else { return nil }
            return try? mood.config(limit: configuredLimit, liveUpdating: liveUpdating)
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Toggle("playlists.smart.limit_label", isOn: $limit.enabled)
            HStack {
                AppTextField(label: "playlists.smart.limit_count", text: $limitCount, showsLabel: false, clearable: false)
                    .frame(width: 75)
                AppSelect(label: "playlists.smart.limit_selected_by", selection: $limit.by,
                          options: SmartPlaylistOrder.allCases, showsLabel: true,
                          identifier: "playlists.smart.limitOrder") { order in
                    LocalizedStringKey("playlists.smart.limit_by_" + order.rawValue)
                }
                .frame(width: 320)
            }
            .disabled(!limit.enabled)
            if limit.enabled && parsedLimitCount == nil {
                Text("playlists.smart.limit_invalid").font(.caption).foregroundStyle(palette.warning)
            }

            Toggle("playlists.smart.live_updating_label", isOn: $liveUpdating)
            Text("playlists.smart.live_updating_hint").font(.caption).foregroundStyle(palette.muted)
        }
        .toggleStyle(.checkbox)
    }

    @ViewBuilder private var moodContent: some View {
        switch moodStatus {
        case .loading:
            ProgressView().frame(maxWidth: .infinity)
        case .disabled:
            Text("playlists.smart.mood_requires_analysis")
                .foregroundStyle(palette.muted)
                .accessibilityIdentifier("playlists.smart.moodRequiresAnalysis")
        case .ready:
            if let moodGrid { SmartPlaylistMood(grid: moodGrid, selection: $mood) }
        case .failed:
            Text("playlists.smart.mood_load_failed").foregroundStyle(palette.warning)
            Button("storage.retry") {
                moodStatus = .loading
                moodRetry += 1
            }
        }
    }

    private func selectTab(_ next: Tab) {
        guard next != tab else { return }
        if next == .mood { moodStatus = .loading }
        tab = next
    }

    private func loadMood() async {
        do {
            let enabled = try await analysis?.moodAnalysisEnabled() ?? false
            try Task.checkCancellation()
            guard enabled, let analysis else {
                moodStatus = .disabled
                return
            }
            if moodGrid == nil {
                let grid = try await analysis.moodDensityGrid()
                try Task.checkCancellation()
                moodGrid = grid
            }
            moodStatus = .ready
        } catch {
            if !Task.isCancelled { moodStatus = .failed }
        }
    }

    private func submit() {
        guard !saving, let configToCreate else { return }
        saveFailed = false
        pendingSave = configToCreate
    }

    private func save(_ config: SmartPlaylistConfig) async {
        do {
            if tab == .mood {
                let enabled = try await analysis?.moodAnalysisEnabled() ?? false
                try Task.checkCancellation()
                guard enabled else {
                    moodStatus = .disabled
                    pendingSave = nil
                    return
                }
            }
            if let editing {
                let name = trimmedName == editing.name ? nil : trimmedName
                try await playlists.updateSmartRules(id: editing.id, config: config, name: name)
            } else {
                let created = try await playlists.createSmart(name: trimmedName, config: config)
                try Task.checkCancellation()
                finished(created)
            }
            try Task.checkCancellation()
            dismiss()
        } catch {
            guard !Task.isCancelled else { return }
            saveFailed = true
            pendingSave = nil
        }
    }
}
