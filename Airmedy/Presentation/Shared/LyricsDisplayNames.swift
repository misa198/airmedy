import Foundation

extension LyricsFormat {
    var displayName: LocalizedStringResource {
        switch self {
        case .ttml: "TTML"
        case .lrc: "LRC"
        case .plainText: "settings.integrations.lyrics_plugins.format_labels.PLAIN_TEXT"
        case .lqe: "Lyricify Quick Export"
        case .lys: "Lyricify Syllable"
        case .yrc: "NetEase YRC"
        case .qrc: "QQ QRC"
        case .spl: "SPL"
        case .lyl: "Lyricify Lines"
        }
    }
}

func lyricsProviderDisplayName(_ id: String, manifestName: String? = nil) -> String {
    if id == "lrclib" { return "LRCLIB" }
    if let manifestName, !manifestName.isEmpty { return manifestName }
    return id == "lrc-red" ? "lrc.red" : id
}
