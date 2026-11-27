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

    static let icons = [
        "circle.fill", "person.fill", "briefcase.fill", "house.fill", "star.fill", "heart.fill",
        "book.fill", "graduationcap.fill", "hammer.fill", "paintbrush.fill", "gamecontroller.fill",
        "music.note", "film.fill", "cart.fill", "airplane", "leaf.fill", "flame.fill", "bolt.fill",
        "globe", "terminal.fill", "chart.bar.fill", "camera.fill", "moon.fill", "sun.max.fill",
    ]

    var body: some View {
        HStack(spacing: 10) {
            Button { isPickingColor = true } label: {
                Circle().fill(Color(hex: space.colorHex)).frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help("Color")
            .popover(isPresented: $isPickingColor, arrowEdge: .bottom) {
                SpaceColorPicker(
                    colorHex: Binding(get: { space.colorHex }, set: { hex in update { space.colorHex = hex } }),
                    intensity: Binding(get: { space.tintIntensity }, set: { value in update { space.tintIntensity = value } }),
                    alwaysShowsCustom: true
                )
                .padding(14)
                .frame(width: 300)
            }

            Menu {
                ForEach(Self.icons, id: \.self) { icon in
                    Button { update { space.icon = icon } } label: { Label(icon, systemImage: icon) }
                }
            } label: {
                SpaceIconView(icon: space.icon)
                    .foregroundStyle(Color(hex: space.colorHex))
                    .frame(width: 20)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Icon")

            TextField("Name", text: $space.name)
                .textFieldStyle(.plain)
                .onChange(of: space.name) { store.scheduleSave() }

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

    private func update(_ change: () -> Void) {
        change()
        store.scheduleSave()
    }
}
