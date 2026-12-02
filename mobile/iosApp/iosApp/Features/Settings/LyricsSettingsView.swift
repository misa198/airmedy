import SharedLogic
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Lyrics source and plugin settings, matching Android's Lyrics page: providers can be enabled,
/// reordered, installed from a ZIP and (when not bundled) removed; formats can be reordered.
struct LyricsSettingsView: View {
    @Environment(LyricsPluginSettingsModel.self) private var plugins
    @Environment(LyricsPreferences.self) private var lyricsPreferences
    @Environment(\.airmedyColors) private var colors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var importing = false
    @State private var formatRowHeights: [String: CGFloat] = [:]
    @State private var formatDrag: FormatDrag?

    private struct FormatDrag {
        let id: String
        let startY: CGFloat
        var translation: CGFloat = 0
    }

    var body: some View {
        @Bindable var lyricsPreferences = lyricsPreferences
        ThemedList {
            Section {
                SettingsMenuPicker(
                    label: Text("lyrics_preferred_source"),
                    options: LyricsSourceOption.allCases,
                    selection: $lyricsPreferences.preferredSource
                ) { Text($0.title) }
            } header: {
                Text("lyrics_data_sources")
            }

            if let failure = inlineFailure {
                Section {
                    HStack {
                        Text(failure)
                            .foregroundStyle(colors.textMuted)
                        Spacer()
                        if plugins.preferences == nil || plugins.failure == .load {
                            Button("lyrics_plugins_retry") { plugins.dispatch(.reload) }
                                .disabled(plugins.busy)
                        }
                    }
                    .accessibilityIdentifier("lyrics.plugins.error")
                }
            }

            if let preferences = plugins.preferences {
                providersSection(preferences)
                formatsSection(preferences)
            } else if plugins.failure == nil {
                Section {
                    ProgressView()
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
        }
        .settingsPage(.lyrics)
        .task { plugins.dispatch(.reload) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip]) { result in
            guard case let .success(url) = result else { return }
            plugins.install { try Self.readArchive(url) }
        }
        .alert(
            Text("lyrics_plugins_install"),
            isPresented: Binding(
                get: { plugins.failure == .install },
                set: { if !$0 { plugins.dispatch(.dismissInstallError) } }
            )
        ) {
            Button("close", role: .cancel) { plugins.dispatch(.dismissInstallError) }
        } message: {
            Text("lyrics_plugins_install_error")
        }
    }

    private var inlineFailure: LocalizedStringKey? {
        switch plugins.failure {
        case .load: "lyrics_plugins_load_error"
        case .save: "lyrics_plugins_save_error"
        case .install, nil: nil
        }
    }

    // MARK: Providers

    private func providersSection(_ preferences: LyricsPluginPreferences) -> some View {
        let providers = preferences.providers
        return Section {
            ForEach(Array(providers.enumerated()), id: \.element.id) { index, provider in
                providerRow(provider, index: index, count: providers.count)
            }
            .onMove { source, destination in
                guard let from = source.first else { return }
                plugins.dispatch(.moveProvider(id: providers[from].id, to: Self.target(from: from, destination: destination)))
            }
            .moveDisabled(plugins.busy)

            Button {
                importing = true
            } label: {
                Label {
                    Text("lyrics_plugins_install")
                } icon: {
                    Image(systemName: "plus")
                }
            }
            .disabled(plugins.busy)
            .accessibilityIdentifier("lyrics.plugins.install")
        } header: {
            Text("lyrics_plugin_providers")
        }
    }

    private func providerRow(_ provider: LyricsProviderPreference, index: Int, count: Int) -> some View {
        let info = plugins.providers[provider.id]
        let bundled = LyricsPluginPreferences.companion.bundledIds.contains(provider.id)
        let name = info?.name ?? provider.id
        let kind = String(localized: bundled ? "lyrics_plugin_bundled" : "lyrics_plugin_installed")
        let detail = [kind, info?.version].compactMap { $0 }.joined(separator: " · ")
        let homepage = info?.homepage.flatMap(URL.init(string:))
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .foregroundStyle(colors.textMain)
                HStack(spacing: 0) {
                    Text(verbatim: detail)
                        .lineLimit(1)
                    if let homepage {
                        Text(verbatim: " · ")
                        Link(destination: homepage) {
                            Text("lyrics_plugin_homepage").underline()
                        }
                        .foregroundStyle(colors.primary)
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text(localizedFormat("lyrics_plugin_open_homepage", name)))
                    }
                }
                .font(.caption)
                .foregroundStyle(colors.textMuted)
            }
            Spacer(minLength: 0)
            Toggle(isOn: Binding(
                get: { provider.enabled },
                set: { plugins.dispatch(.toggleProvider(id: provider.id, enabled: $0)) }
            )) {
                Text(verbatim: name)
            }
            .labelsHidden()
            .tint(colors.primary)
            .disabled(plugins.busy)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !bundled {
                Button(role: .destructive) {
                    plugins.dispatch(.removeProvider(id: provider.id))
                } label: {
                    Text("equalizer_profile_delete")
                }
                .disabled(plugins.busy)
            }
        }
        .accessibilityActions {
            moveActions(index: index, count: count) { plugins.dispatch(.moveProvider(id: provider.id, to: $0)) }
            if !bundled {
                Button("equalizer_profile_delete") { plugins.dispatch(.removeProvider(id: provider.id)) }
            }
        }
        .accessibilityIdentifier("lyrics.provider.\(provider.id)")
    }

    // MARK: Formats

    private var formatReorderAnimation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.18) }

    private func formatsSection(_ preferences: LyricsPluginPreferences) -> some View {
        let formats = preferences.formats
        let heights = formats.compactMap { formatRowHeights[$0.name] }
        let layout = heights.count == formats.count ? FormatReorderLayout(heights: heights) : nil
        let placement: FormatReorderLayout.Placement? = formatDrag.flatMap { drag in
            guard !plugins.busy, let source = formats.firstIndex(where: { $0.name == drag.id }) else { return nil }
            return layout?.placement(from: source, translation: drag.translation)
        }
        return Section {
            VStack(spacing: 0) {
                ForEach(Array(formats.enumerated()), id: \.element.name) { index, format in
                    let isDragging = placement?.source == index
                    let offset = placement?.offset(for: index) ?? 0
                    formatRow(format, index: index, count: formats.count, isDragging: isDragging)
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                            formatRowHeights[format.name] = height
                        }
                        .gesture(
                            FormatReorderPress(isEnabled: !plugins.busy && layout != nil) { state, y in
                                guard let layout else { return }
                                handleFormatPress(state, y: y, format: format, index: index, layout: layout)
                            }
                        )
                        .offset(y: offset)
                        .animation(isDragging ? nil : formatReorderAnimation, value: offset)
                        .zIndex(isDragging ? 1 : 0)
                }
            }
            .clipped()
            .listRowInsets(EdgeInsets())
            .onDisappear { formatDrag = nil }
        } header: {
            Text("lyrics_plugin_formats")
        }
    }

    private func formatRow(_ format: LyricsFormat, index: Int, count: Int, isDragging: Bool) -> some View {
        HStack {
            Text(verbatim: Self.title(format))
                .foregroundStyle(colors.textMain)
                .accessibilityActions {
                    moveActions(index: index, count: count) { plugins.dispatch(.moveFormat(format, to: $0)) }
                }
                .accessibilityIdentifier("lyrics.format.\(format.name)")
            Spacer()
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(colors.textMuted)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
        .background {
            colors.card.overlay {
                colors.buttonSecondary.opacity(isDragging ? 1 : 0)
                    .animation(formatReorderAnimation, value: isDragging)
            }
        }
        .overlay(alignment: .bottom) {
            Divider().padding(.leading, 20)
        }
        .contentShape(Rectangle())
    }

    private func handleFormatPress(_ state: UIGestureRecognizer.State, y: CGFloat, format: LyricsFormat,
                                   index: Int, layout: FormatReorderLayout) {
        if state == .began, formatDrag == nil, !plugins.busy {
            formatDrag = FormatDrag(id: format.name, startY: y)
            return
        }
        guard let drag = formatDrag, drag.id == format.name else { return }
        switch state {
        case .changed:
            formatDrag?.translation = y - drag.startY
        case .ended:
            let destination = layout.placement(from: index, translation: y - drag.startY).destination
            withAnimation(formatReorderAnimation) {
                formatDrag = nil
                plugins.dispatch(.moveFormat(format, to: destination))
            }
        case .cancelled, .failed:
            formatDrag = nil
        default:
            break
        }
    }

    @ViewBuilder
    private func moveActions(index: Int, count: Int, move: @escaping (Int) -> Void) -> some View {
        if !plugins.busy, index > 0 {
            Button("lyrics_plugin_move_up") { move(index - 1) }
        }
        if !plugins.busy, index < count - 1 {
            Button("lyrics_plugin_move_down") { move(index + 1) }
        }
    }

    /// Converts SwiftUI's insertion offset to the final index of the moved row.
    static func target(from: Int, destination: Int) -> Int {
        destination > from ? destination - 1 : destination
    }

    /// Android's format labels: product names stay untranslated and every row shows its extension.
    static func title(_ format: LyricsFormat) -> String {
        let name: String = switch format {
        case .lqe: "Lyricify Quick Export"
        case .lys: "Lyricify Syllable"
        case .yrc: "NetEase YRC"
        case .qrc: "QQ QRC"
        case .lyl: "Lyricify Lines"
        case .plainText: String(localized: "lyrics_format_plain_text")
        default: format.name
        }
        let fileExtension = format == .plainText ? "txt" : format.name.lowercased()
        return "\(name) (.\(fileExtension))"
    }

    /// Reads at most the plugin archive limit from a picked file.
    nonisolated static func readArchive(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: LyricsPluginArchive.maxArchiveBytes + 1) ?? Data()
        guard data.count <= LyricsPluginArchive.maxArchiveBytes else { throw LyricsPluginError("Invalid plugin ZIP size") }
        return data
    }
}

private struct FormatReorderPress: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let onEvent: (UIGestureRecognizer.State, CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.35
        // Movement before the hold completes lets the list's pan take over.
        recognizer.allowableMovement = 8
        recognizer.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        if recognizer.isEnabled != isEnabled { recognizer.isEnabled = isEnabled }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        onEvent(recognizer.state, recognizer.location(in: nil).y)
    }
}

struct FormatReorderLayout {
    struct Placement {
        let source: Int
        let destination: Int
        let dragOffset: CGFloat
        let rowHeight: CGFloat

        func offset(for index: Int) -> CGFloat {
            if index == source { return dragOffset }
            if source < index, index <= destination { return -rowHeight }
            if destination <= index, index < source { return rowHeight }
            return 0
        }
    }

    private let edges: [CGFloat]

    init(heights: [CGFloat]) {
        var edges: [CGFloat] = [0]
        for height in heights { edges.append(edges[edges.count - 1] + height) }
        self.edges = edges
    }

    func placement(from source: Int, translation: CGFloat) -> Placement {
        let top = edges[source]
        let bottom = edges[source + 1]
        let offset = min(max(translation, -top), edges[edges.count - 1] - bottom)
        var destination = source
        // Use the leading edge of the drag so a tall row can still cross shorter rows.
        for index in 0..<(edges.count - 1) {
            let midpoint = (edges[index] + edges[index + 1]) / 2
            if index < source, top + offset <= midpoint {
                destination = index
                break
            }
            if index > source, bottom + offset >= midpoint { destination = index }
        }
        return Placement(source: source, destination: destination, dragOffset: offset, rowHeight: bottom - top)
    }
}

#Preview("Lyrics") {
    let service = LyricsPluginService(store: IOSLyricsPluginStore(), settings: IOSLyricsPluginSettings(),
                                      budgetMillis: 34_000, providerTimeoutMillis: 12_000)
    NavigationStack {
        LyricsSettingsView()
    }
    .environment(LyricsPluginSettingsModel(service: service))
    .environment(LyricsPreferences())
}
