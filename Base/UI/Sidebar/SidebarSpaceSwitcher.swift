import SwiftUI

/// Bottom row of the sidebar: one icon per space plus "+" to create one.
/// Tabs dragged onto a space icon move to that space.
struct SidebarSpaceSwitcher: View {
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state
    @State private var newProfileName = ""

    var body: some View {
        @Bindable var state = state
        HStack(spacing: 2) {
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    ForEach(store.spaces) { space in
                        SpaceSwitcherIcon(space: space, isActive: space.id == store.activeSpaceID)
                    }
                }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            Spacer(minLength: 0)
            ToolbarIconButton(systemImage: "plus", help: "New Space (⇧⌘N)") {
                let space = store.addSpace(name: "Space \(store.spaces.count + 1)")
                state.editingSpaceID = space.id
            }
        }
        .frame(height: 30)
        .alert("New Profile", isPresented: isPresented($state.newProfileSpaceID)) {
            TextField("Name", text: $newProfileName)
            Button("Create") { createProfile() }
            Button("Cancel", role: .cancel) { newProfileName = "" }
        } message: {
            Text("Profiles keep cookies, logins and site data separate.")
        }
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

    private func createProfile() {
        let name = newProfileName.trimmingCharacters(in: .whitespaces)
        newProfileName = ""
        guard !name.isEmpty, let space = space(id: state.newProfileSpaceID) else { return }
        let profile = store.addProfile(name: name)
        store.setProfile(profile.id, for: space)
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
        Button { store.selectSpace(space) } label: {
            Image(systemName: space.icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isActive ? AnyShapeStyle(color) : AnyShapeStyle(.secondary))
                .frame(width: 28, height: 28)
                .background(
                    Circle().fill(isActive || isDropTargeted ? color.opacity(0.22) : .primary.opacity(isHovered ? 0.08 : 0))
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(space.name)
        .contextMenu { SpaceMenuItems(space: space) }
        .popover(isPresented: editorBinding, arrowEdge: .top) { SpaceEditor(space: space) }
        .onDrop(of: [.text], isTargeted: $isDropTargeted) { _ in
            defer { state.draggingTabID = nil }
            guard let id = state.draggingTabID,
                  let tab = store.spaces.lazy.flatMap(\.allTabs).first(where: { $0.id == id }) else { return false }
            store.move(tab, to: space)
            return true
        }
        .animation(.easeInOut(duration: 0.2), value: isActive)
    }

    private var editorBinding: Binding<Bool> {
        Binding(
            get: { state.editingSpaceID == space.id },
            set: { if !$0, state.editingSpaceID == space.id { state.editingSpaceID = nil } }
        )
    }
}
