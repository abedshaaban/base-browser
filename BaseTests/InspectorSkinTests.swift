import Foundation
import Testing
import WebKit
@testable import Base

/// The DevTools-style stylesheet for the Web Inspector. The scripts are run in a plain page here:
/// that covers installing and removing the stylesheet, and that nothing runs outside a real inspector.
struct InspectorSkinTests {
    private let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())

    private func evaluate(_ script: String) async throws -> Any? {
        try await webView.evaluateJavaScript(script)
    }

    private var styleCount: String { "document.querySelectorAll('#\(InspectorSkin.styleID)').length" }

    @Test func installsOnceAndRemovesCleanly() async throws {
        #expect(try await evaluate(InspectorSkin.script(enabled: true)) as? Bool == true)
        #expect(try await evaluate(InspectorSkin.script(enabled: true)) as? Bool == true)
        #expect(try await evaluate(styleCount) as? Int == 1)

        let css = try #require(try await evaluate("document.getElementById('\(InspectorSkin.styleID)').textContent") as? String)
        #expect(css.contains("--base-accent"))
        #expect(css.contains("prefers-color-scheme: dark"))

        #expect(try await evaluate(InspectorSkin.script(enabled: false)) as? Bool == true)
        #expect(try await evaluate(styleCount) as? Int == 0)
        // Removing it twice is fine too.
        #expect(try await evaluate(InspectorSkin.script(enabled: false)) as? Bool == true)
    }

    @Test func inspectorActionsWaitForTheInspector() async throws {
        // An ordinary page has no `WI` object, so the action must not run and the caller retries.
        let script = InspectorSkin.whenReady("window.ranInspectorAction = true;")
        #expect(try await evaluate(script) as? Bool == false)
        #expect(try await evaluate("window.ranInspectorAction === undefined") as? Bool == true)
    }

    @Test func aFailingActionDoesNotStopTheInspector() async throws {
        _ = try await evaluate("window.WI = { tabBrowser: {} }; window.InspectorFrontendHost = {};")
        #expect(try await evaluate(InspectorSkin.whenReady("WI.noSuchFunction();")) as? Bool == true)
        #expect(try await evaluate(InspectorSkin.whenReady("window.ranInspectorAction = true;")) as? Bool == true)
        #expect(try await evaluate("window.ranInspectorAction") as? Bool == true)
    }
}
