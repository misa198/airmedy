import SwiftUI

func volumeIcon(volume: Double, muted: Bool, filled: Bool) -> Image {
    if muted {
        return Image(systemName: filled ? "speaker.slash.fill" : "speaker.slash")
    }
    return Image(systemName: filled ? "speaker.wave.3.fill" : "speaker.wave.3", variableValue: volume)
        .symbolRenderingMode(.hierarchical)
        .symbolVariableValueMode(.color)
}
