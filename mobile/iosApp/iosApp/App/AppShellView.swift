import SwiftUI

/// Root shell: a native Liquid Glass tab bar with one navigation stack per tab
/// and the mini player hosted as the tab bar's bottom accessory.
///
/// The full screen player opens with a zoom transition whose source is the
/// mini player, so it grows out of the accessory and can be dismissed
/// interactively by dragging down, shrinking back into the mini player.
struct AppShellView: View {
    @Bindable var router: AppRouter
    @Namespace private var playerTransition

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
        .tabViewBottomAccessory {
            MiniPlayerView(onExpand: router.presentFullScreenPlayer)
                .matchedTransitionSource(id: PlayerTransition.sourceID, in: playerTransition)
        }
        .overlay {
            // Fades in behind the cover as the player grows and out once a
            // dismissal commits. It hides the light shell around the zoom
            // transition's rounded corners while the transition settles.
            if router.isFullScreenPlayerPresented {
                FullScreenPlayerBackdrop()
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: router.isFullScreenPlayerPresented)
        .fullScreenCover(isPresented: $router.isFullScreenPlayerPresented) {
            FullScreenPlayerView()
                .navigationTransition(.zoom(sourceID: PlayerTransition.sourceID, in: playerTransition))
        }
    }
}

private enum PlayerTransition {
    static let sourceID = "nowPlaying"
}

/// A tab's own `NavigationStack`. Its history lives in `AppRouter`, so it
/// survives tab switches independently of the other tabs.
private struct TabStackView: View {
    let tab: AppTab
    @Binding var path: NavigationPath

    var body: some View {
        NavigationStack(path: $path) {
            switch tab {
            case .library:
                LibraryView()
            case .settings:
                SettingsView()
            default:
                TabPlaceholderView(tab: tab)
            }
        }
    }
}

#Preview {
    AppShellView(router: AppRouter())
}
