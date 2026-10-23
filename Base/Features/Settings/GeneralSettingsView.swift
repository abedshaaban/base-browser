import SwiftUI

struct GeneralSettingsView: View {
    @Environment(BrowserStore.self) private var store
    @AppStorage(DefaultsKey.searchEngine) private var searchEngine = SearchEngine.google.rawValue

    var body: some View {
        @Bindable var store = store
        Form {
            Picker("Layout", selection: $store.layoutMode) {
                ForEach(LayoutMode.allCases) { Text($0.title).tag($0) }
            }
            Picker("Search engine", selection: $searchEngine) {
                ForEach(SearchEngine.allCases) { Text($0.title).tag($0.rawValue) }
            }
        }
        .formStyle(.grouped)
    }
}
