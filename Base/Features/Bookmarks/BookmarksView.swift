import SwiftUI

/// The bookmark list: search, open, delete. Folders are shown as a path under each page.
struct BookmarksView: View {
    @Environment(BrowserStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selection = Set<UUID>()
    @State private var isConfirmingClear = false

    private var entries: [BookmarkStore.Entry] {
        let tokens = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return store.bookmarks.pages }
        return store.bookmarks.pages.filter { entry in
            let haystack = "\(entry.bookmark.title) \(entry.bookmark.url?.absoluteString ?? "") \(entry.folderPath)".lowercased()
            return tokens.allSatisfy(haystack.contains)
        }
    }

    var body: some View {
        let entries = entries
        VStack(spacing: 0) {
            TextField("Search Bookmarks", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(12)

            List(entries, selection: $selection) { entry in
                HStack(spacing: 10) {
                    Group {
                        if let url = entry.bookmark.url, let image = FaviconLoader.shared.cached(for: url) {
                            Image(nsImage: image).resizable()
                        } else {
                            Image(systemName: "star").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 16, height: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.bookmark.displayTitle).lineLimit(1)
                        Text(HistoryStore.stripScheme(entry.bookmark.url?.absoluteString ?? ""))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Text(entry.folderPath)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                        .frame(maxWidth: 220, alignment: .trailing)
                }
            }
            .overlay {
                if entries.isEmpty {
                    Text(query.isEmpty ? "No bookmarks yet.\nUse Bookmarks → Bookmark This Page, or import them from another browser." : "No matches")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .padding(40)
                }
            }
            .contextMenu(forSelectionType: UUID.self) { ids in
                Button("Open in New Tab") { open(ids) }
                Divider()
                Button("Delete Bookmark") { delete(ids) }
            } primaryAction: { ids in
                open(ids)
            }
            .onDeleteCommand { delete(selection) }

            Divider()
            HStack {
                Button("Remove All…") { isConfirmingClear = true }
                    .disabled(store.bookmarks.isEmpty)
                Spacer()
                Text("\(entries.count) \(entries.count == 1 ? "bookmark" : "bookmarks")")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(width: 660, height: 500)
        .confirmationDialog("Remove all bookmarks?", isPresented: $isConfirmingClear) {
            Button("Remove All", role: .destructive) { store.bookmarks.removeAll() }
        }
    }

    private func open(_ ids: Set<UUID>) {
        let urls = store.bookmarks.pages.filter { ids.contains($0.id) }.compactMap(\.bookmark.url)
        guard !urls.isEmpty else { return }
        dismiss()
        for url in urls { store.openTab(url: url) }
    }

    private func delete(_ ids: Set<UUID>) {
        store.bookmarks.remove(ids: ids)
        selection.subtract(ids)
    }
}
