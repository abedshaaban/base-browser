import SwiftUI

struct PrivacySettingsView: View {
    @Environment(BrowserStore.self) private var store
    @State private var confirmClearAll = false
    @State private var status: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Cached files") {
                    Button("Clear Cache") {
                        run("Cache cleared.") { await store.clearCaches() }
                    }
                }
                LabeledContent("Recently closed tabs") {
                    Button("Clear List") {
                        store.clearRecentlyClosed()
                        status = "Recently closed tabs cleared."
                    }
                    .disabled(store.recentlyClosed.isEmpty)
                }
                LabeledContent("Cookies, logins and site data") {
                    Button("Clear All Website Data…") { confirmClearAll = true }
                }
            } header: {
                Text("All profiles")
            } footer: {
                if let status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Clear website data for every profile?", isPresented: $confirmClearAll) {
            Button("Clear All Website Data", role: .destructive) {
                run("Website data cleared.") { await store.clearAllWebsiteData() }
            }
        } message: {
            Text("You will be signed out of all websites in every profile.")
        }
    }

    private func run(_ done: String, _ work: @escaping () async -> Void) {
        status = "Clearing…"
        Task {
            await work()
            status = done
        }
    }
}
