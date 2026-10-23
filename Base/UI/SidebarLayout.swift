import SwiftUI

/// Arc-style layout: vertical tabs on the left, page on the right.
struct SidebarLayout: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        HStack(spacing: 0) {
            if store.isSidebarVisible {
                SidebarView()
                    .frame(width: 240)
                    .transition(.move(edge: .leading))
            }
            ContentArea()
                .padding(.vertical, 8)
                .padding(.trailing, 8)
                .padding(.leading, store.isSidebarVisible ? 0 : 8)
        }
        .background(Color(hex: store.activeSpace.colorHex).opacity(0.18))
        .background(.regularMaterial)
    }
}

struct SidebarView: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.frame(height: 28) // traffic lights
            AddressPill()
            List {
                ForEach(store.activeSpace.allTabs) { tab in
                    TabRow(tab: tab)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            HStack {
                ForEach(store.spaces) { space in
                    Button { store.selectSpace(space) } label: {
                        Image(systemName: space.icon)
                            .foregroundStyle(space.id == store.activeSpaceID ? Color(hex: space.colorHex) : .secondary)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button { store.addSpace(name: "Space \(store.spaces.count + 1)") } label: { Image(systemName: "plus") }
                    .buttonStyle(.plain)
            }
            .padding(10)
        }
        .padding(.horizontal, 6)
    }
}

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

struct TabRow: View {
    @Environment(BrowserStore.self) private var store
    let tab: Tab

    var body: some View {
        HStack(spacing: 8) {
            FaviconView(tab: tab)
            Text(tab.displayTitle).lineLimit(1)
            Spacer()
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .listRowBackground(
            store.activeSpace.selectedTabID == tab.id
                ? RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.35)) : nil
        )
        .onTapGesture { store.select(tab) }
        .contextMenu {
            Button(store.activeSpace.isPinned(tab) ? "Unpin" : "Pin") { store.togglePin(tab) }
            Button("Close Tab") { store.close(tab) }
        }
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
