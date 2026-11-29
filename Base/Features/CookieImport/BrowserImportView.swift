import AppKit
import SwiftUI

/// Settings → Import, and File → Import from Browser…
struct BrowserImportPane: View {
    @State private var model = BrowserImportModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Bring your bookmarks, history and logins over from another browser.")
                .foregroundStyle(.secondary)
            BrowserImportView(model: model)
        }
        .padding()
        .frame(minWidth: 480, minHeight: 420)
    }
}

/// Pick a browser profile and what to import from it. Also the second step of the setup assistant.
struct BrowserImportView: View {
    @Environment(BrowserStore.self) private var store
    @Bindable var model: BrowserImportModel
    /// The profile picker and the cookie domain filter; the setup assistant leaves them out.
    var showsOptions = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            sourceList

            VStack(spacing: 8) {
                ForEach(model.availableKinds) { kindRow($0) }
            }

            if showsOptions {
                Form {
                    Picker("Import into profile", selection: $model.targetProfileID) {
                        ForEach(store.profiles) { Text($0.name).tag(Optional($0.id)) }
                    }
                    TextField("Cookies only for", text: $model.domainFilter, prompt: Text("e.g. github.com, google.com (empty = all sites)"))
                }
                .formStyle(.columns)
            }

            if model.kinds.contains(.cookies), case .chromium = model.selectedSource?.format {
                Label(
                    "For cookies, macOS will ask to let Base use the browser's “Safe Storage” keychain item. Choose “Allow”.",
                    systemImage: "key"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button(model.isRunning ? "Importing…" : "Import") {
                    Task { await model.run(in: store) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canImport)
            }
        }
        .task { await model.load(defaultProfile: store.activeSpace.profileID) }
    }

    private var sourceList: some View {
        List(selection: $model.selectedSourceID) {
            if model.browsers.isEmpty {
                Text("No supported browsers found.").foregroundStyle(.secondary)
            }
            ForEach(model.browsers) { browser in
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
        .frame(minHeight: 130)
    }

    private func kindRow(_ kind: ImportKind) -> some View {
        let isOn = Binding(
            get: { model.kinds.contains(kind) },
            set: { if $0 { model.kinds.insert(kind) } else { model.kinds.remove(kind) } }
        )
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Toggle(isOn: isOn) {
                    HStack(spacing: 8) {
                        Image(systemName: kind.symbol).frame(width: 18).foregroundStyle(.secondary)
                        Text(kind.title)
                        Text(kind.detail).foregroundStyle(.secondary).font(.callout).lineLimit(1)
                    }
                }
                .disabled(model.isRunning)
                Spacer(minLength: 8)
                statusBadge(model.statuses[kind])
            }
            if case .failed(let message, let needsAccess) = model.statuses[kind] {
                Text(message).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                if needsAccess {
                    Button("Open Full Disk Access Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder
    private func statusBadge(_ status: BrowserImportModel.Status?) -> some View {
        switch status {
        case .running(let progress):
            if let progress {
                ProgressView(value: progress).frame(width: 80)
            } else {
                ProgressView().controlSize(.small)
            }
        case .done(let text):
            Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout).lineLimit(1)
        case .nothing(let text):
            Text(text).foregroundStyle(.secondary).font(.callout).lineLimit(1)
        case .failed:
            Label("Couldn’t import", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout)
        case nil:
            EmptyView()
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
