import SwiftUI

/// Root view: picks the layout and overlays the command bar.
struct BrowserWindow: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Group {
            if store.isPageFullscreen {
                // A full-screen video gets the whole window; Esc or the page's own button brings the rest back.
                ContentArea()
            } else {
                switch store.layoutMode {
                case .sidebar: SidebarLayout()
                case .topBar: TopBarLayout()
                }
            }
        }
        .overlay { SpaceEditorOverlay() }
        .overlay { CommandBarOverlay() }
        .frame(minWidth: 640, minHeight: 400)
        .sheet(isPresented: $store.isSetupPresented) {
            SetupView().environment(store)
        }
        .task { store.presentSetupIfFirstRun() }
        .ignoresSafeArea()
    }
}
