import SwiftUI

/// Bottom row of the sidebar: one icon per space, centred in the sidebar as in Arc, and "+" at the
/// end to create one. When there are more spaces than fit, the icons scroll sideways. Clicking the
/// active space opens its editor; tabs dragged onto a space icon move to that space, and held there,
/// the space opens (see `SidebarDrag`).
struct SidebarSpaceSwitcher: View {
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state

    var body: some View {
        @Bindable var state = state
        HStack(spacing: 4) {
            // As wide as "+", so the icons are centred in the sidebar rather than in what "+" leaves.
            Color.clear.frame(width: Self.buttonWidth)
            GeometryReader { area in
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(store.spaces) { space in
                            SpaceSwitcherIcon(space: space, isActive: space.id == store.activeSpaceID)
                        }
                    }
                    .padding(.horizontal, 2)
                    // At least as wide as the row, so a few icons sit in its middle.
                    .frame(minWidth: area.size.width, minHeight: area.size.height)
                }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
            }
            ToolbarIconButton(systemImage: "plus", help: ShortcutMap.current.hint("New Space", .newSpace)) {
                store.presentSpaceEditor(.create)
            }
        }
        .frame(height: 32)
        .confirmationDialog(deletionTitle, isPresented: isPresented($state.deletingSpaceID)) {
            Button("Delete Space", role: .destructive) {
                if let space = space(id: state.deletingSpaceID) { store.deleteSpace(space) }
            }
        } message: {
            Text("Its tabs will be closed.")
        }
    }

    /// The width of `ToolbarIconButton`.
    private static let buttonWidth = 28.0

    private var deletionTitle: String {
        "Delete “\(space(id: state.deletingSpaceID)?.name ?? "Space")”?"
    }

    private func space(id: UUID?) -> Space? {
        store.spaces.first { $0.id == id }
    }

    private func isPresented(_ id: Binding<UUID?>) -> Binding<Bool> {
        Binding(get: { id.wrappedValue != nil }, set: { if !$0 { id.wrappedValue = nil } })
    }
}

private struct SpaceSwitcherIcon: View {
    let space: Space
    let isActive: Bool
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state
    @Environment(\.sidebarLook) private var look
    @State private var isHovered = false

    var body: some View {
        let color = Color(hex: space.colorHex)
        // On a sidebar its own color covers, the active space is marked as a selected tab is.
        let showsAccent = look.showsAccent(space.colorHex)
        let activeFill = showsAccent ? AnyShapeStyle(color.gradient) : AnyShapeStyle(.primary.opacity(0.2))
        let activeIcon = showsAccent ? AnyShapeStyle(Color.onSpaceColor(space.colorHex)) : AnyShapeStyle(.primary)
        let isDropTargeted = state.drag.target == .space(space.id)
        // Under a held tab only the space it would go to lights up.
        let showsHover = isHovered && !state.drag.isActive
        Button {
            if isActive { store.presentSpaceEditor(.edit(space.id)) } else { store.selectSpace(space) }
        } label: {
            SpaceIconView(icon: space.icon)
                .font(.system(size: isActive ? 11 : 12, weight: .semibold))
                .foregroundStyle(isActive ? activeIcon : AnyShapeStyle(.secondary))
                .frame(width: 26, height: 26)
                .background {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(isActive ? activeFill : AnyShapeStyle(.primary.opacity(showsHover || isDropTargeted ? 0.08 : 0)))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder((showsAccent ? color : .primary).opacity(isDropTargeted ? 0.8 : 0), lineWidth: 1.5)
                }
                .scaleEffect(isDropTargeted ? 1.12 : showsHover && !isActive ? 1.06 : 1)
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { isHovered = $0 }
        .help(isActive ? "\(space.name) — click to edit" : space.name)
        .accessibilityLabel(space.name)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityHint(isActive ? "Edits the space" : "Switches to the space")
        .contextMenu { SpaceMenuItems(space: space).systemAppearance() }
        .sidebarDragSpaceIcon(space)
        .animation(.snappy(duration: 0.2), value: isActive)
        .animation(.snappy(duration: 0.15), value: isDropTargeted)
        .animation(.snappy(duration: 0.15), value: showsHover)
    }
}
