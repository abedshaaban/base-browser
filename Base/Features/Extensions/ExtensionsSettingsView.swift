import SwiftUI

/// Settings pane to install / enable / remove extensions.
struct ExtensionsSettingsView: View {
    @State private var webStoreInput = ""
    private var host: ExtensionHost { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if host.needsRestart {
                HStack {
                    Label("Restart Base to apply your changes to extensions.", systemImage: "arrow.clockwise.circle")
                    Spacer()
                    Button("Restart") { Relaunch.restart() }
                }
                .padding(10)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            }

            if host.records.isEmpty {
                ContentUnavailableView(
                    "No Extensions",
                    systemImage: "puzzlepiece.extension",
                    description: Text("Add Chrome extensions from the Chrome Web Store, a .zip or .crx file, or a folder.")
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
            // One install at a time: what is typed meanwhile would be cleared and never installed.
            .disabled(host.isInstalling)
            HStack {
                Button("Add from File or Folder…") { host.chooseFileOrFolderToInstall() }
                Spacer()
            }
            .disabled(host.isInstalling)
            Text("""
                Extensions that need to know which tab is open, like most password managers, don’t fully work in Base yet. \
                Changes apply after Base restarts.
                """)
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
        let manifest = host.manifests[record.id]
        let isRunning = host.loaded[record.id] != nil
        HStack(alignment: .top, spacing: 10) {
            Group {
                if let path = manifest.flatMap({ ExtensionManifest.bestIcon(in: $0.icons, forPixels: 64) }),
                   let icon = ExtensionManifest.image(at: path, in: ExtensionInstaller.folder(for: record.id)) {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "puzzlepiece.extension").font(.title2).foregroundStyle(.secondary)
                }
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(manifest?.name ?? record.name).font(.headline)
                    Text(manifest?.version ?? record.version).font(.caption).foregroundStyle(.secondary)
                }
                if let description = manifest?.description, !description.isEmpty {
                    Text(description).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                if manifest == nil {
                    Label("Its manifest.json can’t be read.", systemImage: "xmark.octagon.fill").font(.caption).foregroundStyle(.red)
                } else if record.enabled, !isRunning {
                    Text("Starts when Base restarts.").font(.caption).foregroundStyle(.secondary)
                } else if !record.enabled, isRunning {
                    Text("Stops when Base restarts.").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    if manifest?.optionsPage != nil {
                        Button("Options") { host.openOptions(for: record.id) }
                            .disabled(!isRunning)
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
            Text("Its files are deleted. It keeps running until Base restarts.")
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
