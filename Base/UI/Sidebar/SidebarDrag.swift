import AppKit
import Observation
import SwiftUI

/// A tab or folder being dragged in the sidebar, the way Arc does it: the item lifts off and
/// follows the pointer above the sidebar, the lists open a gap where it would land, and the store
/// only changes once it is dropped. Escape, or letting go anywhere it can't land, sends it back.
///
/// The mouse is followed with a window event monitor (`SidebarDragMonitor`) rather than gestures on
/// the rows: the row that was picked up leaves its list, its space can slide away, and lazy rows
/// come and go while the list scrolls, none of which may end the drag.
@Observable
final class SidebarDrag {
    /// The coordinate space the rows report their frames in and the pointer is followed in.
    nonisolated static let coordinateSpace = "SidebarDrag"
    /// How far the pointer moves with the button down before a press becomes a drag; less is a click.
    static let threshold: CGFloat = 4
    /// How long the pointer stays on a closed folder before it opens, or on a space's icon before
    /// that space shows.
    static let holdDelay: Duration = .milliseconds(500)
    static let rowHeight: CGFloat = 34

    enum Phase: Equatable {
        case idle
        /// Held: the item follows the pointer.
        case lifted
        /// Let go: the item waits where it is while the gap opens where it lands.
        case dropping
        /// Gliding into `CGRect`, where it lands, or (nil) fading out where it is.
        case settling(CGRect?)
        /// Out of the window as a system drag, to give its address to another app; the lists close
        /// up behind it.
        case handedOff
    }

    private(set) var item: SidebarDragItem?
    private(set) var target: SidebarDropTarget?
    private(set) var phase = Phase.idle
    /// The pointer, in `coordinateSpace`.
    private(set) var pointer = CGPoint.zero
    /// Where the item was grabbed, as a fraction of its size: it stays under the pointer the same
    /// way when it changes between a row and a tile.
    private(set) var anchor = UnitPoint.center
    private(set) var rowSize = CGSize(width: 200, height: SidebarDrag.rowHeight)
    private(set) var tileSize = CGSize(width: 48, height: 42)
    /// Going into a closed folder or onto a space's icon: it shrinks away there rather than taking a row.
    private(set) var sinks = false
    /// -1 while the list scrolls up under a held item, 1 down, 0 not at all. The speed is `autoScrollSpeed`.
    private(set) var autoScrollDirection = 0

    /// Points per frame, negative going up.
    @ObservationIgnored private(set) var autoScrollSpeed: CGFloat = 0
    @ObservationIgnored weak var store: BrowserStore?
    @ObservationIgnored private var frames: [UUID: [SidebarSlot: CGRect]] = [:]
    @ObservationIgnored private var spaceIcons: [UUID: CGRect] = [:]
    @ObservationIgnored private var press: Press?
    /// The button went down on something that has since been dragged: until it comes up, the
    /// events are the drag's, even after Escape sent the item back.
    @ObservationIgnored private var isDragPress = false
    @ObservationIgnored private var origin: (space: UUID, target: SidebarDropTarget)?
    @ObservationIgnored private var lastZone: SidebarDropTarget.Zone?
    @ObservationIgnored private var holdTask: Task<Void, Never>?
    /// Closed folders that sprang open under the held item. Unless it lands in one, they close again.
    @ObservationIgnored private var openedFolders: [PinnedFolder] = []

    private struct Press {
        let item: SidebarDragItem
        let point: CGPoint
        let frame: CGRect
    }

    var isActive: Bool { item != nil }

    /// Over the favorites grid the item takes the shape of a tile, and over a space's icon too, so
    /// it covers less of the switcher.
    var showsTile: Bool {
        if case .space = target { return true }
        return target?.favoritesGap != nil
    }

    /// Rows and tiles move with a spring as the gap opens and closes; with Reduce Motion they don't move.
    static var listAnimation: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .snappy(duration: 0.25)
    }

    // MARK: Frames

    /// Where a part of a space's list is (nil: it is gone).
    func setFrame(_ frame: CGRect?, for slot: SidebarSlot, in space: UUID) {
        frames[space, default: [:]][slot] = frame
    }

    func setIconFrame(_ frame: CGRect?, for space: UUID) {
        spaceIcons[space] = frame
    }

    /// The key the favorites grid's frames are kept under: it isn't in any space's page.
    static let favoritesID = UUID()

    /// The frames of the space showing, with the favorites grid's over it, for `SidebarDropResolver`.
    /// The grid doesn't move when the space changes, so its frames hold for every space.
    private var activeFrames: [SidebarSlot: CGRect] {
        let space = store.flatMap { frames[$0.activeSpaceID] } ?? [:]
        return space.merging(frames[Self.favoritesID] ?? [:]) { _, grid in grid }
    }

    // MARK: Mouse

    /// The button went down at `point`: remembers the tab or folder under it, in case it gets
    /// dragged. Nothing else happens, so a click stays a click. Nil: a press that never drags.
    func press(at point: CGPoint?, excluding renaming: UUID?) {
        press = nil
        // A drag handed to the system, or cancelled, never saw its button come up here.
        isDragPress = false
        guard phase == .idle, let point, let store else { return }
        let space = store.activeSpace
        let frames = activeFrames
        // Over the grid, only its tiles: rows scrolled up out of sight under it still have frames.
        let inGrid = frames[.grid]?.contains(point) == true
        guard inGrid || frames[.list]?.contains(point) == true else { return }
        for (slot, frame) in frames where frame.contains(point) {
            let found: SidebarDragItem? = switch slot {
            case .tile(let id) where inGrid: store.favorites.first { $0.id == id }.map(SidebarDragItem.tab)
            case .row(let id) where !inGrid: space.pinnedItem(id: id).map(SidebarDragItem.init)
            case .tab(let id) where !inGrid: space.tabs.first { $0.id == id }.map(SidebarDragItem.tab)
            default: nil
            }
            if let found, found.id != renaming {
                press = Press(item: found, point: point, frame: frame)
                return
            }
        }
    }

    /// The pointer moved with the button down. True once that is a drag, which then has the events.
    func dragged(to point: CGPoint) -> Bool {
        if phase == .lifted {
            move(to: point)
            return true
        }
        guard phase == .idle, let press, hypot(point.x - press.point.x, point.y - press.point.y) >= Self.threshold else { return isDragPress }
        lift(press, at: point)
        return isDragPress
    }

    /// The button came up. True when that ended a drag, not a click.
    func released() -> Bool {
        press = nil
        let wasDragPress = isDragPress
        isDragPress = false
        guard phase == .lifted, let item, let store else { return wasDragPress }
        if let target, isOrigin(target) {
            settle(on: target, committing: false)
        } else if let target, store.canDrop(item, on: target) {
            settle(on: target, committing: true)
        } else {
            settleBack()
        }
        return true
    }

    /// Where it was picked up: the favorites are the same in every space, the lists are not.
    private func isOrigin(_ target: SidebarDropTarget) -> Bool {
        guard let origin, target == origin.target else { return false }
        return target.favoritesGap != nil || store?.activeSpaceID == origin.space
    }

    /// Escape, or the window going away from under the drag: back to where it came from.
    @discardableResult
    func cancel() -> Bool {
        press = nil
        isDragPress = false
        guard phase == .lifted else { return false }
        settleBack()
        return true
    }

    // MARK: Lifting and moving

    private func lift(_ press: Press, at point: CGPoint) {
        self.press = nil
        guard let store, let origin = store.dropOrigin(of: press.item) else { return }
        self.origin = (origin.space.id, origin.target)
        isDragPress = true
        let frames = activeFrames
        anchor = UnitPoint(x: (press.point.x - press.frame.minX) / max(press.frame.width, 1),
                           y: (press.point.y - press.frame.minY) / max(press.frame.height, 1))
        let tile = origin.target.favoritesGap != nil ? press.frame : frames.first { if case .tile = $0.key { true } else { false } }?.value
        tileSize = tile?.size ?? CGSize(width: 48, height: 42)
        // Rows fill the list, less its margins.
        rowSize = CGSize(width: frames[.list].map { $0.width - 16 } ?? press.frame.width, height: Self.rowHeight)
        pointer = point
        lastZone = origin.target.zone
        openedFolders = []
        // Animated, so a folder's rows fold away; the row itself turns into the gap under its copy.
        withAnimation(Self.listAnimation) {
            item = press.item
            target = origin.target
            sinks = false
            phase = .lifted
        }
        move(to: point)
    }

    private func move(to point: CGPoint) {
        pointer = point
        updateAutoScroll()
        resolve()
    }

    /// Works the target out again: the pointer moved, or the list moved under it.
    func resolve() {
        guard phase == .lifted, let item, let store else { return }
        let space = store.activeSpace
        let resolver = SidebarDropResolver(item: item, space: space, favorites: store.favorites, frames: activeFrames, spaceIcons: spaceIcons)
        let next = resolver.target(at: pointer, current: target)
        guard next != target else { return }
        if let zone = next?.zone, zone != lastZone {
            lastZone = zone
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        withAnimation(Self.listAnimation) { target = next }
        hold(over: next)
    }

    /// Held on a closed folder, it opens; held on another space's icon, that space shows.
    private func hold(over target: SidebarDropTarget?) {
        holdTask?.cancel()
        holdTask = nil
        guard let store else { return }
        let action: (() -> Void)?
        switch target {
        case .folder(let id):
            guard let folder = store.activeSpace.folder(id: id), folder.isCollapsed else { return }
            action = { [weak self] in
                withAnimation(Self.listAnimation) { folder.isCollapsed = false }
                self?.openedFolders.append(folder)
            }
        case .space(let id):
            guard id != store.activeSpaceID, let space = store.spaces.first(where: { $0.id == id }) else { return }
            action = { store.selectSpace(space) }
        default:
            action = nil
        }
        guard let action else { return }
        holdTask = Task { [weak self] in
            try? await Task.sleep(for: Self.holdDelay)
            guard !Task.isCancelled, let self, self.phase == .lifted, self.target == target else { return }
            action()
            self.resolve()
        }
    }

    private func updateAutoScroll() {
        var speed: CGFloat = 0
        let edge: CGFloat = 36
        let fastest: CGFloat = 14
        let frames = activeFrames
        if phase == .lifted, let list = frames[.list], pointer.x >= list.minX, pointer.x <= list.maxX {
            // Above the list too (over the address field), but not below it, where the space icons
            // are, nor over the favorites, which are a place to drop of their own.
            let overGrid = frames[.grid]?.contains(pointer) == true
            if pointer.y < list.minY + edge, pointer.y > list.minY - edge * 2, !overGrid {
                speed = -min(1, (list.minY + edge - pointer.y) / edge) * fastest
            } else if pointer.y > list.maxY - edge, pointer.y <= list.maxY {
                speed = (pointer.y - (list.maxY - edge)) / edge * fastest
            }
        }
        autoScrollSpeed = speed
        let direction = speed < 0 ? -1 : speed > 0 ? 1 : 0
        if direction != autoScrollDirection { autoScrollDirection = direction }
    }

    // MARK: Landing

    /// Back where it came from, in the space it came from.
    private func settleBack() {
        guard let origin, let store else { return }
        if store.activeSpaceID != origin.space, let space = store.spaces.first(where: { $0.id == origin.space }) {
            store.selectSpace(space)
        }
        settle(on: origin.target, committing: false)
    }

    /// Opens the gap where the item lands, glides the item into it, then drops it there for real.
    private func settle(on landing: SidebarDropTarget, committing: Bool) {
        holdTask?.cancel()
        holdTask = nil
        autoScrollSpeed = 0
        autoScrollDirection = 0
        let didMove = landing != target
        // Folders that sprang open close again, except those it lands in.
        let keptOpen = committing ? openFolders(for: landing) : []
        let closing = openedFolders.filter { !keptOpen.contains($0.id) }
        // Landing in the pinned list while it is folded away under the space's name, the list opens
        // around it (it would anyway as it lands, see `BrowserStore.drop`).
        let folded = committing && landing.isPinned ? store?.activeSpace : nil
        let unfolds = folded?.isPinnedListCollapsed == true
        withAnimation(Self.listAnimation) {
            target = landing
            phase = .dropping
            closing.forEach { $0.isCollapsed = true }
            if unfolds { folded?.isPinnedListCollapsed = false }
        }
        Task { [weak self] in
            // The gap's frame is known once the lists have been laid out with it in its new place.
            if didMove || !closing.isEmpty || unfolds { try? await Task.sleep(for: .milliseconds(40)) }
            self?.glide(into: landing, committing: committing)
        }
    }

    private func glide(into landing: SidebarDropTarget, committing: Bool) {
        guard phase == .dropping else { return }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let frame = landingFrame(for: landing)
        sinks = isSinking(into: landing)
        let animation: Animation = reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.78)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            phase = .settling(reduceMotion ? nil : frame)
        } completion: { [weak self] in
            self?.finish(on: landing, committing: committing)
        }
    }

    /// The gap it drops into, or the closed folder or space icon it goes into.
    private func landingFrame(for landing: SidebarDropTarget) -> CGRect? {
        let frames = activeFrames
        switch landing {
        case .favorites: return frames[.tileGap]
        case .pinned, .folder: return isSinking(into: landing) ? landing.folderID.flatMap { frames[.row($0)] } : frames[.rowGap]
        case .regular: return frames[.tabGap]
        case .space(let id): return spaceIcons[id]
        }
    }

    private func isSinking(into landing: SidebarDropTarget) -> Bool {
        switch landing {
        case .space: true
        case .folder(let id): store?.activeSpace.folder(id: id)?.isCollapsed ?? true
        default: false
        }
    }

    /// The real row takes the place of its copy, in the same frame: nothing moves.
    private func finish(on landing: SidebarDropTarget, committing: Bool) {
        guard phase != .idle else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if committing, let item, let store { store.drop(item, on: landing, in: store.activeSpace) }
            item = nil
            target = nil
            sinks = false
            phase = .idle
        }
        origin = nil
        openedFolders = []
    }

    /// The folders that hold where it lands, which stay open.
    private func openFolders(for landing: SidebarDropTarget) -> Set<UUID> {
        guard let space = store?.activeSpace else { return [] }
        var folder = landing.folderID.flatMap(space.folder(id:))
        var ids = Set<UUID>()
        while let current = folder {
            ids.insert(current.id)
            folder = space.location(of: current.id)?.parent
        }
        return ids
    }

    // MARK: Out of the window

    /// What goes on as a system drag once the pointer leaves the window.
    struct Lent {
        let item: SidebarDragItem
        /// Where its copy is, so the system's drag image takes over in place.
        let frame: CGRect
        let isTile: Bool
        let isSelected: Bool
    }

    /// The pointer left the window: a system drag carries on with the item's address, as rows have
    /// always given other apps. The item itself goes back to its place.
    func handOff() -> Lent? {
        guard phase == .lifted, let item, let origin, let store else { return nil }
        let isTile = showsTile
        let size = isTile ? tileSize : rowSize
        let frame = CGRect(x: pointer.x - anchor.x * size.width, y: pointer.y - anchor.y * size.height, width: size.width, height: size.height)
        let isSelected = store.activeSpace.selectedTabID == item.id
        holdTask?.cancel()
        autoScrollSpeed = 0
        autoScrollDirection = 0
        if store.activeSpaceID != origin.space, let space = store.spaces.first(where: { $0.id == origin.space }) {
            store.selectSpace(space)
        }
        withAnimation(Self.listAnimation) {
            target = origin.target
            phase = .handedOff
            openedFolders.forEach { $0.isCollapsed = true }
        }
        return Lent(item: item, frame: frame, isTile: isTile, isSelected: isSelected)
    }

    /// The system drag is over, wherever it went: the item was only ever lent out.
    func handOffEnded() {
        isDragPress = false
        guard phase == .handedOff, let origin else { return }
        finish(on: origin.target, committing: false)
    }
}

extension SidebarDropTarget {
    fileprivate var isPinned: Bool {
        switch self {
        case .pinned, .folder: true
        default: false
        }
    }

    /// The folder it goes into, or is in.
    fileprivate var folderID: UUID? {
        switch self {
        case .folder(let id): id
        case .pinned(let parent, _): parent
        default: nil
        }
    }
}

// MARK: Following the mouse

/// Watches the window's mouse events for `SidebarDrag`. A press only becomes a drag once the
/// pointer has moved a few points; until then every event goes on as usual, so clicks, double-clicks
/// and menus work as before. From then on the drag has the events, and the button coming up is
/// moved out of reach of the row's click handler. Past the window's edge, the drag becomes a system
/// one, so a tab can still be dropped into another app.
struct SidebarDragMonitor: NSViewRepresentable {
    let state: SidebarState
    let store: BrowserStore

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.state = state
        state.drag.store = store
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class MonitorView: NSView, NSDraggingSource {
        var state: SidebarState?
        private var monitor: Any?
        private var resignObserver: (any NSObjectProtocol)?

        private var drag: SidebarDrag? { state?.drag }

        // Matches SwiftUI's coordinates: y grows downwards.
        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard let window else { return }
            let events: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown, .cursorUpdate]
            monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                self?.handle(event) ?? event
            }
            // Switching apps with the button held, say: the item goes back.
            resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if self?.drag?.cancel() == true { self?.restoreCursor() }
                }
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            monitor = nil
            resignObserver = nil
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let drag, let window, event.window === window else { return event }
            let point = convert(event.locationInWindow, from: nil)
            switch event.type {
            case .leftMouseDown:
                // A control-click is a right-click (the menu); a double-click renames.
                let isPlain = !event.modifierFlags.contains(.control) && event.clickCount == 1
                drag.press(at: isPlain ? point : nil, excluding: state?.renamingFolderID)
                return event
            case .leftMouseDragged:
                if drag.phase == .lifted, let content = window.contentView, !content.bounds.contains(content.convert(event.locationInWindow, from: nil)) {
                    handOff(event)
                    return nil
                }
                guard drag.dragged(to: point) else { return event }
                // The closed hand for the whole drag, wherever the pointer is in the window. Set on
                // every move: nothing under the pointer gets to set its own while the button is down.
                if drag.phase == .lifted { NSCursor.closedHand.set() }
                return nil
            case .leftMouseUp:
                guard drag.released() else { return event }
                restoreCursor()
                return Self.outOfReach(event)
            case .keyDown where event.keyCode == 53: // Escape
                guard drag.cancel() else { return event }
                restoreCursor()
                return nil
            case .cursorUpdate where drag.phase == .lifted:
                // A view the pointer comes into (the page, a space's icon) would put up its own.
                NSCursor.closedHand.set()
                return nil
            default:
                return event
            }
        }

        /// Dropped or sent back: the pointer is the arrow again, and what is under it puts up its own
        /// (the pointing hand of a row) as it next moves.
        private func restoreCursor() {
            NSCursor.arrow.set()
            if let content = window?.contentView { window?.invalidateCursorRects(for: content) }
        }

        /// The button coming up, somewhere no view is: the row the drag started on sees its press
        /// end without it being a click.
        private static func outOfReach(_ event: NSEvent) -> NSEvent {
            NSEvent.mouseEvent(
                with: .leftMouseUp, location: NSPoint(x: -100_000, y: -100_000), modifierFlags: event.modifierFlags,
                timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: event.pressure
            ) ?? event
        }

        private func handOff(_ event: NSEvent) {
            guard let drag, let lent = drag.handOff() else { return }
            let preview = SidebarDragPreview(item: lent.item, isTile: lent.isTile, isSelected: lent.isSelected)
                .frame(width: lent.frame.width, height: lent.frame.height)
                .environment(\.colorScheme, effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light)
            let renderer = ImageRenderer(content: preview)
            renderer.scale = window?.backingScaleFactor ?? 2
            let item = NSDraggingItem(pasteboardWriter: lent.item.label as NSString)
            item.setDraggingFrame(lent.frame, contents: renderer.nsImage)
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            .copy
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            drag?.handOffEnded()
        }
    }
}
