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

                // Fake content so Home can exercise scrolling and tab bar minimization.
                if tab == .home {
                    ForEach(1...20, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: "Section \(index)")
                                .font(.headline)
                            Text(verbatim: Self.loremIpsum)
                                .font(.body)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .background(colors.background)
        .navigationTitle(Text(tab.title))
        .accessibilityIdentifier("screen.\(tab.rawValue)")
    }

    private static let loremIpsum = """
        Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor \
        incididunt ut labore et dolore magna aliqua. Ut enim ad minim veniam, quis nostrud \
        exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat. Duis aute irure \
        dolor in reprehenderit in voluptate velit esse cillum dolore eu fugiat nulla pariatur.
        """
}

#Preview {
    NavigationStack {
        TabPlaceholderView(tab: .home)
    }
}
