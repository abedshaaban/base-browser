import SwiftUI

struct ProfilesSettingsView: View {
    @Environment(BrowserStore.self) private var store
    @State private var pendingClear: Profile?
    @State private var pendingDeletion: Profile?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Each profile keeps its own cookies, logins and website storage. Spaces that share a profile share their sign-ins.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(12)
            List {
                ForEach(store.profiles) { profile in
                    ProfileSettingsRow(
                        profile: profile,
                        onClear: { pendingClear = profile },
                        onDelete: { pendingDeletion = profile }
                    )
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            Divider()
            HStack {
                Button { store.addProfile(name: "Profile \(store.profiles.count + 1)") } label: {
                    Label("Add Profile", systemImage: "plus")
                }
                Spacer()
            }
            .padding(10)
        }
        .confirmationDialog(
            "Clear website data for “\(pendingClear?.name ?? "")”?",
            isPresented: isPresented($pendingClear),
            presenting: pendingClear
        ) { profile in
            Button("Clear Website Data", role: .destructive) {
                Task { await store.clearWebsiteData(for: profile.id) }
            }
        } message: { _ in
            Text("Removes cookies, logins, local storage and caches. You will be signed out of websites in this profile.")
        }
        .confirmationDialog(
            "Delete “\(pendingDeletion?.name ?? "")”?",
            isPresented: isPresented($pendingDeletion),
            presenting: pendingDeletion
        ) { profile in
            Button("Delete Profile", role: .destructive) { store.removeProfile(profile.id) }
        } message: { _ in
            Text("The profile and all of its website data will be permanently removed.")
        }
    }

    private func isPresented(_ item: Binding<Profile?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

private struct ProfileSettingsRow: View {
    @Environment(BrowserStore.self) private var store
    let profile: Profile
    let onClear: () -> Void
    let onDelete: () -> Void

    var body: some View {
        // Favorites keep the profile they were pinned in, so they can be using one that no space does.
        let users = store.spaces(using: profile.id).map(\.name) + (store.favoritesUse(profile.id) ? ["Favorites"] : [])
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle")
                .font(.title2)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                TextField("Name", text: Binding(
                    get: { profile.name },
                    set: { store.renameProfile(profile.id, to: $0) }
                ))
                .textFieldStyle(.plain)
                Text(users.isEmpty ? "Not used by any space" : "Used by " + users.joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button("Clear Data…", action: onClear)
                .controlSize(.small)
            Button(action: onDelete) { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .disabled(!store.canRemoveProfile(profile.id))
                .help(users.isEmpty ? "Delete Profile" : "Profiles in use can't be deleted")
        }
        .padding(.vertical, 2)
    }
}
