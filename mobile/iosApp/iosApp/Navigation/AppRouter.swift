import Observation
import SwiftUI

/// Owns the selected tab and one independent navigation history per tab.
///
/// Switching tabs preserves each tab's stack. Re-selecting the active tab pops
/// its stack back to the root, matching standard iOS tab behavior.
@MainActor
@Observable
final class AppRouter {
    private(set) var selectedTab: AppTab
    private var paths: [AppTab: NavigationPath]

    /// Whether the full screen player covers the tab shell. It sits above all
    /// tab stacks, so presenting it never changes any tab's history.
    var isFullScreenPlayerPresented = false

    /// Set while a screen such as playlist reordering needs the bottom edge to itself;
    /// the shell then removes the mini player accessory.
    var hidesBottomAccessory = false

    init(selectedTab: AppTab = .home) {
        self.selectedTab = selectedTab
        self.paths = Dictionary(uniqueKeysWithValues: AppTab.allCases.map { ($0, NavigationPath()) })
    }

    func select(_ tab: AppTab) {
        if tab == selectedTab {
            popToRoot(tab)
        } else {
            selectedTab = tab
        }
    }

    func path(for tab: AppTab) -> NavigationPath {
        paths[tab] ?? NavigationPath()
    }

    func setPath(_ path: NavigationPath, for tab: AppTab) {
        paths[tab] = path
    }

    func push<Route: Hashable>(_ route: Route, in tab: AppTab? = nil) {
        paths[tab ?? selectedTab, default: NavigationPath()].append(route)
    }

    func pop(in tab: AppTab? = nil) {
        let tab = tab ?? selectedTab
        guard let path = paths[tab], !path.isEmpty else { return }
        paths[tab]?.removeLast()
    }

    func popToRoot(_ tab: AppTab? = nil) {
        paths[tab ?? selectedTab] = NavigationPath()
    }

    func presentFullScreenPlayer() {
        isFullScreenPlayerPresented = true
    }

    func dismissFullScreenPlayer() {
        isFullScreenPlayerPresented = false
    }

    // MARK: Bindings

    var selectionBinding: Binding<AppTab> {
        Binding(get: { self.selectedTab }, set: { self.select($0) })
    }

    func pathBinding(for tab: AppTab) -> Binding<NavigationPath> {
        Binding(get: { self.path(for: tab) }, set: { self.setPath($0, for: tab) })
    }
}
