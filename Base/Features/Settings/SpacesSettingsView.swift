import SwiftUI

struct SpacesSettingsView: View {
    @Environment(BrowserStore.self) private var store
    @State private var pendingDeletion: Space?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            List {
                ForEach(store.spaces) { space in
                    SpaceSettingsRow(space: space) { pendingDeletion = space }
                }
                .onMove { store.moveSpaces(from: $0, to: $1) }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            Divider()
            HStack {
                Button { store.addSpace(name: "Space \(store.spaces.count + 1)") } label: {
                    Label("Add Space", systemImage: "plus")
                }
                Spacer()
                Text("Drag to reorder. Each space uses one profile's cookies and logins.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
        }
        .confirmationDialog(
            "Delete “\(pendingDeletion?.name ?? "")”?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { space in
            Button("Delete Space", role: .destructive) { store.deleteSpace(space) }
        } message: { space in
            Text("Its \(space.allTabs.count) tab(s) will be closed. The profile and its website data are kept.")
        }
    }
}

private struct SpaceSettingsRow: View {
    @Environment(BrowserStore.self) private var store
    @Bindable var space: Space
    let onDelete: () -> Void
    @State private var isPickingColor = false
    @State private var isPickingIcon = false
    /// The name as typed: saved as it changes, but never blank (see `commitName`).
    @State private var name = ""
    @FocusState private var isNameFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Button { isPickingColor = true } label: {
                Circle().fill(Color(hex: space.colorHex)).frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help("Color")
            .popover(isPresented: $isPickingColor, arrowEdge: .bottom) {
                SpaceColorPicker(theme: Binding(get: { space.theme }, set: { theme in update { space.theme = theme } }))
                .padding(16)
                .frame(width: 320)
            }

            Button { isPickingIcon = true } label: {
                SpaceIconView(icon: space.icon)
                    .foregroundStyle(Color(hex: space.colorHex))
                    .frame(width: 20)
            }
            .buttonStyle(.plain)
            .help("Icon")
            .popover(isPresented: $isPickingIcon, arrowEdge: .bottom) {
                SpaceIconPicker(
                    icon: Binding(get: { space.icon }, set: { icon in update { space.icon = icon } }),
                    color: Color(hex: space.colorHex)
                ) { isPickingIcon = false }
                .padding(14)
                .frame(width: 320)
            }

            TextField("Name", text: $name)
                .textFieldStyle(.plain)
                .focused($isNameFocused)
                .onAppear { name = space.name }
                .onChange(of: space.name) { _, new in if new != name, !isNameFocused { name = new } }
                .onChange(of: name) { _, new in store.renameSpace(space, to: new) }
                .onChange(of: isNameFocused) { _, focused in if !focused { commitName() } }
                .onSubmit(commitName)

            Picker("Profile", selection: Binding(
                get: { space.profileID },
                set: { store.setProfile($0, for: space) }
            )) {
                ForEach(store.profiles) { Text($0.name).tag($0.id) }
            }
            .labelsHidden()
            .fixedSize()
            .help("Profile (cookies, logins, storage)")

            Button(action: onDelete) { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .disabled(store.spaces.count <= 1)
                .help("Delete Space")
        }
        .padding(.vertical, 2)
    }

    /// Left blank, the field shows the name the space kept.
    private func commitName() {
        name = space.name
    }

    private func update(_ change: () -> Void) {
        change()
        store.scheduleSave()
    }
}
