import SharedLogic
import XCTest
@testable import Airmedy

final class AppUpdateTests: XCTestCase {
    func testReadsTheIOSTagAndItsPublishedRelease() async throws {
        let source = GitHubAppReleaseSource { url in
            if url == GitHubAppReleaseSource.manifestURL {
                return Data(#"{"desktop":{"tag":"v1.4.0"},"android":{"tag":"android-v2.0.0"},"ios":{"tag":"ios-v1.1.0"}}"#.utf8)
            }
            XCTAssertEqual(url.absoluteString, "https://api.github.com/repos/misa198/airmedy/releases/tags/ios-v1.1.0")
            return Self.release()
        }
        let tag = try await source.latestTag()
        XCTAssertEqual(tag, "ios-v1.1.0")
        let update = try await source.publishedRelease(tag: tag)
        XCTAssertEqual(update?.version, "1.1.0")
        XCTAssertEqual(update?.notes, "## New\n- Mood Radio")
        XCTAssertEqual(update?.releaseUrl, "https://github.com/misa198/airmedy/releases/tag/ios-v1.1.0")
    }

    func testAManifestWithoutIOSNeverAnnounces() async throws {
        let source = GitHubAppReleaseSource { _ in Data(#"{"android":{"tag":"android-v2.0.0"}}"#.utf8) }
        let tag = try await source.latestTag()
        XCTAssertEqual(tag, "")
        let notices = UpdateNoticeDefaults(defaults: try Self.defaults())
        let update = try await CheckForAppUpdate(releases: source, notices: notices, channel: .ios).check(installedVersion: "1.0.0")
        XCTAssertNil(update)
    }

    func testRejectsUnpublishedReleases() async throws {
        for body in [Self.release(draft: true), Self.release(asset: "Airmedy.zip"), Self.release(state: "starter"),
                     Self.release(publishedAt: "null"), Self.release(tag: "ios-v1.0.9")] {
            let update = try await GitHubAppReleaseSource { _ in body }.publishedRelease(tag: "ios-v1.1.0")
            XCTAssertNil(update)
        }
        do {
            _ = try await GitHubAppReleaseSource { _ in Self.release() }.publishedRelease(tag: "android-v1.1.0")
            XCTFail("An Android tag must not be fetched")
        } catch {}
    }

    func testRecordsEachVersionOnce() async throws {
        let defaults = try Self.defaults()
        let notices = UpdateNoticeDefaults(defaults: defaults)
        var shown = try await notices.wasShown(version: "1.1.0")
        XCTAssertFalse(shown.boolValue)
        var marked = try await notices.markShown(version: "1.1.0")
        XCTAssertTrue(marked.boolValue)
        marked = try await UpdateNoticeDefaults(defaults: defaults).markShown(version: "1.1.0")
        XCTAssertFalse(marked.boolValue)
        shown = try await UpdateNoticeDefaults(defaults: defaults).wasShown(version: "1.1.0")
        XCTAssertTrue(shown.boolValue)
    }

    @MainActor
    func testPresentsANewReleaseOncePerSessionAndAcrossLaunches() async throws {
        let defaults = try Self.defaults()
        let source = GitHubAppReleaseSource { url in
            url == GitHubAppReleaseSource.manifestURL ? Data(#"{"ios":{"tag":"ios-v1.1.0"}}"#.utf8) : Self.release()
        }
        let model = AppUpdateModel(
            checker: CheckForAppUpdate(releases: source, notices: UpdateNoticeDefaults(defaults: defaults), channel: .ios),
            installedVersion: "1.0.0") { XCTFail("Unexpected failure: \($0)") }
        model.checkOnce()
        model.checkOnce()
        try await Self.until { model.pending != nil }
        XCTAssertEqual(model.pending?.version, "1.1.0")
        XCTAssertEqual(model.pending?.releaseURL.absoluteString, "https://github.com/misa198/airmedy/releases/tag/ios-v1.1.0")
        model.dismiss()
        XCTAssertNil(model.pending)

        let relaunched = CheckForAppUpdate(releases: source, notices: UpdateNoticeDefaults(defaults: defaults), channel: .ios)
        let again = try await relaunched.check(installedVersion: "1.0.0")
        XCTAssertNil(again)
    }

    @MainActor
    func testLogsFailuresWithoutRecordingOrPresenting() async throws {
        let defaults = try Self.defaults()
        var failures = 0
        let model = AppUpdateModel(
            checker: CheckForAppUpdate(releases: GitHubAppReleaseSource { _ in throw URLError(.notConnectedToInternet) },
                                       notices: UpdateNoticeDefaults(defaults: defaults), channel: .ios),
            installedVersion: "1.0.0") { _ in failures += 1 }
        model.checkOnce()
        try await Self.until { failures > 0 }
        XCTAssertEqual(failures, 1)
        XCTAssertNil(model.pending)
        XCTAssertNil(defaults.stringArray(forKey: UpdateNoticeDefaults.key))
    }

    func testParsesReleaseNoteBlocks() {
        let blocks = ReleaseNotesMarkdown.blocks("""
        ## What's new
        - **Mood Radio**
        * Lyrics
        1. First

        Line one
        line two
        > Note
        ```
        let x = 1
        ```
        ---
        """)
        XCTAssertEqual(blocks, [
            .heading(level: 2, text: "What's new"),
            .bullet(marker: "•", text: "**Mood Radio**"),
            .bullet(marker: "•", text: "Lyrics"),
            .bullet(marker: "1.", text: "First"),
            .paragraph("Line one line two"),
            .quote("Note"),
            .code("let x = 1"),
        ])
        XCTAssertTrue(ReleaseNotesMarkdown.blocks(" \n\n").isEmpty)
    }

    private static func release(tag: String = "ios-v1.1.0", draft: Bool = false, publishedAt: String = #""2026-12-01T00:00:00Z""#,
                                asset: String = "Airmedy-ios-ios-v1.1.0-unsigned.ipa", state: String = "uploaded") -> Data {
        Data("""
        {"tag_name":"\(tag)","draft":\(draft),"prerelease":true,"published_at":\(publishedAt),\
        "body":"## New\\n- Mood Radio","assets":[{"name":"\(asset)","state":"\(state)"}]}
        """.utf8)
    }

    private static func defaults() throws -> UserDefaults {
        let suite = "airmedy-tests.update.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @MainActor
    private static func until(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }
}
