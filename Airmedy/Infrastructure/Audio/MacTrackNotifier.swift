import Foundation
import UserNotifications

actor MacTrackNotifier: TrackTransitionNotifier {
    static let requestPrefix = "track-advance-"
    private let artwork: any ArtworkCache
    private let locale: @MainActor @Sendable () -> Locale
    private let log: AppLog

    init(artwork: any ArtworkCache, locale: @escaping @MainActor @Sendable () -> Locale, log: AppLog) {
        self.artwork = artwork
        self.locale = locale
        self.log = log
    }

    func notify(_ track: Track) async {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional:
            break
        case .notDetermined:
            do {
                guard try await center.requestAuthorization(options: [.alert]) else { return }
            } catch {
                log.error("Notification authorization failed", detail: error.localizedDescription)
                return
            }
        default:
            return
        }

        let content = Self.content(for: track, locale: await locale())
        let id = Self.requestPrefix + UUID().uuidString
        let image = FileManager.default.temporaryDirectory.appendingPathComponent(id + ".jpg")
        defer { try? FileManager.default.removeItem(at: image) }
        // macOS can move the attachment into its own storage.
        if !track.artworkKey.isEmpty, let cover = try? await artwork.artwork(for: track.artworkKey, size: .medium),
           (try? cover.write(to: image, options: .atomic)) != nil,
           let attachment = try? UNNotificationAttachment(identifier: "artwork", url: image) {
            content.attachments = [attachment]
        }
        do { try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) }
        catch { log.error("Track notification failed", detail: error.localizedDescription) }
    }

    static func content(for track: Track, locale: Locale) -> UNMutableNotificationContent {
        let whitespace = CharacterSet.whitespacesAndNewlines
        let title = track.title.trimmingCharacters(in: whitespace)
        let path = track.path.trimmingCharacters(in: whitespace)
        let filename = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            .trimmingCharacters(in: whitespace)
        let artists = track.artists.map { $0.name.trimmingCharacters(in: whitespace) }
            .filter { !$0.isEmpty }.joined(separator: ", ")
        let artist = artists.isEmpty ? track.rawArtistNames.trimmingCharacters(in: whitespace) : artists
        let album = track.albumTitle.trimmingCharacters(in: whitespace)

        let content = UNMutableNotificationContent()
        content.title = [title, filename].first { !$0.isEmpty && $0 != "." && $0 != "/" }
            ?? String(localized: LocalizedStringResource("tray.unknown_track", locale: locale))
        let artistLabel = artist.isEmpty
            ? String(localized: LocalizedStringResource("library.unknown_artist", locale: locale)) : artist
        let albumLabel = album.isEmpty
            ? String(localized: LocalizedStringResource("library.unknown_album", locale: locale)) : album
        content.body = "\(artistLabel) • \(albumLabel)"
        return content
    }
}
