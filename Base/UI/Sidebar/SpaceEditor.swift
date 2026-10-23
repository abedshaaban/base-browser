import SwiftUI

/// Popover for editing a space: name, icon, color and profile.
struct SpaceEditor: View {
    let space: Space
    @Environment(BrowserStore.self) private var store

    static let icons = [
        "circle.fill", "person.fill", "briefcase.fill", "house.fill", "star.fill", "heart.fill",
        "bolt.fill", "flame.fill", "leaf.fill", "moon.fill", "sun.max.fill", "cloud.fill",
        "book.fill", "graduationcap.fill", "hammer.fill", "paintbrush.fill", "gamecontroller.fill", "music.note",
        "film.fill", "cart.fill", "airplane", "globe", "terminal.fill", "chevron.left.forwardslash.chevron.right",
    ]

    private let iconColumns = Array(repeating: GridItem(.fixed(28), spacing: 4), count: 6)

    var body: some View {
        let color = Color(hex: space.colorHex)
        VStack(alignment: .leading, spacing: 12) {
            TextField("Space name", text: nameBinding)
                .textFieldStyle(.roundedBorder)

            section("Icon") {
                LazyVGrid(columns: iconColumns, alignment: .leading, spacing: 4) {
                    ForEach(Self.icons, id: \.self) { icon in
                        Button { store.updateSpace(space) { $0.icon = icon } } label: {
                            Image(systemName: icon)
                                .font(.system(size: 12))
                                .foregroundStyle(space.icon == icon ? AnyShapeStyle(color) : AnyShapeStyle(.secondary))
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(space.icon == icon ? color.opacity(0.22) : .clear))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            section("Color") {
                HStack(spacing: 6) {
                    ForEach(SpacePalette.colors, id: \.self) { hex in
                        Button { store.updateSpace(space) { $0.colorHex = hex } } label: {
                            Circle()
                                .fill(Color(hex: hex))
                                .frame(width: 18, height: 18)
                                .padding(2)
                                .overlay(Circle().strokeBorder(.primary.opacity(space.colorHex == hex ? 0.6 : 0), lineWidth: 1.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            section("Profile") {
                Picker("Profile", selection: profileBinding) {
                    ForEach(store.profiles) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
            }
        }
        .padding(14)
        .frame(width: 210)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }

    private var nameBinding: Binding<String> {
        Binding(get: { space.name }, set: { name in store.updateSpace(space) { $0.name = name } })
    }

    private var profileBinding: Binding<UUID> {
        Binding(get: { space.profileID }, set: { store.setProfile($0, for: space) })
    }
}

/// Context menu items for a space (switcher icon or the space's tab list).
struct SpaceMenuItems: View {
    let space: Space
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state

    var body: some View {
        Button("Rename…") { edit() }
        Button("Change Icon…") { edit() }
        Menu("Change Color") {
            ForEach(Array(SpacePalette.colors.enumerated()), id: \.offset) { index, hex in
                Toggle(SpacePalette.name(at: index), isOn: Binding(
                    get: { space.colorHex == hex },
                    set: { _ in store.updateSpace(space) { $0.colorHex = hex } }
                ))
            }
        }
        Menu("Profile") {
            ForEach(store.profiles) { profile in
                Toggle(profile.name, isOn: Binding(
                    get: { space.profileID == profile.id },
                    set: { _ in store.setProfile(profile.id, for: space) }
                ))
            }
            Divider()
            Button("New Profile…") { state.newProfileSpaceID = space.id }
        }
        Divider()
        Button("Delete Space…", role: .destructive) {
            if space.allTabs.isEmpty { store.deleteSpace(space) } else { state.deletingSpaceID = space.id }
        }
        .disabled(store.spaces.count < 2)
    }

    private func edit() {
        store.selectSpace(space)
        state.editingSpaceID = space.id
    }
}

private extension SpacePalette {
    static let names = ["Violet", "Coral", "Teal", "Amber", "Blue", "Pink", "Green", "Slate"]

    static func name(at index: Int) -> String {
        names.indices.contains(index) ? names[index] : "Color \(index + 1)"
    }
}
