import AppKit
import SwiftUI

// The views of a sidebar drag (see `SidebarDrag`): the copy that follows the pointer, the gap it
// drops into, the frames the rows report, and the scroll view that scrolls under a held item.

/// The held item, drawn above the sidebar and the page (it is clipped by neither), where the
/// pointer is. Never in the way of a click.
struct SidebarDragOverlay: View {
    @Environment(SidebarState.self) private var state

    var body: some View {
        let drag = state.drag
        if let item = drag.item, drag.phase != .handedOff {
            FloatingSidebarItem(drag: drag, item: item)
                .id(item.id)
                .transition(.identity)
                .allowsHitTesting(false)
        }
    }
}

private struct FloatingSidebarItem: View {
    let drag: SidebarDrag
    let item: SidebarDragItem
    @Environment(BrowserStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Off at first, so the item visibly lifts off its row.
    @State private var isRaised = false

    var body: some View {
        let isTile = drag.showsTile
        let size = isTile ? drag.tileSize : drag.rowSize
        let landing: CGRect? = if case .settling(let frame) = drag.phase { frame } else { nil }
        let isSettling = if case .settling = drag.phase { true } else { false }
        // Into a gap it takes the gap's frame; into a folder or a space it shrinks away over it.
        let shown = landing.map { drag.sinks ? size : $0.size } ?? size
        let shift = landing.map { landing in
            CGSize(width: landing.midX - (drag.pointer.x + (0.5 - drag.anchor.x) * shown.width),
                   height: landing.midY - (drag.pointer.y + (0.5 - drag.anchor.y) * shown.height))
        } ?? .zero
        let isFading = isSettling && (landing == nil || drag.sinks)
        // See-through over a space's icon, which lights up under it.
        let isOverSpace = if case .space = drag.target { !isSettling } else { false }
        let scale: CGFloat = if isFading, drag.sinks { 0.4 } else if isRaised, !isSettling, !reduceMotion { 1.04 } else { 1 }
        SidebarDragPreview(
            item: item, isTile: isTile, depth: depth, isSelected: store.activeSpace.selectedTabID == item.id,
            isRaised: isRaised && !isSettling
        )
        .scaleEffect(scale)
        .opacity(isFading ? 0 : isOverSpace ? 0.7 : 1)
        .modifier(FloatingPlacement(size: shown, shift: shift, pointer: drag.pointer, anchor: drag.anchor))
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: isTile)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: depth)
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.7)) { isRaised = true }
        }
    }

    /// How deep in the pinned list's folders it would land, so its icon lines up with the rows there.
    private var depth: Int {
        let space = store.activeSpace
        switch drag.target {
        case .pinned(let parent, _): return space.depth(of: parent.flatMap(space.folder(id:)))
        case .folder(let id): return space.depth(of: space.folder(id: id))
        default: return 0
        }
    }
}

/// Places the copy by the pointer: the pointer stays on the spot it grabbed while the size springs
/// between a row and a tile (`size` animates, `pointer` never does), and `shift` carries it from the
/// pointer into where it lands.
private struct FloatingPlacement: ViewModifier, @preconcurrency Animatable {
    var size: CGSize
    var shift: CGSize
    let pointer: CGPoint
    let anchor: UnitPoint

    var animatableData: AnimatablePair<CGSize.AnimatableData, CGSize.AnimatableData> {
        get { AnimatablePair(size.animatableData, shift.animatableData) }
        set {
            size.animatableData = newValue.first
            shift.animatableData = newValue.second
        }
    }

    func body(content: Content) -> some View {
        content
            .frame(width: size.width, height: size.height)
            .position(x: pointer.x + (0.5 - anchor.x) * size.width + shift.width,
                      y: pointer.y + (0.5 - anchor.y) * size.height + shift.height)
    }
}

/// What a held tab or folder looks like: its row lifted off the sidebar on a card, or over the
/// favorites, its tile. Also the image a system drag carries out of the window.
struct SidebarDragPreview: View {
    let item: SidebarDragItem
    let isTile: Bool
    var depth = 0
    var isSelected = false
    var isRaised = true
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isTile ? 10 : 8)
        let indent = 10 + CGFloat(depth) * sidebarIndentStep
        ZStack(alignment: .leading) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(isRaised || isSelected ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.leading, indent + 24)
                .padding(.trailing, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(isTile ? 0 : 1)
            icon
                .scaleEffect(isTile ? 1.15 : 1)
                .padding(.leading, isTile ? 0 : indent)
                .frame(maxWidth: .infinity, alignment: isTile ? .center : .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // Where it lands it looks like the row or tile that takes its place.
            if isSelected {
                TabHighlight(isSelected: true, isHovered: false, cornerRadius: isTile ? 10 : 8)
            } else if isTile {
                shape.fill(.primary.opacity(0.05))
            }
            shape
                .fill(colorScheme == .dark ? Color(white: 0.25) : .white)
                .overlay(shape.strokeBorder(.primary.opacity(0.08)))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.18), radius: 10, y: 4)
                .opacity(isRaised ? 1 : 0)
        }
    }

    @ViewBuilder private var icon: some View {
        switch item {
        case .tab(let tab):
            FaviconView(tab: tab)
        case .folder(let folder):
            Image(systemName: folder.isCollapsed ? "folder.fill" : "folder")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 16, height: 16)
                .foregroundStyle(.secondary)
        }
    }

    private var title: String {
        switch item {
        case .tab(let tab): tab.displayTitle
        case .folder(let folder): folder.name
        }
    }
}

/// The empty place where a held item would drop, a row's or a tile's size.
struct SidebarDropGap: View {
    var height = SidebarDrag.rowHeight

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: height)
    }
}

// MARK: Frames

extension View {
    /// Reports where this part of a space's list is, for working out what a held item is over.
    func sidebarDragSlot(_ slot: SidebarSlot, in space: Space) -> some View {
        modifier(SidebarSlotFrame(slot: slot, spaceID: space.id))
    }

    /// Reports where a part of the favorites grid is. It is the same in every space, and stays put
    /// as they change, so its frames are kept apart from any space's.
    func sidebarDragFavoritesSlot(_ slot: SidebarSlot) -> some View {
        modifier(SidebarSlotFrame(slot: slot, spaceID: SidebarDrag.favoritesID))
    }

    /// Reports where a space's icon in the switcher is.
    func sidebarDragSpaceIcon(_ space: Space) -> some View {
        modifier(SidebarSlotFrame(slot: nil, spaceID: space.id))
    }
}

/// Frames are kept out of SwiftUI's sight (see `SidebarDrag.setFrame`): they change on every
/// scroll, and nothing needs to redraw for it.
private struct SidebarSlotFrame: ViewModifier {
    /// Nil: the space's icon.
    let slot: SidebarSlot?
    let spaceID: UUID
    @Environment(SidebarState.self) private var state

    func body(content: Content) -> some View {
        content
            // A view that comes in where another just left (a row taking the place of the gap it
            // was dropped into) has no geometry change to report, so it reports as it appears too.
            .background {
                GeometryReader { proxy in
                    Color.clear.onAppear { report(proxy.frame(in: .named(SidebarDrag.coordinateSpace))) }
                }
            }
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(SidebarDrag.coordinateSpace))
            } action: { frame in
                report(frame)
            }
            .onDisappear { report(nil) }
    }

    private func report(_ frame: CGRect?) {
        if let slot {
            state.drag.setFrame(frame, for: slot, in: spaceID)
        } else {
            state.drag.setIconFrame(frame, for: spaceID)
        }
    }
}

// MARK: Scrolling

/// A space's scroll view, which scrolls by itself while an item is held near its top or bottom edge.
struct SidebarDragScrollView<Content: View>: View {
    let space: Space
    @ViewBuilder let content: Content
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state
    @State private var position = ScrollPosition(edge: .top)
    /// Kept out of SwiftUI's sight: it changes on every scroll, and only the loop below reads it.
    @State private var geometry = GeometryBox()

    private final class GeometryBox {
        var offset: CGFloat = 0
        var largest: CGFloat = 0
    }

    var body: some View {
        let direction = space.id == store.activeSpaceID ? state.drag.autoScrollDirection : 0
        ScrollView(.vertical) { content }
            .scrollPosition($position)
            .onScrollGeometryChange(for: [CGFloat].self) { geometry in
                [geometry.contentOffset.y, geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height]
            } action: { _, values in
                geometry.offset = values[0]
                geometry.largest = max(0, values[1])
            }
            .task(id: direction) { await autoScroll(direction) }
    }

    private func autoScroll(_ direction: Int) async {
        guard direction != 0 else { return }
        while !Task.isCancelled {
            let offset = min(max(geometry.offset + state.drag.autoScrollSpeed, 0), geometry.largest)
            if offset != geometry.offset { position.scrollTo(y: offset) }
            try? await Task.sleep(for: .milliseconds(16))
            // The rows moved under the pointer.
            state.drag.resolve()
        }
    }
}
