import Foundation

extension LyricsFormat {
    var displayName: LocalizedStringResource {
        switch self {
        case .ttml: "settings.integrations.lyrics_plugins.format_labels.TTML"
        case .lrc: "settings.integrations.lyrics_plugins.format_labels.LRC"
        case .plainText: "settings.integrations.lyrics_plugins.format_labels.PLAIN_TEXT"
        case .lqe: "Lyricify Quick Export (LQE)"
        case .lys: "Lyricify Syllable (LYS)"
        case .yrc: "NetEase YRC"
        case .qrc: "QQ QRC"
        case .spl: "Salt Player Lyrics (SPL)"
        case .lyl: "Lyricify Lines (LYL)"
        }
    }
}

func lyricsProviderDisplayName(_ id: String, manifestName: String? = nil) -> String {
    if id == "lrclib" { return "LRCLIB" }
    if let manifestName, !manifestName.isEmpty { return manifestName }
    return id == "lrc-red" ? "lrc.red" : id
}
