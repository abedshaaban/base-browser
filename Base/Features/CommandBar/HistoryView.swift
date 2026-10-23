import SwiftUI

/// ⌘Y: searchable history for the active space's profile.
struct HistoryView: View {
    @Environment(BrowserStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var entries: [HistoryEntry] = []
    @State private var selection = Set<HistoryEntry.ID>()
    @State private var isConfirmingClear = false

    private var profileID: UUID { store.activeSpace.profileID }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search History", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(12)

            List(entries, selection: $selection) { entry in
                HStack(spacing: 10) {
                    Group {
                        if let image = FaviconLoader.shared.cached(for: entry.url) {
                            Image(nsImage: image).resizable()
                        } else {
                            Image(systemName: "globe").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 16, height: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.displayTitle).lineLimit(1)
                        Text(HistoryStore.stripScheme(entry.url.absoluteString))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Text(entry.lastVisitedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .contextMenu(forSelectionType: HistoryEntry.ID.self) { ids in
                Button("Open in New Tab") { open(ids) }
                Button("Copy URL") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(ids.sorted().joined(separator: "\n"), forType: .string)
                }
                Divider()
                Button("Delete from History") { delete(ids) }
            } primaryAction: { ids in
                open(ids)
            }
            .onDeleteCommand { delete(selection) }

            Divider()
            HStack {
                Button("Clear History…") { isConfirmingClear = true }
                    .disabled(entries.isEmpty && query.isEmpty)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(width: 620, height: 480)
        .task(id: query) {
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled else { return }
            entries = await HistoryStore.shared.results(matching: query, profileID: profileID, limit: 500)
        }
        .confirmationDialog("Clear history for this profile?", isPresented: $isConfirmingClear) {
            Button("Clear History", role: .destructive) {
                HistoryStore.shared.clear(profileID: profileID)
                entries = []
            }
        }
    }

    private func open(_ ids: Set<HistoryEntry.ID>) {
        let urls = entries.filter { ids.contains($0.id) }.map(\.url)
        guard !urls.isEmpty else { return }
        dismiss()
        for url in urls { store.openTab(url: url) }
    }

    private func delete(_ ids: Set<HistoryEntry.ID>) {
        for entry in entries where ids.contains(entry.id) {
            HistoryStore.shared.delete(url: entry.url, profileID: profileID)
        }
        entries.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
    }
}
