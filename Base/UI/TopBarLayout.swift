import SwiftUI

/// Classic layout: horizontal tabs on top, page below.
struct TopBarLayout: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Color.clear.frame(width: 70) // traffic lights
                ForEach(store.activeSpace.allTabs) { tab in
                    HStack(spacing: 6) {
                        FaviconView(tab: tab)
                        Text(tab.displayTitle).lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: 200, minHeight: 28)
                    .background(
                        store.activeSpace.selectedTabID == tab.id ? AnyShapeStyle(.background) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: 6)
                    )
                    .onTapGesture { store.select(tab) }
                }
                Spacer()
            }
            .frame(height: 38)
            AddressPill().padding(.bottom, 6).padding(.horizontal, 6)
            ContentArea()
        }
        .background(.regularMaterial)
    }
}
