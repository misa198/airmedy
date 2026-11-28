import Foundation

nonisolated protocol ArtistArtworkPluginStore: Sendable {
    func inspect(id: String) async -> ArtistArtworkPlugin
    func provider(id: String) async throws -> any ArtistArtworkProvider
    func install(archive: URL) async throws -> String
    func remove(id: String) async throws
}

nonisolated protocol ArtistArtworkProvider: Sendable {
    var name: String { get }
    var requiresMusicBrainz: Bool { get }
    var imageHosts: [String] { get }
    func search(_ query: ArtistArtworkQuery) async throws -> [ArtistArtworkCandidate]
}

nonisolated protocol ArtistArtworkPluginSettingsRepository: Sendable {
    func artistArtworkAutomaticFetchEnabled() async throws -> Bool
    func saveArtistArtworkAutomaticFetchEnabled(_ enabled: Bool) async throws
    func artistArtworkProviderPreferences() async throws -> [ArtistArtworkProviderPreference]
    func saveArtistArtworkProviderPreferences(_ providers: [ArtistArtworkProviderPreference]) async throws
}

nonisolated struct ArtistArtworkSearchResult: Equatable, Sendable {
    let candidate: ArtistArtworkCandidate
    let providerName: String
    let imageHosts: [String]
}

nonisolated struct ArtistArtworkSearch: Sendable {
    var results: [ArtistArtworkSearchResult] = []
    var hasEnabledProviders = false
    var failedProviders = false
}

actor ArtistArtworkPluginService {
    static let wikimediaID = "wikimedia"

    private let store: any ArtistArtworkPluginStore
    private let settings: any ArtistArtworkPluginSettingsRepository
    private let musicBrainz: MusicBrainzService
    private let trace: (@Sendable (String) -> Void)?
    private let operations = PluginManagementQueue()

    init(store: any ArtistArtworkPluginStore, settings: any ArtistArtworkPluginSettingsRepository,
         musicBrainz: MusicBrainzService, trace: (@Sendable (String) -> Void)? = nil) {
        self.store = store
        self.settings = settings
        self.musicBrainz = musicBrainz
        self.trace = trace
    }

    func search(providerID: String, query: ArtistArtworkQuery) async throws -> [ArtistArtworkCandidate] {
        let preferences = try await settings.artistArtworkProviderPreferences()
        guard preferences.first(where: { $0.id == providerID })?.enabled != false else { return [] }
        return try await queryProvider(id: providerID, query: query).candidates
    }

    func searchArtwork(name: String, report: @Sendable (String) -> Void) async throws -> ArtistArtworkSearch {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 8192 else { throw ArtistArtworkEditError.invalidQuery }
        let preferences = try await enabledProviders()
        var search = ArtistArtworkSearch(hasEnabledProviders: !preferences.isEmpty)
        for preference in preferences {
            try Task.checkCancellation()
            do {
                let response = try await queryProvider(id: preference.id, query: .init(artistName: name))
                search.results += response.candidates.map {
                    ArtistArtworkSearchResult(candidate: $0, providerName: response.name, imageHosts: response.imageHosts)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                search.failedProviders = true
                report("Artist artwork provider \(preference.id) failed: \(error.localizedDescription)")
            }
        }
        try Task.checkCancellation()
        return search
    }

    func automaticFetchEnabled() async throws -> Bool {
        try await settings.artistArtworkAutomaticFetchEnabled()
    }

    func setAutomaticFetchEnabled(_ enabled: Bool) async throws {
        try await settings.saveArtistArtworkAutomaticFetchEnabled(enabled)
    }

    nonisolated enum ArtworkResolution: Sendable { case disabled, skipped, exhausted, registered }

    func resolveArtwork(
        name: String, artistID: String, download: ArtistArtworkDownload, report: @Sendable (String) -> Void,
        register: @Sendable (Data, ArtistArtworkSource) async throws -> Bool
    ) async throws -> ArtworkResolution {
        guard try await automaticFetchEnabled() else { return .disabled }
        let preferences = try await enabledProviders()
        let nameKey = LibraryPolicy.normalizationKey(name)
        for preference in preferences {
            try Task.checkCancellation()
            guard try await automaticFetchEnabled() else { return .disabled }
            let imageHosts: [String]
            let matches: [ArtistArtworkCandidate]
            do {
                let response = try await queryProvider(id: preference.id, query: .init(artistName: name), artistID: artistID)
                imageHosts = response.imageHosts
                matches = response.candidates.filter {
                    LibraryPolicy.normalizationKey($0.artistName) == nameKey
                }
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                report("Artist artwork provider \(preference.id) failed: \(error.localizedDescription)")
                continue
            }
            guard Set(matches.map({ candidate in
                candidate.musicBrainzArtistID.map { "mbid:\($0)" } ?? "provider:\(candidate.externalID)"
            })).count == 1 else { continue }
            for candidate in matches {
                try Task.checkCancellation()
                guard try await automaticFetchEnabled() else { return .disabled }
                let data: Data
                do {
                    data = try await download(candidate.imageURL, imageHosts)
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                    report("Artist artwork download failed for \(preference.id): \(error.localizedDescription)")
                    continue
                }
                guard try await automaticFetchEnabled() else { return .disabled }
                if try await register(data, .init(providerID: preference.id, url: candidate.sourceURL)) {
                    return .registered
                }
                report("Artist artwork image was invalid for \(preference.id)")
            }
        }
        guard !preferences.isEmpty else { return .skipped }
        return try await automaticFetchEnabled() ? .exhausted : .disabled
    }

    private func queryProvider(id: String, query: ArtistArtworkQuery, artistID: String? = nil) async throws
        -> (candidates: [ArtistArtworkCandidate], name: String, imageHosts: [String]) {
        let started = ContinuousClock.now
        let requestID = trace == nil ? "" : UUID().uuidString
        trace?("artist artwork provider request provider=\(id) request_id=\(requestID) artist_id=\(artistID ?? "-")")
        do {
            let provider = try await store.provider(id: id)
            try Task.checkCancellation()
            let candidates = try await search(provider, query: query)
            trace?("artist artwork provider response provider=\(id) request_id=\(requestID) candidates=\(candidates.count) duration=\(ContinuousClock.now - started)")
            return (candidates, provider.name, provider.imageHosts)
        } catch {
            let failure = error as NSError
            trace?("artist artwork provider failed provider=\(id) request_id=\(requestID) error=\(failure.domain):\(failure.code) duration=\(ContinuousClock.now - started)")
            throw error
        }
    }

    private func search(_ provider: any ArtistArtworkProvider, query: ArtistArtworkQuery) async throws -> [ArtistArtworkCandidate] {
        let input = ArtistArtworkQuery(artistName: query.artistName, musicBrainzArtistID: query.musicBrainzArtistID)
        guard provider.requiresMusicBrainz else { return try await provider.search(input) }
        let name = input.artistName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard input.musicBrainzArtistID != nil || (!name.isEmpty && name.utf8.count <= 8192) else {
            throw ArtistArtworkPluginError("Supply an artist name or MusicBrainz artist ID")
        }
        let artists = try await musicBrainz.artworkArtists(.init(artistID: input.musicBrainzArtistID, name: name))
        var results: [ArtistArtworkCandidate] = []
        for artist in artists {
            try Task.checkCancellation()
            results += try await provider.search(.init(artistName: artist.name, musicBrainzArtistID: artist.id,
                                                       disambiguation: artist.disambiguation, wikidataID: artist.wikidataID))
        }
        return results
    }

    private static func effectiveOrder(_ saved: [ArtistArtworkProviderPreference]) -> [ArtistArtworkProviderPreference] {
        saved.contains(where: { $0.id == wikimediaID }) ? saved : saved + [.init(id: wikimediaID)]
    }

    private func enabledProviders() async throws -> [ArtistArtworkProviderPreference] {
        Self.effectiveOrder(try await settings.artistArtworkProviderPreferences()).filter(\.enabled)
    }

    func list() async throws -> [ArtistArtworkPlugin] {
        try await operations.run { [store, settings] in
            var plugins: [ArtistArtworkPlugin] = []
            for preference in Self.effectiveOrder(try await settings.artistArtworkProviderPreferences()) {
                try Task.checkCancellation()
                var plugin = await store.inspect(id: preference.id)
                plugin.enabled = preference.enabled
                plugins.append(plugin)
            }
            try Task.checkCancellation()
            return plugins
        }
    }

    func install(archive: URL) async throws {
        try await operations.run { [store, settings] in
            var order = Self.effectiveOrder(try await settings.artistArtworkProviderPreferences())
            let id = try await store.install(archive: archive)
            guard !order.contains(where: { $0.id == id }) else { return }
            order.append(.init(id: id))
            do {
                try await settings.saveArtistArtworkProviderPreferences(order)
            } catch {
                let writeFailure = error
                do {
                    try await store.remove(id: id)
                } catch {
                    throw ArtistArtworkPluginError("Save plugin: \(writeFailure.localizedDescription). Cleanup: \(error.localizedDescription)")
                }
                throw writeFailure
            }
        }
    }

    func remove(id: String) async throws {
        guard id != Self.wikimediaID else { throw ArtistArtworkPluginError("Cannot remove a bundled plugin") }
        try await operations.run { [store, settings] in
            var order = Self.effectiveOrder(try await settings.artistArtworkProviderPreferences())
            guard let index = order.firstIndex(where: { $0.id == id }) else { return }
            try Task.checkCancellation()
            try await store.remove(id: id)
            order.remove(at: index)
            try await settings.saveArtistArtworkProviderPreferences(order)
        }
    }

    func move(id: String, to destination: Int) async throws {
        try await operations.run { [settings] in
            var order = Self.effectiveOrder(try await settings.artistArtworkProviderPreferences())
            guard let source = order.firstIndex(where: { $0.id == id }),
                  order.indices.contains(destination), source != destination else { return }
            order.insert(order.remove(at: source), at: destination)
            try await settings.saveArtistArtworkProviderPreferences(order)
        }
    }

    func setEnabled(id: String, enabled: Bool) async throws {
        try await operations.run { [settings] in
            var order = Self.effectiveOrder(try await settings.artistArtworkProviderPreferences())
            guard let index = order.firstIndex(where: { $0.id == id }), order[index].enabled != enabled else { return }
            try Task.checkCancellation()
            order[index].enabled = enabled
            try await settings.saveArtistArtworkProviderPreferences(order)
        }
    }
}
