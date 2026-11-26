import SwiftUI

struct GeneralSettingsView: View {
    @Environment(BrowserStore.self) private var store
    @AppStorage(DefaultsKey.searchEngine) private var searchEngine = SearchEngine.google.rawValue
    @AppStorage(DefaultsKey.suspendAfterMinutes) private var suspendAfterMinutes = 0
    @AppStorage(DefaultsKey.archiveAfterHours) private var archiveAfterHours = 12
    @AppStorage(PageEngine.defaultsKey) private var chosenEngine = PageEngine.standard.rawValue
    @State private var isDefaultBrowser = false

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                LabeledContent("Default browser") {
                    if isDefaultBrowser {
                        Label("Base is your default browser", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Make Base the Default…") {
                            Task {
                                await store.requestDefaultBrowser()
                                isDefaultBrowser = store.isDefaultBrowser
                            }
                        }
                    }
                }
            } footer: {
                Text("Links you click in other apps open in the default browser.")
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }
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
                Text("""
                    Suspended tabs free their memory and reload when selected. Archived tabs are closed and stay under \
                    History → Recently Closed. Time while Base isn’t running doesn’t count.
                    """)
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }
            engineSection
        }
        .formStyle(.grouped)
        .onAppear { isDefaultBrowser = store.isDefaultBrowser }
    }

    /// The engine is fixed for as long as Base runs, so this shows both what is chosen and what is
    /// running, and offers the restart that brings the two together.
    private var engineSection: some View {
        Section {
            Picker("Page engine", selection: $chosenEngine) {
                ForEach(PageEngine.allCases) { Text($0.title).tag($0.rawValue) }
            }
            LabeledContent("Running now", value: "\(PageEngine.current.title) \(PageEngine.current.version)")
            if let notice = engineNotice {
                LabeledContent {
                    if notice.offersRestart { Button("Restart Now") { Relaunch.restart() } }
                } label: {
                    Label(notice.text, systemImage: "exclamationmark.circle")
                }
            }
        } footer: {
            Text(PageEngine.allCases.map(\.tradeOff).joined(separator: "\n") + "\nA change applies after restarting Base.")
                .foregroundStyle(.secondary)
                .font(.caption)
        }
    }

    private var engineNotice: (text: String, offersRestart: Bool)? {
        let chosen = PageEngine(rawValue: chosenEngine) ?? PageEngine.standard
        guard chosen != PageEngine.current else { return nil }
        // Restarting wouldn't help with a Chromium that can't start; say what happened instead.
        if chosen == .chromium, PageEngine.chromiumFailedToStart {
            return ("Chromium couldn’t start, so Base is using WebKit for now.", false)
        }
        return ("Restart Base to switch to \(chosen.title).", true)
    }
}
