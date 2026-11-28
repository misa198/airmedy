nonisolated enum AudioQuality: Equatable {
    case lossy, lossless, hiRes, dsd

    init?(track: Track) {
        switch track.format.lowercased() {
        case "mp3", "aac", "ogg", "opus":
            self = .lossy
        case "dsf", "dff":
            self = .dsd
        case "m4a", "mp4":
            guard !track.codec.isEmpty else { return nil }
            self = track.codec == "alac" ? Self.losslessTier(track) : .lossy
        case "flac", "wav", "aiff", "ape", "wv":
            self = Self.losslessTier(track)
        default:
            return nil
        }
    }

    private static func losslessTier(_ track: Track) -> Self {
        track.bitDepth > 16 || track.sampleRate > 48_000 ? .hiRes : .lossless
    }
}
