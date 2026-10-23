import SwiftUI

enum SpaceEditorRequest: Hashable {
    case create
    case edit(UUID)
}

extension BrowserStore {
    func presentSpaceEditor(_ request: SpaceEditorRequest) {
        withAnimation(.spaceEditor) { spaceEditor = request }
    }

    func dismissSpaceEditor() {
        withAnimation(.spaceEditor) { spaceEditor = nil }
    }
}

extension Animation {
    static let spaceEditor = Animation.spring(response: 0.32, dampingFraction: 0.86)
}

/// Window-level overlay hosting the space pop-up with a dimmed backdrop.
struct SpaceEditorOverlay: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        ZStack {
            if let request = store.spaceEditor {
                Color.black.opacity(0.22)
                    .ignoresSafeArea()
                    .onTapGesture { store.dismissSpaceEditor() }
                    .transition(.opacity)
                SpaceEditorCard(request: request, store: store)
                    .id(request)
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
            }
        }
    }
}

/// The values being edited; applied to the store only on Create / Done.
private struct SpaceDraft {
    var name: String
    var icon: String
    var colorHex: String
    var profileID: UUID
}

private struct SpaceEditorCard: View {
    let request: SpaceEditorRequest
    let store: BrowserStore

    @State private var draft: SpaceDraft
    @State private var isAddingProfile = false
    @State private var newProfileName = ""
    @State private var isConfirmingDelete = false
    @FocusState private var focusedField: Field?

    private enum Field { case name, profile }

    static let icons = [
        "circle.fill", "house.fill", "briefcase.fill", "star.fill", "heart.fill", "bolt.fill",
        "flame.fill", "leaf.fill", "moon.fill", "sun.max.fill", "cloud.fill", "book.fill",
        "graduationcap.fill", "hammer.fill", "paintbrush.fill", "gamecontroller.fill", "music.note", "film.fill",
        "cart.fill", "airplane", "globe", "terminal.fill", "chevron.left.forwardslash.chevron.right", "person.fill",
    ]

    init(request: SpaceEditorRequest, store: BrowserStore) {
        self.request = request
        self.store = store
        if case .edit(let id) = request, let space = store.spaces.first(where: { $0.id == id }) {
            _draft = State(initialValue: SpaceDraft(name: space.name, icon: space.icon, colorHex: space.colorHex, profileID: space.profileID))
        } else {
            let usedIcons = Set(store.spaces.map(\.icon))
            _draft = State(initialValue: SpaceDraft(
                name: "",
                icon: Self.icons.first { !usedIcons.contains($0) } ?? "circle.fill",
                colorHex: SpacePalette.colors[store.spaces.count % SpacePalette.colors.count],
                profileID: store.activeSpace.profileID
            ))
        }
    }

    private var isCreating: Bool { request == .create }
    private var color: Color { Color(hex: draft.colorHex) }
    private var placeholderName: String { "Space \(store.spaces.count + 1)" }

    var body: some View {
        VStack(spacing: 20) {
            header
            section("Color") { colorRow }
            section("Icon") { iconGrid }
            section("Profile") { profileRow }
            footer
        }
        .padding(24)
        .frame(width: 380)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
        .onAppear { focusedField = .name }
        .onExitCommand { store.dismissSpaceEditor() }
        .confirmationDialog("Delete “\(draft.name)”?", isPresented: $isConfirmingDelete) {
            Button("Delete Space", role: .destructive, action: delete)
        } message: {
            Text("Its tabs will be closed.")
        }
    }

    // MARK: Sections

    private var header: some View {
        VStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 18)
                .fill(LinearGradient(colors: [color, color.opacity(0.75)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 64, height: 64)
                .overlay {
                    Image(systemName: draft.icon)
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                        .contentTransition(.symbolEffect(.replace))
                }
                .shadow(color: color.opacity(0.45), radius: 10, y: 4)
                .animation(.snappy, value: draft.colorHex)

            TextField(placeholderName, text: $draft.name)
                .textFieldStyle(.plain)
                .font(.system(size: 20, weight: .semibold))
                .multilineTextAlignment(.center)
                .focused($focusedField, equals: .name)
                .onSubmit(commit)
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var colorRow: some View {
        HStack(spacing: 0) {
            ForEach(SpacePalette.colors, id: \.self) { hex in
                let isSelected = draft.colorHex == hex
                Button { draft.colorHex = hex } label: {
                    Circle()
                        .fill(Color(hex: hex))
                        .frame(width: 24, height: 24)
                        .overlay {
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .heavy))
                                    .foregroundStyle(.white)
                            }
                        }
                        .padding(3)
                        .overlay(Circle().strokeBorder(Color(hex: hex).opacity(isSelected ? 0.6 : 0), lineWidth: 2))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
            }
        }
        .animation(.snappy(duration: 0.2), value: draft.colorHex)
    }

    private var iconGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 8), spacing: 6) {
            ForEach(Self.icons, id: \.self) { icon in
                IconCell(icon: icon, isSelected: draft.icon == icon, color: color) { draft.icon = icon }
            }
        }
    }

    @ViewBuilder
    private var profileRow: some View {
        if isAddingProfile {
            HStack(spacing: 8) {
                TextField("Profile name", text: $newProfileName)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .profile)
                    .onSubmit(addProfile)
                Button("Add", action: addProfile)
                    .disabled(newProfileName.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Cancel") { isAddingProfile = false; newProfileName = "" }
            }
        } else {
            HStack {
                Picker("Profile", selection: $draft.profileID) {
                    ForEach(store.profiles) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .fixedSize()
                Button("New Profile…") {
                    isAddingProfile = true
                    focusedField = .profile
                }
                .buttonStyle(.borderless)
                .foregroundStyle(color)
                Spacer()
            }
            Text("Each profile keeps its own logins, cookies and site data.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var footer: some View {
        HStack {
            if !isCreating {
                Button("Delete Space", role: .destructive) { isConfirmingDelete = true }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.red)
                    .disabled(store.spaces.count < 2)
            }
            Spacer()
            Button("Cancel") { store.dismissSpaceEditor() }
                .keyboardShortcut(.cancelAction)
            Button(isCreating ? "Create Space" : "Done", action: commit)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(color)
        }
        .controlSize(.large)
        .padding(.top, 4)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Actions

    private func commit() {
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        switch request {
        case .create:
            store.addSpace(name: name.isEmpty ? placeholderName : name, icon: draft.icon, colorHex: draft.colorHex, profileID: draft.profileID)
        case .edit(let id):
            guard let space = store.spaces.first(where: { $0.id == id }) else { break }
            store.updateSpace(space) {
                if !name.isEmpty { $0.name = name }
                $0.icon = draft.icon
                $0.colorHex = draft.colorHex
            }
            if space.profileID != draft.profileID { store.setProfile(draft.profileID, for: space) }
        }
        store.dismissSpaceEditor()
    }

    private func addProfile() {
        let name = newProfileName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        draft.profileID = store.addProfile(name: name).id
        newProfileName = ""
        isAddingProfile = false
        focusedField = .name
    }

    private func delete() {
        if case .edit(let id) = request, let space = store.spaces.first(where: { $0.id == id }) {
            store.deleteSpace(space)
        }
        store.dismissSpaceEditor()
    }
}

private struct IconCell: View {
    let icon: String
    let isSelected: Bool
    let color: Color
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isSelected ? AnyShapeStyle(color) : AnyShapeStyle(.secondary))
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 9)
                        .fill(isSelected ? color.opacity(0.18) : .primary.opacity(isHovered ? 0.07 : 0))
                )
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(color.opacity(isSelected ? 0.5 : 0), lineWidth: 1.5))
                .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.snappy(duration: 0.15), value: isSelected)
    }
}
