import SwiftUI

/// Import cookies (logins) from other installed browsers. STUB — implemented by the CookieImport feature.
struct CookieImportView: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        Text("Cookie import coming soon")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
