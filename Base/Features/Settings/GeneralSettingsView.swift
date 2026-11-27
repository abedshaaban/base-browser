import SwiftUI

struct GeneralSettingsView: View {
    @Environment(BrowserStore.self) private var store
    @AppStorage(DefaultsKey.searchEngine) private var searchEngine = SearchEngine.google.rawValue
    @AppStorage(DefaultsKey.suspendAfterMinutes) private var suspendAfterMinutes = TabSleep.defaultMinutes
    @AppStorage(DefaultsKey.suspendSoonerOnBattery) private var suspendSoonerOnBattery = TabSleep.isSoonerOnBatteryByDefault
    @AppStorage(DefaultsKey.archiveAfterHours) private var archiveAfterHours = 12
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
                Toggle("Suspend sooner on battery", isOn: $suspendSoonerOnBattery)
                    .disabled(suspendAfterMinutes == 0)
                Picker("Archive unpinned tabs after", selection: $archiveAfterHours) {
                    Text("Never").tag(0)
                    Text("12 hours").tag(12)
                    Text("24 hours").tag(24)
                    Text("7 days").tag(24 * 7)
                }
            } footer: {
                Text("""
                    Suspended tabs free their memory and reload when selected. On battery a tab is suspended after a \
                    quarter of the time, and after an eighth in Low Power Mode, but never in under 5 minutes. \
                    Archived tabs are closed and stay under History → Recently Closed. A tab you have typed in, one \
                    that is playing sound or in a call, and one with the developer tools open are left alone. \
                    Time while Base isn’t running doesn’t count.
                    """)
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }
            engineSection
        }
        .formStyle(.grouped)
        .onAppear { isDefaultBrowser = store.isDefaultBrowser }
    }

    /// Chromium is part of the app, so its version is the one this build of Base came with.
    private var engineSection: some View {
        Section {
            LabeledContent("Page engine", value: PageEngine.version)
        } footer: {
            Text("Chromium’s security fixes reach Base with a new build of Base.")
                .foregroundStyle(.secondary)
                .font(.caption)
        }
    }
}
