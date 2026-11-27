import AppKit
import SwiftUI

/// First row of the top bar: space switcher, pinned tabs (the favorites every space shares, then the
/// space's pinned list without its folders), regular tabs, new-tab button.
/// Empty space drags the window (the title bar is hidden).
struct TabStrip: View {
    @Environment(BrowserStore.self) private var store
    @State private var dragging: Tab?

    private let minTabWidth: CGFloat = 100
    private let maxTabWidth: CGFloat = 220
    private let spacing: CGFloat = 2
    private let newTabButtonWidth: CGFloat = 32

    var body: some View {
        let space = store.activeSpace
        let pinnedList = space.pinnedListTabs
        HStack(spacing: 6) {
            Color.clear.frame(width: 72) // traffic lights
            SpaceSwitcher()
            if !store.favorites.isEmpty || !pinnedList.isEmpty {
                HStack(spacing: spacing) {
                    ForEach(store.favorites) { tab in
                        reorderable(TopBarTab(tab: tab, isPinned: true), tab: tab, space: nil)
                    }
                    // Their folders are a sidebar thing; here they are reordered and filed there.
                    ForEach(pinnedList) { tab in
                        TopBarTab(tab: tab, isPinned: true)
                    }
                }
                Divider().frame(height: 16)
            }
            GeometryReader { geometry in
                regularTabs(in: space, availableWidth: geometry.size.width)
            }
        }
        .padding(.trailing, 8)
        .frame(height: 40)
        .background {
            Color.clear
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .onTapGesture(count: 2) { NSApp.keyWindow?.performZoom(nil) }
        }
    }

    private func regularTabs(in space: Space, availableWidth: CGFloat) -> some View {
        let count = CGFloat(max(space.tabs.count, 1))
        let room = max(availableWidth - newTabButtonWidth, 0)
        let tabWidth = min(maxTabWidth, max(minTabWidth, (room - spacing * (count - 1)) / count))
        let contentWidth = CGFloat(space.tabs.count) * (tabWidth + spacing)

        return HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: spacing) {
                        ForEach(space.tabs) { tab in
                            reorderable(TopBarTab(tab: tab, isPinned: false), tab: tab, space: space)
                                .frame(width: tabWidth)
                                .id(tab.id)
                        }
                    }
                }
                .frame(width: min(contentWidth, room))
                .onChange(of: space.selectedTabID) { _, id in
                    guard let id else { return }
                    withAnimation(.snappy) { proxy.scrollTo(id) }
                }
            }
            ToolbarIconButton(systemImage: "plus", help: ShortcutMap.current.hint("New Tab", .newTab)) { store.presentCommandBarForNewTab() }
                .frame(width: newTabButtonWidth)
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)
    }

    /// `space` nil: one of the favorites.
    private func reorderable(_ view: TopBarTab, tab: Tab, space: Space?) -> some View {
        view
            .onDrag {
                dragging = tab
                return NSItemProvider(object: tab.id.uuidString as NSString)
            }
            .onDrop(of: [.text], delegate: TabReorderDropDelegate(
                target: tab, space: space, store: store, dragging: $dragging
            ))
    }
}

/// Live-reorders tabs within the same group (the favorites, `space` nil, or the space's regular tabs)
/// while dragging.
private struct TabReorderDropDelegate: DropDelegate {
    let target: Tab
    let space: Space?
    let store: BrowserStore
    @Binding var dragging: Tab?

    /// The tab being carried, if this drag is one: `dragging` stays set when a tab is let go
    /// somewhere else, and text dragged in from a page later would otherwise move it.
    private var carried: Tab? {
        guard let dragging, NSPasteboard(name: .drag).string(forType: .string) == dragging.id.uuidString else { return nil }
        return dragging
    }

    func validateDrop(info: DropInfo) -> Bool { carried != nil }

    func dropEntered(info: DropInfo) {
        guard let dragging = carried, dragging.id != target.id else { return }
        let tabs = space?.tabs ?? store.favorites
        guard let from = tabs.firstIndex(where: { $0.id == dragging.id }),
              let to = tabs.firstIndex(where: { $0.id == target.id }) else { return }
        withAnimation(.snappy) {
            store.moveTabs(in: space, from: IndexSet(integer: from), to: to > from ? to + 1 : to)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}

struct SpaceSwitcher: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        let active = store.activeSpace
        Menu {
            ForEach(store.spaces) { space in
                Button { store.selectSpace(space) } label: {
                    SpaceMenuLabel(title: space.name, icon: space.id == active.id ? "checkmark" : space.icon)
                }
            }
            Divider()
            Button("New Space…") { store.presentSpaceEditor(.create) }
            Button("Edit “\(active.name)”…") { store.presentSpaceEditor(.edit(active.id)) }
        } label: {
            HStack(spacing: 5) {
                SpaceIconView(icon: active.icon)
                    .foregroundStyle(Color(hex: active.colorHex))
                Text(active.name)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Switch Space")
    }
}

struct TopBarTab: View {
    @Environment(BrowserStore.self) private var store
    let tab: Tab
    let isPinned: Bool
    @State private var isHovered = false

    private var isSelected: Bool { store.activeSpace.selectedTabID == tab.id }

    var body: some View {
        HStack(spacing: 6) {
            FaviconView(tab: tab)
            if !isPinned {
                Text(tab.displayTitle)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                Spacer(minLength: 0)
                if isHovered || isSelected {
                    CloseTabButton { store.close(tab) }
                }
            }
        }
        .padding(.horizontal, isPinned ? 0 : 8)
        .frame(width: isPinned ? 34 : nil, height: 28)
        .frame(maxWidth: isPinned ? nil : .infinity)
        .background(background, in: RoundedRectangle(cornerRadius: 7))
        .shadow(color: .black.opacity(isSelected ? 0.12 : 0), radius: 1, y: 0.5)
        .contentShape(Rectangle())
        .onTapGesture { store.select(tab) }
        .overlay { MiddleClickCatcher { store.dismiss(tab) } }
        .onHover { isHovered = $0 }
        .contextMenu { menu }
        .help(tab.displayTitle)
    }

    private var background: AnyShapeStyle {
        if isSelected { return AnyShapeStyle(.background) }
        if isHovered { return AnyShapeStyle(.quaternary.opacity(0.7)) }
        return AnyShapeStyle(.clear)
    }

    @ViewBuilder private var menu: some View {
        Button("Reload Tab") { tab.reload() }
            .disabled(tab.isSuspended)
        TabPinMenuItems(tab: tab)
        Button("Duplicate Tab") { store.duplicate(tab) }
        Button("Copy Link") { store.copyLink(of: tab) }
            .disabled(tab.url == nil)
        // Every space has the favorites already.
        if !store.isFavorite(tab) {
            let others = store.spaces.filter { !$0.contains(tab) }
            Menu("Move to Space") {
                ForEach(others) { space in
                    Button { store.move(tab, to: space) } label: { SpaceMenuLabel(title: space.name, icon: space.icon) }
                }
            }
            .disabled(others.isEmpty)
        }
        Divider()
        Button("Close Tab") { store.close(tab) }
        Button("Close Other Tabs") { store.closeOtherTabs(keeping: tab) }
            .disabled(!store.hasOtherTabs(than: tab))
        Button("Close Tabs to the Right") { store.closeTabs(after: tab) }
            .disabled(!store.hasTabs(after: tab))
    }
}

private struct CloseTabButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .bold))
                .frame(width: 16, height: 16)
                .background(isHovered ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .foregroundStyle(.secondary)
        .onHover { isHovered = $0 }
        .help("Close Tab")
    }
}
