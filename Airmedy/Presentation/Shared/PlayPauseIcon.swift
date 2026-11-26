import SwiftUI

struct PlayPauseIcon: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isPlaying: Bool
    var playOffset: CGFloat = 1
    var pauseOffset: CGFloat = 0

    var body: some View {
        ZStack {
            Image(systemName: "play.fill")
                .opacity(isPlaying ? 0 : 1)
                .scaleEffect(isPlaying ? 0.8 : 1)
                .rotationEffect(.degrees(isPlaying ? -90 : 0))
                .offset(x: playOffset)
            Image(systemName: "pause.fill")
                .opacity(isPlaying ? 1 : 0)
                .scaleEffect(isPlaying ? 1 : 0.8)
                .rotationEffect(.degrees(isPlaying ? 0 : 90))
                .offset(x: pauseOffset)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isPlaying)
        .compositingGroup()
    }
}
