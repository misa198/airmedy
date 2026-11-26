import Foundation

extension LyricsFormat {
    var displayName: LocalizedStringResource {
        switch self {
        case .ttml: "settings.integrations.lyrics_plugins.format_labels.TTML"
        case .lrc: "settings.integrations.lyrics_plugins.format_labels.LRC"
        case .plainText: "settings.integrations.lyrics_plugins.format_labels.PLAIN_TEXT"
        }
    }
}

func lyricsProviderDisplayName(_ id: String, manifestName: String? = nil) -> String {
    if id == "lrclib" { return "LRCLIB" }
    if let manifestName, !manifestName.isEmpty { return manifestName }
    return id == "lrc-red" ? "lrc.red" : id
}
