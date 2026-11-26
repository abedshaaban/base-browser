import SwiftUI
import WebKit

/// Settings pane to install / enable / remove extensions.
struct ExtensionsSettingsView: View {
    @State private var webStoreInput = ""
    private var host: ExtensionHost { .shared }

    var body: some View {
        // Extensions are loaded by WebKit's extension support. Under Chromium nothing here would
        // do anything, so the pane says why instead of offering it.
        if PageEngine.current == .chromium {
            ContentUnavailableView(
                "Extensions Need the WebKit Engine",
                systemImage: "puzzlepiece.extension",
                description: Text("""
                    Base is running on Chromium, and extensions don’t work with it yet. To use them, set the page engine \
                    to WebKit in Settings → General and restart Base. Extensions you installed before are kept.
                    """)
            )
        } else {
            manager
        }
    }

    private var manager: some View {
        VStack(alignment: .leading, spacing: 10) {
            if host.records.isEmpty {
                ContentUnavailableView(
                    "No Extensions",
                    systemImage: "puzzlepiece.extension",
                    description: Text("Install Chrome / WebExtensions from a folder, a .zip/.crx file, or the Chrome Web Store.")
                )
                .frame(maxHeight: .infinity)
            } else {
                List(host.records) { record in
                    ExtensionRow(record: record)
                }
                .listStyle(.inset)
            }

            if let status = host.status { StatusLine(status: status) }

            HStack {
                TextField("Chrome Web Store URL or extension ID", text: $webStoreInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addFromWebStore)
                Button("Add from Chrome Web Store", action: addFromWebStore)
                    .disabled(webStoreInput.isEmpty)
            }
            HStack {
                Button("Install from Folder…") { host.chooseFolderToInstall() }
                Button("Install from File (.zip/.crx)…") { host.chooseArchiveToInstall() }
                Spacer()
            }
            .disabled(host.isInstalling)
            Text("Manifest V3 extensions are supported best. Some Chrome-only APIs are unavailable in WebKit.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
    }

    private func addFromWebStore() {
        if let error = host.installFromWebStore(webStoreInput) {
            host.status = .failure(error)
        } else {
            webStoreInput = ""
        }
    }
}

private struct ExtensionRow: View {
    let record: InstalledExtension
    @State private var confirmRemoval = false
    private var host: ExtensionHost { .shared }

    var body: some View {
        let context = host.contexts[record.id]
        let webExtension = context?.webExtension
        HStack(alignment: .top, spacing: 10) {
            Group {
                if let icon = webExtension?.icon(for: CGSize(width: 32, height: 32)) {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "puzzlepiece.extension").font(.title2).foregroundStyle(.secondary)
                }
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(webExtension?.displayName ?? record.name).font(.headline)
                    Text(webExtension?.displayVersion ?? record.version).font(.caption).foregroundStyle(.secondary)
                }
                if let description = webExtension?.displayDescription, !description.isEmpty {
                    Text(description).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                if let error = host.loadErrors[record.id] {
                    Label(error, systemImage: "xmark.octagon.fill").font(.caption).foregroundStyle(.red)
                }
                if let warnings = host.warnings[record.id] {
                    ForEach(warnings.prefix(4), id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                    }
                }
                HStack {
                    if webExtension?.hasOptionsPage == true {
                        Button("Options") { host.openOptions(for: record.id) }
                    }
                    Button("Remove", role: .destructive) { confirmRemoval = true }
                }
                .controlSize(.small)
                .padding(.top, 2)
            }
            Spacer()
            Toggle("Enabled", isOn: Binding(
                get: { record.enabled },
                set: { host.setEnabled($0, for: record.id) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
        }
        .padding(.vertical, 4)
        .confirmationDialog("Remove “\(record.name)”?", isPresented: $confirmRemoval) {
            Button("Remove", role: .destructive) { host.uninstall(record.id) }
        } message: {
            Text("Its files and stored data will be deleted.")
        }
    }
}

private struct StatusLine: View {
    let status: ExtensionHost.Status

    var body: some View {
        HStack(spacing: 6) {
            switch status {
            case .working(let message):
                ProgressView().controlSize(.small)
                Text(message)
            case .success(let message):
                Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .failure(let message):
                Label(message, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
            }
        }
        .font(.callout)
        .textSelection(.enabled)
    }
}
