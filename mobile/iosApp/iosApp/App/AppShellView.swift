import SwiftUI

/// Root shell: a native Liquid Glass tab bar with one navigation stack per tab
/// and the mini player hosted as the tab bar's bottom accessory.
///
/// The full screen player opens from the mini player as a full screen cover
/// and slides down off the screen when dismissed.
struct AppShellView: View {
    @Bindable var router: AppRouter

    var body: some View {
        TabView(selection: router.selectionBinding) {
            ForEach(AppTab.allCases) { tab in
                Tab(value: tab) {
                    TabStackView(tab: tab, path: router.pathBinding(for: tab))
                } label: {
                    Label(tab.title, systemImage: tab.symbol)
                }
                .accessibilityIdentifier("tab.\(tab.rawValue)")
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: !router.hidesBottomAccessory) {
            MiniPlayerView {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { router.presentFullScreenPlayer() }
            }
        }
        .fullScreenCover(isPresented: $router.isFullScreenPlayerPresented) {
            FullScreenPlayerView()
        }
        .environment(router)
    }
}

/// A tab's own `NavigationStack`. Its history lives in `AppRouter`, so it
/// survives tab switches independently of the other tabs.
private struct TabStackView: View {
    let tab: AppTab
    @Binding var path: NavigationPath

    var body: some View {
        NavigationStack(path: $path) {
            switch tab {
            case .home:
                HomeView()
            case .insight:
                InsightView()
            case .library:
                LibraryView()
            case .settings:
                SettingsView()
            }
        }
    }
}

#Preview {
    AppShellView(router: AppRouter())
}
