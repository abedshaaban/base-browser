import SwiftUI

/// Components shared by both layouts.

struct AddressPill: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        HStack {
            Text(store.selectedTab?.url?.host() ?? "Search or enter URL")
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            ExtensionToolbarItems()
        }
        .padding(8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture { store.presentCommandBarForCurrentURL() }
        .padding(.horizontal, 4)
    }
}

struct FaviconView: View {
    let tab: Tab

    var body: some View {
        Group {
            if let image = tab.favicon ?? FaviconLoader.shared.cached(for: tab.url) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Image(systemName: "globe").foregroundStyle(.secondary)
            }
        }
        .frame(width: 16, height: 16)
        .opacity(tab.isSuspended ? 0.6 : 1)
    }
}
