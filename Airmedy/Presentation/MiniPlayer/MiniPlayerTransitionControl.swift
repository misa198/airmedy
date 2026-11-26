import SwiftUI

struct MiniPlayerTransitionControl: View {
    var body: some View {
        Image("AirmedyLogo")
            .resizable()
            .scaledToFit()
            .frame(width: 48, height: 48)
            .accessibilityLabel(Text(verbatim: "Airmedy"))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("miniPlayer.control.transition")
    }
}
