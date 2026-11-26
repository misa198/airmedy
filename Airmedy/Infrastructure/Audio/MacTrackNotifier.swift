import Foundation
import UserNotifications

actor MacTrackNotifier: TrackTransitionNotifier {
    private var authorized: Bool?
    private let artworkDirectory: URL
    private let log: AppLog

    init(artworkDirectory: URL, log: AppLog) {
        self.artworkDirectory = artworkDirectory
        self.log = log
    }

    func notify(_ track: Track) async {
        let center = UNUserNotificationCenter.current()
        if authorized == nil {
            do { authorized = try await center.requestAuthorization(options: [.alert]) }
            catch {
                authorized = false
                log.error("Notification authorization failed", detail: error.localizedDescription)
            }
        }
        guard authorized == true else { return }
        let content = UNMutableNotificationContent()
        content.title = track.title.isEmpty ? URL(fileURLWithPath: track.path).lastPathComponent : track.title
        content.body = [track.rawArtistNames, track.albumTitle].filter { !$0.isEmpty }.joined(separator: " • ")
        content.sound = nil
        if !track.artworkKey.isEmpty {
            let image = artworkDirectory.appendingPathComponent(track.artworkKey)
            if FileManager.default.fileExists(atPath: image.path),
               let attachment = try? UNNotificationAttachment(identifier: "artwork", url: image, options: nil) {
                content.attachments = [attachment]
            }
        }
        do { try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) }
        catch { log.error("Track notification failed", detail: error.localizedDescription) }
    }
}
