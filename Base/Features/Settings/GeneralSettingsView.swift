import SwiftUI

struct GeneralSettingsView: View {
    @Environment(BrowserStore.self) private var store
    @AppStorage(DefaultsKey.searchEngine) private var searchEngine = SearchEngine.google.rawValue
    @AppStorage(DefaultsKey.suspendAfterMinutes) private var suspendAfterMinutes = 15
    @AppStorage(DefaultsKey.archiveAfterHours) private var archiveAfterHours = 12

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Picker("Layout", selection: $store.layoutMode) {
                    ForEach(LayoutMode.allCases) { Text($0.title).tag($0) }
                }
                Picker("Search engine", selection: $searchEngine) {
                    ForEach(SearchEngine.allCases) { Text($0.title).tag($0.rawValue) }
                }
            }
            Section {
                Picker("Suspend inactive tabs after", selection: $suspendAfterMinutes) {
                    Text("Never").tag(0)
                    ForEach([5, 15, 30, 60], id: \.self) { Text("\($0) minutes").tag($0) }
                }
                Picker("Archive unpinned tabs after", selection: $archiveAfterHours) {
                    Text("Never").tag(0)
                    Text("12 hours").tag(12)
                    Text("24 hours").tag(24)
                    Text("7 days").tag(24 * 7)
                }
            } footer: {
                Text("Suspended tabs free their memory and reload when selected. Archived tabs are closed and can be reopened with ⇧⌘T.")
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }
        }
        .formStyle(.grouped)
    }
}
