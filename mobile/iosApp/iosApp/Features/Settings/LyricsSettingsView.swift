import SharedLogic
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Lyrics source and plugin settings, matching Android's Lyrics page: providers can be enabled,
/// reordered by holding a grip, installed from a ZIP and (when not bundled) removed; formats can be reordered.
struct LyricsSettingsView: View {
    @Environment(LyricsPluginSettingsModel.self) private var plugins
    @Environment(LyricsPreferences.self) private var lyricsPreferences
    @Environment(\.airmedyColors) private var colors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var importing = false
    @State private var isSourceInfoPresented = false
    @State private var rowHeights: [ReorderRowKey: CGFloat] = [:]
    @State private var reorderDrag: ReorderDrag?
    @State private var revealedProvider: String?

    /// The two reorderable cards. Both reorder within their own card only.
    private enum ReorderCard: Hashable {
        case providers, formats
    }

    private struct ReorderRowKey: Hashable {
        let card: ReorderCard
        let id: String
    }

    private struct ReorderDrag {
        let row: ReorderRowKey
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
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isSourceInfoPresented = true
                } label: {
                    Label("lyrics_info_action", systemImage: "info.circle")
                }
                .foregroundStyle(colors.textMain)
                .accessibilityIdentifier("lyrics.info")
                .alert("lyrics_info_title", isPresented: $isSourceInfoPresented) {
                    Button("ok", role: .cancel) {}
                } message: {
                    Text("lyrics_info_description")
                }
                .tint(Color.primary)
            }
        }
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

    // MARK: Reordering

    private var reorderAnimation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.18) }

    private func reorderLayout(_ card: ReorderCard, ids: [String]) -> LyricsReorderLayout? {
        let heights = ids.compactMap { rowHeights[ReorderRowKey(card: card, id: $0)] }
        return heights.count == ids.count ? LyricsReorderLayout(heights: heights) : nil
    }

    private func reorderPlacement(_ card: ReorderCard, ids: [String],
                                  layout: LyricsReorderLayout?) -> LyricsReorderLayout.Placement? {
        reorderDrag.flatMap { drag in
            guard !plugins.busy, drag.row.card == card, let source = ids.firstIndex(of: drag.row.id) else { return nil }
            return layout?.placement(from: source, translation: drag.translation)
        }
    }

    /// Lifts, drags and drops one row of `card`. Rows shift aside while dragging; the drop commits the move.
    private func handleReorderPress(_ state: UIGestureRecognizer.State, y: CGFloat, row: ReorderRowKey,
                                    index: Int, layout: LyricsReorderLayout, move: @escaping (Int) -> Void) {
        if state == .began, reorderDrag == nil, !plugins.busy {
            revealedProvider = nil
            reorderDrag = ReorderDrag(row: row, startY: y)
            ReorderHaptics.lift()
            return
        }
        guard let drag = reorderDrag, drag.row == row else { return }
        switch state {
        case .changed:
            let previous = layout.placement(from: index, translation: drag.translation).destination
            reorderDrag?.translation = y - drag.startY
            if layout.placement(from: index, translation: y - drag.startY).destination != previous { ReorderHaptics.pass() }
        case .ended:
            let destination = layout.placement(from: index, translation: y - drag.startY).destination
            withAnimation(reorderAnimation) {
                reorderDrag = nil
                if destination != index { move(destination) }
            }
        case .cancelled, .failed:
            reorderDrag = nil
        default:
            break
        }
    }

    /// Reorderable rows share one list row, so a dragged row can move over its neighbors.
    private func reorderRow(_ content: some View, row: ReorderRowKey, isDragging: Bool,
                            offset: CGFloat) -> some View {
        content
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                rowHeights[row] = height
            }
            .offset(y: offset)
            .animation(isDragging ? nil : reorderAnimation, value: offset)
            .zIndex(isDragging ? 1 : 0)
    }

    private func rowBackground(isDragging: Bool) -> some View {
        colors.card.overlay {
            colors.buttonSecondary.opacity(isDragging ? 1 : 0)
                .animation(reorderAnimation, value: isDragging)
        }
    }

    // MARK: Providers

    private func providersSection(_ preferences: LyricsPluginPreferences) -> some View {
        let providers = preferences.providers
        let ids = providers.map(\.id)
        let layout = reorderLayout(.providers, ids: ids)
        let placement = reorderPlacement(.providers, ids: ids, layout: layout)
        return Section {
            if !providers.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(providers.enumerated()), id: \.element.id) { index, provider in
                        let row = ReorderRowKey(card: .providers, id: provider.id)
                        let isDragging = placement?.source == index
                        reorderRow(
                            providerRow(provider, index: index, count: providers.count, isDragging: isDragging,
                                        layout: layout),
                            row: row, isDragging: isDragging, offset: placement?.offset(for: index) ?? 0
                        )
                    }
                }
                .clipped()
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .onDisappear {
                    if reorderDrag?.row.card == .providers { reorderDrag = nil }
                    revealedProvider = nil
                }
            }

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
        .onChange(of: plugins.busy) { _, busy in
            if busy { revealedProvider = nil }
        }
    }

    private func providerRow(_ provider: LyricsProviderPreference, index: Int, count: Int, isDragging: Bool,
                             layout: LyricsReorderLayout?) -> some View {
        let info = plugins.providers[provider.id]
        let bundled = LyricsPluginPreferences.companion.bundledIds.contains(provider.id)
        let name = info?.name ?? provider.id
        let kind = String(localized: bundled ? "lyrics_plugin_bundled" : "lyrics_plugin_installed")
        let detail = [kind, info?.version].compactMap { $0 }.joined(separator: " · ")
        let homepage = info?.homepage.flatMap(URL.init(string:))
        let row = ReorderRowKey(card: .providers, id: provider.id)
        let dragActive = reorderDrag != nil
        let canRemove = !bundled && !plugins.busy && !dragActive
        let remove = {
            revealedProvider = nil
            plugins.dispatch(.removeProvider(id: provider.id))
        }
        return HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .foregroundStyle(colors.textMain)
                    .accessibilityActions {
                        moveActions(index: index, count: count) { plugins.dispatch(.moveProvider(id: provider.id, to: $0)) }
                        if canRemove {
                            Button("equalizer_profile_delete", action: remove)
                        }
                    }
                    .accessibilityIdentifier("lyrics.provider.\(provider.id)")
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
            .padding(.vertical, 8)
            Spacer(minLength: 8)
            Toggle(isOn: Binding(
                get: { provider.enabled },
                set: { plugins.dispatch(.toggleProvider(id: provider.id, enabled: $0)) }
            )) {
                Text(verbatim: name)
            }
            .labelsHidden()
            .tint(colors.primary)
            .disabled(plugins.busy || dragActive)
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(isDragging ? colors.textMain : colors.textMuted)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
                .gesture(
                    // Hold the grip to lift, as on Android; moving first scrolls the page.
                    LyricsReorderPress(isEnabled: !plugins.busy && layout != nil && count > 1) { state, y in
                        guard let layout else { return }
                        handleReorderPress(state, y: y, row: row, index: index, layout: layout) {
                            plugins.dispatch(.moveProvider(id: provider.id, to: $0))
                        }
                    }
                )
                .accessibilityHidden(true)
        }
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .frame(minHeight: 56)
        .background(rowBackground(isDragging: isDragging))
        .modifier(LyricsSwipeToDelete(
            isEnabled: canRemove,
            isRevealed: Binding(
                get: { canRemove && revealedProvider == provider.id },
                set: { reveal in
                    if reveal { revealedProvider = provider.id } else if revealedProvider == provider.id { revealedProvider = nil }
                }
            ),
            onDelete: remove
        ))
        .overlay(alignment: .bottom) {
            Divider().padding(.leading, 20)
        }
    }

    // MARK: Formats

    private func formatsSection(_ preferences: LyricsPluginPreferences) -> some View {
        let formats = preferences.formats
        let ids = formats.map(\.name)
        let layout = reorderLayout(.formats, ids: ids)
        let placement = reorderPlacement(.formats, ids: ids, layout: layout)
        return Section {
            VStack(spacing: 0) {
                ForEach(Array(formats.enumerated()), id: \.element.name) { index, format in
                    let row = ReorderRowKey(card: .formats, id: format.name)
                    let isDragging = placement?.source == index
                    reorderRow(
                        formatRow(format, index: index, count: formats.count, isDragging: isDragging)
                            .gesture(
                                LyricsReorderPress(isEnabled: !plugins.busy && layout != nil) { state, y in
                                    guard let layout else { return }
                                    handleReorderPress(state, y: y, row: row, index: index, layout: layout) {
                                        plugins.dispatch(.moveFormat(format, to: $0))
                                    }
                                }
                            ),
                        row: row, isDragging: isDragging, offset: placement?.offset(for: index) ?? 0
                    )
                }
            }
            .clipped()
            .listRowInsets(EdgeInsets())
            .onDisappear {
                if reorderDrag?.row.card == .formats { reorderDrag = nil }
            }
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
        .background(rowBackground(isDragging: isDragging))
        .overlay(alignment: .bottom) {
            Divider().padding(.leading, 20)
        }
        .contentShape(Rectangle())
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

/// A hold that lifts a row; movement before the hold completes lets the list's pan take over.
private struct LyricsReorderPress: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let onEvent: (UIGestureRecognizer.State, CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.35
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

/// Swipe an installed provider left to reveal Delete, like Android's settings card. The pan begins only
/// for a mostly horizontal movement, so vertical scrolling stays with the list.
private struct LyricsSwipeToDelete: ViewModifier {
    let isEnabled: Bool
    @Binding var isRevealed: Bool
    let onDelete: () -> Void

    @Environment(\.airmedyColors) private var colors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric private var actionWidth: CGFloat = 96
    @State private var dragOffset: CGFloat?
    @State private var startOffset: CGFloat = 0

    func body(content: Content) -> some View {
        let restingOffset = isRevealed ? actionWidth : 0
        let offset = isEnabled ? dragOffset ?? restingOffset : 0
        content
            .offset(x: -offset)
            .background(alignment: .trailing) {
                if offset > 0 {
                    Button(action: onDelete) {
                        Text("equalizer_profile_delete")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(colors.onPrimary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 8)
                            .frame(width: actionWidth)
                            .frame(maxHeight: .infinity)
                            .background(colors.primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(!isRevealed)
                    .offset(x: actionWidth - offset)
                    // VoiceOver uses the row's Delete action instead.
                    .accessibilityHidden(true)
                }
            }
            .clipped()
            .animation(dragOffset == nil && !reduceMotion ? .easeOut(duration: 0.2) : nil, value: offset)
            .gesture(LyricsHorizontalPan(isEnabled: isEnabled) { state, translation in
                switch state {
                case .began:
                    startOffset = offset
                    dragOffset = offset
                case .changed:
                    dragOffset = min(max(startOffset - translation, 0), actionWidth)
                case .ended:
                    isRevealed = (dragOffset ?? 0) >= actionWidth / 2
                    dragOffset = nil
                default:
                    dragOffset = nil
                }
            })
            .onChange(of: isEnabled) { _, enabled in
                if !enabled { dragOffset = nil }
            }
    }
}

private struct LyricsHorizontalPan: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let onEvent: (UIGestureRecognizer.State, CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.delegate = context.coordinator
        recognizer.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        if recognizer.isEnabled != isEnabled { recognizer.isEnabled = isEnabled }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        onEvent(recognizer.state, recognizer.translation(in: recognizer.view).x)
    }
}

struct LyricsReorderLayout {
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
