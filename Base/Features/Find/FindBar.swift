import SwiftUI
import WebKit

/// Find-on-page (⌘F) presentation, held by `BrowserStore.findBar`.
struct FindBarState {
    var isPresented = false
    var query = ""
    /// True when the last search found nothing on the page.
    var noMatch = false
    /// How many matches the page has, and which one is selected (1-based; 0 while none is).
    /// Only Chromium counts them: WebKit just says whether it found one.
    var matchCount: Int?
    var currentMatch = 0
    /// True while the numbers come from a count Base asked for by itself, not a search the user ran.
    var isCountOnly = false
    /// Bumped to move keyboard focus back into the field (⌘F while already open).
    var focusRequest = 0

    /// "3 of 12", "12 matches" or "No matches"; nil when there is nothing to say.
    var status: String? {
        if noMatch { return "No matches" }
        guard let matchCount, matchCount > 0 else { return nil }
        if currentMatch > 0 { return "\(currentMatch) of \(matchCount)" }
        return matchCount == 1 ? "1 match" : "\(matchCount) matches"
    }

    /// Forgets what the last search found: it was for other text, or for another page.
    mutating func clearResults() {
        noMatch = false
        matchCount = nil
        currentMatch = 0
    }
}

extension BrowserStore {
    /// ⌘F
    func presentFind() {
        guard selectedTab != nil else { return }
        let wasPresented = findBar.isPresented
        findBar.isPresented = true
        findBar.focusRequest += 1
        // The text from last time is still in the field: say how often it is on this page.
        if !wasPresented { countMatches() }
    }

    func dismissFind() {
        guard findBar.isPresented else { return }
        findBar.isPresented = false
        findBar.clearResults()
        if let page = selectedTab?.page {
            // The match stays selected, as in other browsers, so it can be copied or followed.
            page.stopFindingKeepingSelection(true)
            page.focus()
        }
        guard let webView = selectedTab?.webView else { return }
        webView.window?.makeFirstResponder(webView)
    }

    /// ⌘G / ⇧⌘G, and Return in the field.
    func findNext(backwards: Bool = false) {
        if !findBar.isPresented { presentFind() }
        runFind(backwards: backwards, fromCurrentMatch: false)
    }

    /// Searches the selected tab for the current query. `fromCurrentMatch` keeps the match in place
    /// while the user is still typing, instead of jumping to the next one on every keystroke.
    func runFind(backwards: Bool = false, fromCurrentMatch: Bool) {
        let query = findBar.query
        guard !query.isEmpty else {
            findBar.clearResults()
            selectedTab?.page?.stopFinding()
            return
        }
        if let page = selectedTab?.page {
            // The result arrives through the page's delegate (`didFind`). Chromium tells the two kinds
            // of search apart by itself: new text starts from the current match and stays there if it
            // still fits, the same text again moves on. (Its `isNext: false` only counts matches.)
            findBar.isCountOnly = false
            page.findText(query, forward: !backwards, matchCase: false, isNext: true)
            return
        }
        guard let webView = selectedTab?.webView else { return }
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.wraps = true
        configuration.caseSensitive = false
        Task { [weak self] in
            if fromCurrentMatch {
                _ = try? await webView.evaluateJavaScript("(() => { const s = getSelection(); if (s && s.rangeCount) s.collapseToStart(); return true; })()")
            }
            let result = try? await webView.find(query, configuration: configuration)
            guard let self, findBar.query == query else { return }
            findBar.noMatch = !(result?.matchFound ?? false)
        }
    }

    /// The find bar opened with the text from last time still in it. Chromium says how often that
    /// text is on this page, without moving the page; WebKit searches when the user next asks.
    private func countMatches() {
        findBar.clearResults()
        guard !findBar.query.isEmpty, let page = selectedTab?.page else { return }
        findBar.isCountOnly = true
        page.findText(findBar.query, forward: true, matchCase: false, isNext: false)
    }

    /// Chromium's answer to a search of the selected tab. It also sends one, unasked, when the tab
    /// goes to another page while the bar is open: it searches the new page by itself.
    func findReported(count: Int, current: Int) {
        // An answer that took its time must not bring back results the bar has already dropped.
        guard findBar.isPresented, !findBar.query.isEmpty else { return }
        // "No matches" is only said of a search the user ran. A count Base took by itself may have
        // come too early, from a page that was still arriving.
        findBar.noMatch = count == 0 && !findBar.isCountOnly
        findBar.matchCount = count
        findBar.currentMatch = current
    }

    /// Another tab was selected while the find bar was open. What the bar said was about the tab
    /// left behind, which also stops showing its matches: nothing on screen would explain them.
    /// The new tab is searched when the user asks (it may not even be showing yet).
    func findTabChanged(from previousID: UUID?) {
        findBar.clearResults()
        findBar.isCountOnly = true
        guard let previousID else { return }
        spaces.lazy.flatMap(\.allTabs).first { $0.id == previousID }?.page?.stopFinding()
    }

    /// The selected tab went to another page while the bar was open. WebKit's answer was about the
    /// page that is gone; Chromium searches the new page by itself and reports again (`findReported`).
    func findPageChanged() {
        guard selectedTab?.page == nil else { return }
        findBar.clearResults()
    }
}

/// The floating find field shown at the top-right of the page.
struct FindBar: View {
    @Environment(BrowserStore.self) private var store
    @FocusState private var isFocused: Bool

    var body: some View {
        @Bindable var store = store
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Find on page", text: $store.findBar.query)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .frame(width: 180)
                .onKeyPress(.return, phases: .down) { press in
                    store.findNext(backwards: press.modifiers.contains(.shift))
                    return .handled
                }
                .onExitCommand { store.dismissFind() }
            if let status = store.findBar.status {
                Text(status)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            Divider().frame(height: 16)
            let keys = ShortcutMap.current
            ToolbarIconButton(systemImage: "chevron.up", help: keys.hint("Previous", .findPrevious), isEnabled: canSearch) {
                store.findNext(backwards: true)
            }
            ToolbarIconButton(systemImage: "chevron.down", help: keys.hint("Next", .findNext), isEnabled: canSearch) { store.findNext() }
            ToolbarIconButton(systemImage: "xmark", help: "Done (Esc)") { store.dismissFind() }
        }
        .font(.system(size: 13))
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 3)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
        .padding(10)
        .onAppear { isFocused = true }
        .onChange(of: store.findBar.focusRequest) { isFocused = true }
        .onChange(of: store.findBar.query) { store.runFind(fromCurrentMatch: true) }
        .onChange(of: store.selectedTab?.id) { previous, _ in store.findTabChanged(from: previous) }
        .onChange(of: store.selectedTab?.url) { store.findPageChanged() }
    }

    private var canSearch: Bool { !store.findBar.query.isEmpty }
}
