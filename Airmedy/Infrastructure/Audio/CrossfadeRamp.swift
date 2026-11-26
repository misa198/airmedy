import Foundation

/// Equal-power crossfade curve evaluated per frame on the render thread.
/// A command packs (generation, kind, length) into one 64-bit word so the
/// control side publishes it with a single atomic store and the render side
/// latches the start frame on the first render after it changes.
nonisolated struct CrossfadeRamp: Equatable {
    enum Kind: UInt64 {
        /// Unity gain.
        case steady = 0
        case fadeIn = 1
        case fadeOut = 2
    }

    static let lengthBits: UInt64 = 40
    static let lengthMask: UInt64 = (1 << lengthBits) - 1

    var generation: UInt64
    var kind: Kind
    /// Ramp length in frames; 0 jumps straight to the final gain.
    var length: Int

    init(generation: UInt64, kind: Kind, length: Int) {
        self.generation = generation & 0xFFFF
        self.kind = kind
        self.length = min(max(length, 0), Int(Self.lengthMask))
    }

    init(packed: UInt64) {
        generation = packed >> 48
        kind = Kind(rawValue: (packed >> Self.lengthBits) & 0xFF) ?? .steady
        length = Int(packed & Self.lengthMask)
    }

    var packed: UInt64 { generation << 48 | kind.rawValue << Self.lengthBits | UInt64(length) }

    /// Gain `elapsed` frames after the ramp started: sin for the incoming deck,
    /// cos for the outgoing one, so the summed power stays constant.
    func gain(elapsed: Int) -> Float {
        switch kind {
        case .steady: return 1
        case .fadeIn, .fadeOut:
            let progress: Float = length <= 0 ? 1 : min(max(Float(elapsed) / Float(length), 0), 1)
            if progress >= 1 { return kind == .fadeIn ? 1 : 0 }
            let angle = progress * .pi / 2
            return kind == .fadeIn ? sin(angle) : cos(angle)
        }
    }

    func isFinished(elapsed: Int) -> Bool { kind == .steady || elapsed >= length }
}
