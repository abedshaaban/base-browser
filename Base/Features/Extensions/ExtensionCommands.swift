import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// "Extensions" menu: manage + install.
struct ExtensionCommands: Commands {
    let store: BrowserStore

    var body: some Commands {
        CommandMenu("Extensions") {
            // Extensions only load on WebKit; under Chromium the menu says so and offers no installs.
            let isAvailable = PageEngine.current == .webKit
            if !isAvailable { Text("Not Available with the Chromium Engine") }
            SettingsLink { Text("Manage Extensions…") }
            Divider()
            Group {
                Button("Install from Folder…") { ExtensionHost.shared.chooseFolderToInstall() }
                Button("Install from File (.zip/.crx)…") { ExtensionHost.shared.chooseArchiveToInstall() }
                Button("Add from Chrome Web Store…") { ExtensionHost.shared.promptForWebStoreInstall() }
            }
            .disabled(!isAvailable)
        }
    }
}

extension ExtensionHost {
    func chooseFolderToInstall() {
        let panel = NSOpenPanel()
        panel.message = "Choose an unpacked extension folder (containing manifest.json)"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        install(.folder(url), sourceDescription: url.path)
    }

    func chooseArchiveToInstall() {
        let panel = NSOpenPanel()
        panel.message = "Choose a .zip or .crx extension package"
        panel.allowedContentTypes = [.zip] + [UTType(filenameExtension: "crx")].compactMap { $0 }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        install(.archive(url), sourceDescription: url.lastPathComponent)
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
