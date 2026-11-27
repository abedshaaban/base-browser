import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// "Extensions" menu: manage + install.
struct ExtensionCommands: Commands {
    var body: some Commands {
        CommandMenu("Extensions") {
            ManageExtensionsButton()
            Divider()
            Group {
                Button("Add from Chrome Web Store…") { ExtensionHost.shared.promptForWebStoreInstall() }
                Button("Add from File or Folder…") { ExtensionHost.shared.chooseFileOrFolderToInstall() }
            }
            .disabled(ExtensionHost.shared.isInstalling)
            if ExtensionHost.shared.needsRestart {
                Divider()
                Button("Restart Base to Apply Changes") { Relaunch.restart() }
            }
        }
    }
}

/// Opens Settings on the Extensions pane.
private struct ManageExtensionsButton: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Manage Extensions…") {
            SettingsTab.extensions.select()
            openSettings()
        }
    }
}

extension ExtensionHost {
    /// One panel for both: an unpacked folder (with manifest.json in it), or a .zip / .crx package.
    func chooseFileOrFolderToInstall() {
        let panel = NSOpenPanel()
        panel.message = "Choose a .zip or .crx extension package, or an unpacked extension folder (containing manifest.json)"
        panel.prompt = "Add"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.zip] + [UTType(filenameExtension: "crx")].compactMap { $0 }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            install(.folder(url), sourceDescription: url.path)
        } else {
            install(.archive(url), sourceDescription: url.lastPathComponent)
        }
    }

    /// Accepts a Web Store URL or a bare extension ID. Returns an error message for invalid input.
    @discardableResult
    func installFromWebStore(_ input: String) -> String? {
        guard let id = ExtensionInstaller.webStoreID(from: input) else {
            return ExtensionInstaller.Failure.invalidWebStoreInput.localizedDescription
        }
        install(.webStore(id: id), sourceDescription: "webstore:\(id)")
        return nil
    }

    func promptForWebStoreInstall() {
        let alert = NSAlert()
        alert.messageText = "Add from Chrome Web Store"
        alert.informativeText = "Paste a Chrome Web Store link or extension ID."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "https://chromewebstore.google.com/detail/…"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let error = installFromWebStore(field.stringValue) { status = .failure(error) }
    }
}
