import XCTest
import UserNotifications
@testable import Airmedy

final class TrackNotificationTests: XCTestCase {
    func testNotificationContentUsesTrackMetadataAndLocalizedFallbacks() {
        let english = Locale(identifier: "en")
        let track = Track(path: "/Music/Evening.flac", title: " Evening Mix ", albumTitle: " Live ",
                          rawArtistNames: "Raw tags", artists: [.init(id: "1", name: " Ada "),
                                                                .init(id: "2", name: " "),
                                                                .init(id: "3", name: "Bao")])
        let content = MacTrackNotifier.content(for: track, locale: english)
        XCTAssertEqual(content.title, "Evening Mix")
        XCTAssertEqual(content.body, "Ada, Bao • Live")
        XCTAssertNil(content.sound)

        let fallback = MacTrackNotifier.content(
            for: Track(path: "/Music/Evening.flac", title: " ", rawArtistNames: " Raw tags "), locale: english)
        XCTAssertEqual(fallback.title, "Evening")
        XCTAssertEqual(fallback.body, "Raw tags • Unknown Album")

        let missing = MacTrackNotifier.content(for: Track(), locale: Locale(identifier: "vi"))
        XCTAssertEqual(missing.title, "Bài hát không rõ tên")
        XCTAssertEqual(missing.body, "Nghệ sĩ không xác định • Album không xác định")
    }
}
