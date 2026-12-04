import Foundation
import SharedLogic

/// The shared `AppReleaseSource` for the iOS channel: the release manifest names the latest
/// `ios-vX.Y.Z` tag and the GitHub release for that tag supplies its notes and IPA.
final class GitHubAppReleaseSource: NSObject, AppReleaseSource, @unchecked Sendable {
    typealias Fetch = @Sendable (URL) async throws -> Data

    static let manifestURL = URL(string: "https://raw.githubusercontent.com/misa198/airmedy/master/releases/latest-release.json")!
    private static let releasesURL = URL(string: "https://api.github.com/repos/misa198/airmedy/releases/tags")!
    private static let channel = ReleaseChannel.ios

    private let fetch: Fetch

    init(fetch: @escaping Fetch = GitHubAppReleaseSource.download) {
        self.fetch = fetch
    }

    /// The manifest's iOS tag, or an empty tag (never newer) while no iOS release is published.
    func latestTag() async throws -> String {
        try JSONDecoder().decode(Manifest.self, from: await fetch(Self.manifestURL)).ios?.tag ?? ""
    }

    func publishedRelease(tag: String) async throws -> AppUpdate? {
        guard let version = Self.channel.versionOf(tag: tag) else {
            throw URLError(.badURL)
        }
        let release = try JSONDecoder().decode(Release.self, from: await fetch(Self.releasesURL.appendingPathComponent(tag)))
        guard release.tag == tag, !release.draft, release.publishedAt?.isEmpty == false,
              release.assets.contains(where: { $0.state == "uploaded" && $0.name.hasSuffix(".ipa") }) else {
            return nil
        }
        return AppUpdate(version: version, notes: release.body ?? "",
                         releaseUrl: "https://github.com/misa198/airmedy/releases/tag/\(tag)")
    }

    @Sendable static func download(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Airmedy-iOS", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private struct Manifest: Decodable {
        var ios: Pointer?
    }

    private struct Pointer: Decodable {
        var tag: String
    }

    private struct Release: Decodable {
        var tag: String
        var draft: Bool
        var publishedAt: String?
        var body: String?
        var assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tag = "tag_name", draft, publishedAt = "published_at", body, assets
        }
    }

    private struct Asset: Decodable {
        var name: String
        var state: String
    }
}

/// Versions whose update notice was already shown, kept in `UserDefaults` so each release is
/// announced at most once, even across launches.
final class UpdateNoticeDefaults: NSObject, UpdateNoticeStore, @unchecked Sendable {
    static let key = "app_update_shown_versions"

    private let defaults: UserDefaults
    private let lock = NSLock()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func wasShown(version: String) async throws -> KotlinBoolean {
        KotlinBoolean(bool: lock.withLock { shown.contains(version) })
    }

    func markShown(version: String) async throws -> KotlinBoolean {
        KotlinBoolean(bool: lock.withLock {
            var versions = shown
            guard !versions.contains(version) else { return false }
            versions.append(version)
            defaults.set(versions, forKey: Self.key)
            return true
        })
    }

    private var shown: [String] {
        defaults.stringArray(forKey: Self.key) ?? []
    }
}
