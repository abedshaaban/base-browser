import SwiftUI

/// Bottom row of the sidebar: one icon per space plus "+" to create one.
/// Clicking the active space opens its editor; tabs dragged onto a space icon move to that space.
struct SidebarSpaceSwitcher: View {
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state

    var body: some View {
        @Bindable var state = state
        HStack(spacing: 4) {
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(store.spaces) { space in
                        SpaceSwitcherIcon(space: space, isActive: space.id == store.activeSpaceID)
                    }
                }
                .padding(.horizontal, 2)
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            Spacer(minLength: 0)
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
    @State private var isHovered = false
    @State private var isDropTargeted = false

    var body: some View {
        let color = Color(hex: space.colorHex)
        Button {
            if isActive { store.presentSpaceEditor(.edit(space.id)) } else { store.selectSpace(space) }
        } label: {
            Image(systemName: space.icon)
                .font(.system(size: isActive ? 11 : 12, weight: .semibold))
                .foregroundStyle(isActive ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                .frame(width: 26, height: 26)
                .background {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(isActive ? AnyShapeStyle(color.gradient) : AnyShapeStyle(.primary.opacity(isHovered || isDropTargeted ? 0.08 : 0)))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(color.opacity(isDropTargeted ? 0.8 : 0), lineWidth: 1.5)
                }
                .scaleEffect(isHovered && !isActive ? 1.06 : 1)
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(isActive ? "\(space.name) — click to edit" : space.name)
        .contextMenu { SpaceMenuItems(space: space) }
        .onDrop(of: [.text], isTargeted: $isDropTargeted) { _ in
            defer { state.draggingTabID = nil }
            guard let id = state.draggingTabID,
                  let tab = store.spaces.lazy.flatMap(\.allTabs).first(where: { $0.id == id }) else { return false }
            store.move(tab, to: space)
            return true
        }
        .animation(.snappy(duration: 0.2), value: isActive)
        .animation(.snappy(duration: 0.15), value: isHovered)
    }
}
