import Foundation

nonisolated protocol LyricRepository: Sendable {
    func lyrics(for trackID: String) async throws -> (embedded: Lyric?, provider: Lyric?)
    func saveLyrics(_ lyric: Lyric, trackID: String) async throws
    func localLyricsSettings() async throws -> LocalLyricsSettings
    func updateLocalLyricsSettings(
        _ update: @Sendable (inout LocalLyricsSettings) throws -> Void
    ) async throws -> LocalLyricsSettings
}

nonisolated protocol LocalLyricsFiles: Sendable {
    /// Reads the first usable sidecar; within each location, `formats` ranks the candidate files.
    func read(path: String, libraryFolder: AccessibleFolder?, settings: LocalLyricsSettings,
              formats: [LyricsFormat], includeMacOnlyFormats: Bool) async throws -> Lyric?
    func writeSidecar(_ result: LyricsSearchResult, path: String, libraryFolder: AccessibleFolder) async throws
}

nonisolated struct LyricsService: Sendable {
    private let repository: any LyricRepository
    private let localFiles: any LocalLyricsFiles
    private let files: any LibraryFiles
    private let providers: LyricsProviderLookup
    private let parser: any LyricsContentParser
    private let report: (@Sendable (String, String) -> Void)?

    init(repository: any LyricRepository, localFiles: any LocalLyricsFiles, files: any LibraryFiles,
         providers: LyricsProviderLookup, parser: any LyricsContentParser,
         report: (@Sendable (String, String) -> Void)? = nil) {
        self.repository = repository
        self.localFiles = localFiles
        self.files = files
        self.providers = providers
        self.parser = parser
        self.report = report
    }

    func resolve(_ track: Track, libraryFolder: AccessibleFolder?, force: Bool = false) async throws -> Lyric? {
        let settings = try await repository.localLyricsSettings()
        let stored = try await repository.lyrics(for: track.id)
        if !force, !settings.preferLocal, let provider = stored.provider { return provider }

        let formats = await localFormatOrder()
        let local = try await localFiles.read(path: track.path, libraryFolder: libraryFolder, settings: settings,
                                              formats: formats, includeMacOnlyFormats: true) ?? stored.embedded
        if !force, settings.preferLocal, let local { return local }
        if !force, let provider = stored.provider { return provider }

        var provider = stored.provider
        do {
            if let result = try await providers.fetch(LyricsTrackQuery(track: track)).first {
                let lyric = Lyric(result)
                try Task.checkCancellation()
                do {
                    try await repository.saveLyrics(lyric, trackID: track.id)
                } catch {
                    if !Task.isCancelled, !(error is CancellationError) {
                        report?("lyrics fetch cache write failed", error.localizedDescription)
                    }
                    throw error
                }
                provider = lyric
            }
        } catch {
            try Task.checkCancellation()
            guard local != nil || provider != nil else { throw error }
        }
        return settings.preferLocal ? (local ?? provider) : (provider ?? local)
    }

    /// Resolves stored lyrics using the formats supported by the destination client.
    func storedLyric(_ track: Track, libraryFolder: AccessibleFolder?, settings: LocalLyricsSettings,
                     formats: [LyricsFormat], supportsExtendedLyrics: Bool = false) async throws -> Lyric? {
        let stored = try await repository.lyrics(for: track.id)
        let provider = stored.provider.flatMap { lyric -> Lyric? in
            if !supportsExtendedLyrics, let format = lyric.format, format.mobileFormat == nil { return nil }
            return lyric
        }
        if !settings.preferLocal, let provider { return provider }
        let local = try await localFiles.read(path: track.path, libraryFolder: libraryFolder, settings: settings,
                                              formats: formats, includeMacOnlyFormats: supportsExtendedLyrics) ?? stored.embedded
        return settings.preferLocal ? (local ?? provider) : (provider ?? local)
    }

    /// Untagged TTML retains its explicit marker. Older clients use the legacy format identifiers.
    static func mobileSyncFormat(_ lyric: Lyric, supportsExtendedLyrics: Bool = false) -> LyricsFormat? {
        if let format = lyric.format { return supportsExtendedLyrics ? format : format.mobileFormat }
        return hasTTMLRoot(lyric.content) ? .ttml : nil
    }

    func search(title: String, artist: String, track: Track) async throws -> [LyricsSearchResult] {
        try await providers.search(title: title, artist: artist, duration: track.duration, isrc: track.isrc)
    }

    @concurrent func preview(_ result: LyricsSearchResult, rendered: Bool) async throws -> LyricsPreviewContent {
        do {
            try Task.checkCancellation()
            try LyricsPolicy.validate(content: result.content)
            if rendered, result.format != .plainText {
                let parsed = try parser.parse(result.content, format: result.format)
                guard parsed.lines.contains(where: \.hasTimedText) else { throw LyricsPluginError("no timed lyric lines") }
                return .rendered(parsed.lines)
            }
            return .raw(try result.format == .ttml ? parser.indentTTML(result.content) : result.content)
        } catch {
            if !Task.isCancelled, !(error is CancellationError) {
                report?("lyrics parse failed context=preview format=\(result.format.rawValue) rendered=\(rendered)",
                        (error as? LocalizedError)?.errorDescription ?? String(describing: error))
            }
            throw error
        }
    }

    @concurrent func playbackContent(_ lyric: Lyric) async throws -> LyricsPlaybackContent {
        // Embedded tags carry no format. Try timed formats before returning plain text.
        var format = lyric.format
        do {
            try Task.checkCancellation()
            try LyricsPolicy.validate(content: lyric.content)
            if lyric.format == .plainText { return .plain(lyric.content) }
            let detectedFormat = try lyric.format
                ?? (Self.hasTTMLRoot(lyric.content) ? .ttml : parser.detectAdditionalFormat(lyric.content))
                ?? .lrc
            format = detectedFormat
            let parsed = try parser.parse(lyric.content, format: detectedFormat)
            try Task.checkCancellation()
            let lines = parsed.lines.compactMap(Self.prepareTimedLine)
            guard lines.contains(where: \.hasTimedText) else {
                if lyric.format == nil, detectedFormat != .ttml { return .plain(lyric.content) }
                throw LyricsPluginError("no timed lyric lines")
            }
            let hasWordTiming = switch detectedFormat {
            case .ttml:
                parsed.metadata.first { $0.key == "timingMode" }?.values.first == "Word"
            case .yrc, .qrc, .lys, .lqe:
                true
            case .spl, .lrc:
                (detectedFormat == .spl || lyric.format == nil) && lines.contains { line in
                    line.words.count > 1 || line.words.first.map { $0.startTime != line.startTime } == true
                }
            default:
                false
            }
            return .timed(LyricsTimeline(lines: lines, format: detectedFormat, hasWordTiming: hasWordTiming))
        } catch {
            if !Task.isCancelled, !(error is CancellationError) {
                report?("lyrics parse failed context=playback format=\(format?.rawValue ?? "unknown")",
                        (error as? LocalizedError)?.errorDescription ?? String(describing: error))
            }
            throw error
        }
    }

    private static func prepareTimedLine(_ line: LyricLine) -> LyricLine? {
        let words = line.words
        guard let first = words.firstIndex(where: { !$0.word.allSatisfy(\.isWhitespace) }),
              let last = words.lastIndex(where: { !$0.word.allSatisfy(\.isWhitespace) }) else { return nil }

        var prepared = line
        prepared.words = Array(words[first...last])
        for index in prepared.romanizations.indices where prepared.romanizations[index].alignedWords.count == words.count {
            prepared.romanizations[index].alignedWords = Array(line.romanizations[index].alignedWords[first...last])
        }
        prepared.words[0].word = String(words[first].word.drop(while: \.isWhitespace))
        let end = last - first
        prepared.words[end].word = String(prepared.words[end].word.reversed().drop(while: \.isWhitespace).reversed())
        prepared.translatedLyric = line.translatedLyric.trimmingCharacters(in: .whitespacesAndNewlines)
        return prepared
    }

    private static func hasTTMLRoot(_ content: String) -> Bool {
        content.firstMatch(of: #/^\u{FEFF}?\s*(?:(?:<\?[\s\S]*?\?>|<!--[\s\S]*?-->)\s*)*<(?:[\w.-]+:)?tt(?=[\s\/>])/#) != nil
    }

    func save(_ result: LyricsSearchResult, trackID: String) async throws -> Lyric {
        try LyricsPolicy.validate(content: result.content)
        let lyric = Lyric(result)
        try await repository.saveLyrics(lyric, trackID: trackID)
        return lyric
    }

    func export(_ result: LyricsSearchResult, track: Track, libraryFolder: AccessibleFolder) async throws {
        try await localFiles.writeSidecar(result, path: track.path, libraryFolder: libraryFolder)
    }

    func settings() async throws -> LocalLyricsSettings { try await repository.localLyricsSettings() }

    /// The user's global format order, shared with provider ranking. Local lyrics stay readable
    /// in the default order when the saved preferences cannot be loaded.
    func localFormatOrder() async -> [LyricsFormat] {
        do {
            return try await providers.formatOrder()
        } catch {
            if !Task.isCancelled, !(error is CancellationError) {
                report?("lyrics settings load failed operation=local", error.localizedDescription)
            }
            return LyricsPluginPreferences.defaultFormats
        }
    }

    func selectFolder(_ url: URL) async throws -> AccessibleFolder {
        let selected = try await files.select(url)
        return AccessibleFolder(id: "lyrics", path: selected.path, bookmark: selected.bookmark)
    }

    func updateSettings(
        _ update: @Sendable (inout LocalLyricsSettings) -> Void
    ) async throws -> LocalLyricsSettings {
        try await repository.updateLocalLyricsSettings { settings in
            let previousName = settings.subfolderName
            update(&settings)
            if settings.subfolderName != previousName {
                settings.subfolderName = settings.subfolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard LocalLyricsSettings.validSubfolder(settings.subfolderName) else {
                    throw LyricsSettingsError.invalidSubfolder
                }
            }
        }
    }
}

nonisolated enum LyricsPreviewContent: Sendable, Equatable {
    case raw(String)
    case rendered([LyricLine])
}

nonisolated enum LyricsPlaybackContent: Sendable {
    case plain(String)
    case timed(LyricsTimeline)
}

nonisolated enum LyricsSettingsError: Error {
    case invalidSubfolder
}

nonisolated struct LocalLyricsSettings: Sendable, Equatable {
    var preferLocal = true
    var subfolderEnabled = false
    var subfolderName = "lyrics"
    var folderEnabled = false
    var folder: AccessibleFolder?

    static func validSubfolder(_ name: String) -> Bool {
        !name.isEmpty && name != "." && !name.contains("..") &&
        !name.contains("/") && !name.contains("\\") && !name.contains("\0")
    }
}
