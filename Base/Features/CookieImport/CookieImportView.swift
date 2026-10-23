import AppKit
import SwiftUI

/// Import cookies (logins) from other installed browsers into a Base profile.
struct CookieImportView: View {
    @Environment(BrowserStore.self) private var store

    @State private var browsers: [DiscoveredBrowser] = []
    @State private var selectedSourceID: CookieSource.ID?
    @State private var targetProfileID: UUID?
    @State private var domainFilter = ""
    @State private var phase = Phase.idle

    private enum Phase {
        case idle
        case importing(progress: Double)
        case finished(CookieSource, CookieImportSummary)
        case failed(CookieImportError)
    }

    private var selectedSource: CookieSource? {
        browsers.lazy.flatMap(\.profiles).first { $0.id == selectedSourceID }
    }

    private var isImporting: Bool {
        if case .importing = phase { true } else { false }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import cookies from another browser so you stay signed in to your sites.")
                .foregroundStyle(.secondary)

            sourceList

            Form {
                Picker("Import into profile", selection: $targetProfileID) {
                    ForEach(store.profiles) { Text($0.name).tag(Optional($0.id)) }
                }
                TextField("Only these domains", text: $domainFilter, prompt: Text("e.g. github.com, google.com (empty = all)"))
            }
            .formStyle(.columns)

            if case .chromium = selectedSource?.format {
                Label("macOS will ask to allow Base to access the browser's “Safe Storage” keychain item. Choose “Allow” to decrypt its cookies.", systemImage: "key")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            status

            HStack {
                Spacer()
                Button("Import") { startImport() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selectedSource == nil || targetProfileID == nil || isImporting)
            }
        }
        .padding()
        .frame(minWidth: 480, minHeight: 380)
        .task {
            if targetProfileID == nil { targetProfileID = store.activeSpace.profileID }
            browsers = await Task.detached { BrowserDiscovery().discover() }.value
            if selectedSourceID == nil { selectedSourceID = browsers.first?.profiles.first?.id }
        }
    }

    private var sourceList: some View {
        List(selection: $selectedSourceID) {
            if browsers.isEmpty {
                Text("No supported browsers found.").foregroundStyle(.secondary)
            }
            ForEach(browsers) { browser in
                Section {
                    ForEach(browser.profiles) { source in
                        Text(source.profileName).tag(source.id)
                    }
                } header: {
                    Label {
                        Text(browser.descriptor.name)
                    } icon: {
                        BrowserIcon(bundleIdentifier: browser.descriptor.bundleIdentifier)
                    }
                }
            }
        }
        .listStyle(.bordered)
        .frame(minHeight: 140)
    }

    @ViewBuilder
    private var status: some View {
        switch phase {
        case .idle:
            EmptyView()
        case .importing(let progress):
            ProgressView(value: progress) { Text("Importing…") }
        case .finished(let source, let summary):
            VStack(alignment: .leading, spacing: 4) {
                Label("Imported \(summary.imported) cookies from \(source.displayName).", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(summaryDetails(summary))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .failed(let error):
            VStack(alignment: .leading, spacing: 6) {
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                if error == .fullDiskAccessRequired {
                    Button("Open Full Disk Access Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                    }
                }
            }
        }
    }

    private func summaryDetails(_ summary: CookieImportSummary) -> String {
        var parts = ["\(summary.expired) expired skipped"]
        if summary.filteredOut > 0 { parts.append("\(summary.filteredOut) outside domain filter") }
        if summary.failed > 0 { parts.append("\(summary.failed) couldn't be read") }
        let top = summary.domains.prefix(5).map { "\($0.domain) (\($0.count))" }
        if !top.isEmpty { parts.append("top sites: " + top.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    private func startImport() {
        guard let source = selectedSource, let profileID = targetProfileID else { return }
        let dataStore = store.dataStore(for: profileID)
        let filter = DomainFilter(domainFilter)
        phase = .importing(progress: 0)
        Task {
            do {
                let summary = try await CookieImporter.run(source, filter: filter, into: dataStore) { progress in
                    phase = .importing(progress: progress)
                }
                phase = .finished(source, summary)
            } catch let error as CookieImportError {
                phase = .failed(error)
            } catch {
                phase = .failed(.database(error.localizedDescription))
            }
        }
    }
}

private struct BrowserIcon: View {
    let bundleIdentifier: String

    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 16, height: 16)
        } else {
            Image(systemName: "globe")
        }
    }
}
