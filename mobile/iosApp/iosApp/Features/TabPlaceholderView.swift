import SwiftUI

/// Temporary root content for a tab until its feature is implemented.
struct TabPlaceholderView: View {
    let tab: AppTab
    @Environment(\.airmedyColors) private var colors

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(tab.placeholder)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 32)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .background(colors.background)
        .rootTabHeader(tab)
        .accessibilityIdentifier("screen.\(tab.rawValue)")
    }
}

#Preview {
    NavigationStack {
        TabPlaceholderView(tab: .insight)
    }
}
