import Foundation
import Observation
import SwiftUI

nonisolated enum LyricsAuxiliaryTrackID: Hashable, Sendable {
    case language(String)
    case untagged(Int)
}

nonisolated struct LyricsAuxiliaryChoices: Equatable, Sendable {
    var romanization: LyricsAuxiliaryTrackID?
    var translation: LyricsAuxiliaryTrackID?
}

@Observable
final class LyricsAuxiliarySelection {
    var choices = LyricsAuxiliaryChoices()
}

nonisolated struct LyricsAuxiliaryTracks: Sendable {
    struct Line: Sendable {
        var romanizations: [LyricsAuxiliaryTrackID: LyricAuxiliaryText] = [:]
        var translations: [LyricsAuxiliaryTrackID: String] = [:]

        func romanization(for choices: LyricsAuxiliaryChoices) -> LyricAuxiliaryText? {
            choices.romanization.flatMap { romanizations[$0] }
        }

        func translation(for choices: LyricsAuxiliaryChoices) -> String? {
            choices.translation.flatMap { translations[$0] }
        }
    }

    let romanizations: [LyricsAuxiliaryTrackID]
    let translations: [LyricsAuxiliaryTrackID]
    let lines: [[Line]]

    init(timeline: LyricsTimeline) throws {
        var romanizations = Options()
        var translations = Options()
        lines = try timeline.groups.map { group in
            try Task.checkCancellation()
            return group.lines.map { line in
                Line(romanizations: romanizations.collect(line.romanizations),
                     translations: translations.collect(line.translations).mapValues(\.text))
            }
        }
        self.romanizations = romanizations.ids
        self.translations = translations.ids
    }

    var isEmpty: Bool { romanizations.isEmpty && translations.isEmpty }

    func hasSelection(_ choices: LyricsAuxiliaryChoices) -> Bool {
        choices.romanization.map(romanizations.contains) == true
            || choices.translation.map(translations.contains) == true
    }

    private struct Options {
        var ids: [LyricsAuxiliaryTrackID] = []
        var seen: Set<LyricsAuxiliaryTrackID> = []

        mutating func collect(_ entries: [LyricAuxiliaryText]) -> [LyricsAuxiliaryTrackID: LyricAuxiliaryText] {
            var untagged = 0
            var texts: [LyricsAuxiliaryTrackID: LyricAuxiliaryText] = [:]
            for var entry in entries {
                let id: LyricsAuxiliaryTrackID
                if let language = entry.language, !language.isEmpty {
                    id = .language(language)
                } else {
                    untagged += 1
                    id = .untagged(untagged)
                }
                entry.text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !entry.text.isEmpty, texts[id] == nil else { continue }
                texts[id] = entry
                if seen.insert(id).inserted { ids.append(id) }
            }
            return texts
        }
    }
}

struct LyricsAuxiliaryMenu: View {
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @State private var isPresented = false
    @State private var items: [LiquidGlassContextMenu.Item] = []

    let tracks: LyricsAuxiliaryTracks
    let selection: LyricsAuxiliarySelection
    var immersive = false
    var glassPresentation: Binding<Bool>?

    var body: some View {
        let isActive = tracks.hasSelection(selection.choices)
        Group {
            if let glassPresentation {
                LiquidGlassIconButton(title: "lyrics.auxiliary.menu", systemImage: "translate",
                                      size: 32, iconSize: 12, isSelected: isActive, action: presentMenu)
                    .liquidGlassMenuPopover(isPresented: glassPresentation, items: items, colorScheme: colorScheme)
                    .onDisappear { glassPresentation.wrappedValue = false }
            } else if immersive {
                LiquidGlassIconButton(title: "lyrics.auxiliary.menu", systemImage: "translate",
                                      size: 40, iconSize: 14, isSelected: isActive, selectionInset: 4, action: presentMenu)
                    .liquidGlassMenuPopover(isPresented: $isPresented, items: items, colorScheme: .dark)
                    .environment(\.themePalette, ThemePalette(theme: .black))
                    .environment(\.colorScheme, .dark)
            } else {
                Button(action: presentMenu) { menuLabel(isActive: isActive) }
                    .buttonStyle(.plain)
                    .liquidGlassMenuPopover(isPresented: $isPresented, items: items)
            }
        }
        .help(Text("lyrics.auxiliary.menu"))
        .accessibilityLabel(Text("lyrics.auxiliary.menu"))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityIdentifier("lyrics.auxiliary.menu")
    }

    private func menuLabel(isActive: Bool) -> some View {
        Label("lyrics.auxiliary.menu", systemImage: "translate")
            .labelStyle(.iconOnly)
            .foregroundStyle(isActive ? palette.accent : palette.muted)
            .frame(width: 24, height: 28)
            .contentShape(Rectangle())
    }

    private func presentMenu() {
        let selection = selection
        items = section(tracks.romanizations, selected: selection.choices.romanization, kind: .romanization) { id in
            selection.choices.romanization = selection.choices.romanization == id ? nil : id
        } + section(tracks.translations, selected: selection.choices.translation, kind: .translation,
                    dividerBefore: !tracks.romanizations.isEmpty) { id in
            selection.choices.translation = selection.choices.translation == id ? nil : id
        }
        (glassPresentation ?? $isPresented).wrappedValue = true
    }

    private func section(_ ids: [LyricsAuxiliaryTrackID], selected: LyricsAuxiliaryTrackID?, kind: Kind,
                         dividerBefore: Bool = false, select: @escaping (LyricsAuxiliaryTrackID) -> Void)
        -> [LiquidGlassContextMenu.Item] {
        ids.enumerated().map { index, id in
            let title: String
            switch id {
            case .language(let code):
                title = locale.localizedString(forIdentifier: code) ?? code
            case .untagged(let number):
                let format = String(localized: "lyrics.auxiliary.option_number", locale: locale)
                title = String(format: format, locale: locale, number)
            }
            return LiquidGlassContextMenu.Item(title: "\(title)", icon: kind.icon,
                                               dividerBefore: dividerBefore && index == 0,
                                               sectionTitle: index == 0 ? kind.title : nil,
                                               isSelected: selected == id, action: { select(id) })
        }
    }

    private enum Kind {
        case romanization, translation

        var icon: String { self == .romanization ? "character.bubble" : "captions.bubble" }

        var title: LocalizedStringKey {
            self == .romanization ? "lyrics.auxiliary.romanization" : "lyrics.auxiliary.translation"
        }
    }
}
