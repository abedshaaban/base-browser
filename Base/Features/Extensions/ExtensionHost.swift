import Foundation

/// Hosts WebExtensions via `WKWebExtensionController`. STUB — implemented by the Extensions feature.
/// `install(into:)` is called once at launch, before any web view is created.
final class ExtensionHost {
    static let shared = ExtensionHost()

    func install(into store: BrowserStore) {}
}
