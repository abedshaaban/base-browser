import SwiftUI

/// Classic layout: horizontal tabs on top, navigation + address below, page underneath.
struct TopBarLayout: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            TabStrip()
            NavigationBar()
            Divider()
            ContentArea()
        }
        .background(Color(hex: store.activeSpace.colorHex).opacity(0.12))
        .background(.regularMaterial)
    }
}
