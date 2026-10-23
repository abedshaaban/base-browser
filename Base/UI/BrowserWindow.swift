import SwiftUI

/// Root view: picks the layout and overlays the command bar.
struct BrowserWindow: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        Group {
            switch store.layoutMode {
            case .sidebar: SidebarLayout()
            case .topBar: TopBarLayout()
            }
        }
        .overlay { SpaceEditorOverlay() }
        .overlay { CommandBarOverlay() }
        .frame(minWidth: 640, minHeight: 400)
        .ignoresSafeArea()
    }
}
