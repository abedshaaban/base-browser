import SwiftUI

/// File → Import from Browser… opens the dedicated import window.
struct CookieImportCommands: Commands {
    let store: BrowserStore

    var body: some Commands {
        CommandGroup(after: .importExport) {
            OpenCookieImportButton()
        }
    }
}

enum CookieImportWindow {
    static let id = "cookie-import"
}

private struct OpenCookieImportButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Import from Browser…") { openWindow(id: CookieImportWindow.id) }
    }
}
