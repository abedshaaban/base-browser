import AppKit
import Testing
@testable import Base

/// Telling Chromium which pages nobody can see. Chromium itself doesn't run here: these cover what
/// Base does with a page's view, which is what Chromium watches.
@MainActor
struct OutOfSightTests {
    /// A window that is never put on screen, with `view` filling it.
    private func window(holding view: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: window.contentLayoutRect)
        window.contentView = content
        view.frame = content.bounds
        content.addSubview(view)
        return window
    }

    private func post(_ name: Notification.Name) {
        NotificationCenter.default.post(name: name, object: NSApp)
    }

    // MARK: The app is hidden (⌘H)

    @Test func pageViewHidesWhileTheAppIsHidden() {
        let page = ChromiumPage(profilePath: nil)
        let window = window(holding: page.view)
        #expect(!page.view.isHidden)

        post(NSApplication.didHideNotification)
        #expect(page.view.isHidden)

        // Before the windows come back, so the page is there when they do.
        post(NSApplication.willUnhideNotification)
        #expect(!page.view.isHidden)
        _ = window
    }

    /// A tab that isn't selected has its view out of the window, which Chromium already takes for hidden.
    @Test func pageViewOutsideAWindowIsLeftAlone() {
        let page = ChromiumPage(profilePath: nil)
        post(NSApplication.didHideNotification)
        #expect(!page.view.isHidden)
        post(NSApplication.didUnhideNotification)
        #expect(!page.view.isHidden)
    }

    @Test func pageViewTakenOutOfItsWindowWhileHiddenComesBackShowing() {
        let page = ChromiumPage(profilePath: nil)
        let window = window(holding: page.view)
        post(NSApplication.didHideNotification)
        #expect(page.view.isHidden)

        page.view.removeFromSuperview()
        #expect(!page.view.isHidden)
        post(NSApplication.didUnhideNotification)
        _ = window
    }

    /// AppKit takes the keyboard from a view it hides. Without it back, typing after returning to
    /// Base would go nowhere.
    @Test func pageGetsTheKeyboardBackWhenTheAppReturns() {
        let page = ChromiumPage(profilePath: nil)
        let window = window(holding: page.view)
        #expect(window.makeFirstResponder(page.view))

        post(NSApplication.didHideNotification)
        #expect(window.firstResponder !== page.view)

        post(NSApplication.willUnhideNotification)
        #expect(window.firstResponder === page.view)
    }

    @Test func keyboardStaysWithWhoeverTookItWhileTheAppWasHidden() throws {
        let page = ChromiumPage(profilePath: nil)
        let window = window(holding: page.view)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        try #require(window.contentView).addSubview(field)
        #expect(window.makeFirstResponder(page.view))

        post(NSApplication.didHideNotification)
        #expect(window.makeFirstResponder(field))
        let holder = window.firstResponder

        post(NSApplication.willUnhideNotification)
        #expect(window.firstResponder === holder)
        #expect(window.firstResponder !== page.view)
    }

    @Test func keyboardIsNotGivenToAPageThatDidNotHaveIt() throws {
        let page = ChromiumPage(profilePath: nil)
        let window = window(holding: page.view)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        try #require(window.contentView).addSubview(field)
        #expect(window.makeFirstResponder(field))
        let holder = window.firstResponder

        post(NSApplication.didHideNotification)
        post(NSApplication.willUnhideNotification)
        #expect(window.firstResponder === holder)
    }

    // MARK: A page that has never been on screen

    /// Stands in for Chromium's view: notes the windows it is moved through, as Chromium's does.
    private final class WatchingView: NSView {
        var windowsSeen: [NSWindow] = []
        var wasHiddenInAWindow = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            windowsSeen.append(window)
            if isHiddenOrHasHiddenAncestor { wasHiddenInAWindow = true }
        }
    }

    @Test func showingOffScreenPassesTheViewThroughAWindowThatIsNotOnScreen() throws {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        let view = WatchingView(frame: NSRect(x: 10, y: 20, width: 300, height: 200))
        view.autoresizingMask = [.width, .height]
        host.addSubview(view)

        ChromiumPage.showOffScreenOnce(view)

        let passedThrough = try #require(view.windowsSeen.first)
        #expect(view.windowsSeen.count == 1)
        #expect(!passedThrough.isVisible)
        #expect(!view.wasHiddenInAWindow)
        // Back where and as it was.
        #expect(view.superview === host)
        #expect(view.window == nil)
        #expect(view.frame == NSRect(x: 10, y: 20, width: 300, height: 200))
        #expect(passedThrough.contentView?.subviews.isEmpty == true)
    }

    /// The app is hidden and so is the page's view: Chromium's view inside must still be seen visible.
    @Test func showingOffScreenWorksFromInsideAHiddenView() {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        host.isHidden = true
        let view = WatchingView(frame: host.bounds)
        host.addSubview(view)

        ChromiumPage.showOffScreenOnce(view)

        #expect(view.windowsSeen.count == 1)
        #expect(!view.wasHiddenInAWindow)
        #expect(view.superview === host)
    }

    /// A page being closed while it downloads keeps its old view under the new one.
    @Test func showingOffScreenKeepsTheViewsPlaceAmongItsSiblings() {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        let below = NSView(frame: host.bounds), view = WatchingView(frame: host.bounds), above = NSView(frame: host.bounds)
        [below, view, above].forEach(host.addSubview)

        ChromiumPage.showOffScreenOnce(view)

        #expect(host.subviews.map(ObjectIdentifier.init) == [below, view, above].map(ObjectIdentifier.init))
    }

    /// Stands in for the view inside Chromium's that takes the typing.
    private final class TypingView: NSView {
        override var acceptsFirstResponder: Bool { true }
    }

    /// Taking a view out of its window takes the keyboard from it.
    @Test func showingOffScreenGivesTheKeyboardBack() {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = window(holding: host)
        let view = WatchingView(frame: host.bounds)
        let typing = TypingView(frame: view.bounds)
        view.addSubview(typing)
        host.addSubview(view)
        #expect(window.makeFirstResponder(typing))

        ChromiumPage.showOffScreenOnce(view)

        #expect(window.firstResponder === typing)
    }

    @Test func showingOffScreenLeavesAViewWithoutAPlaceAlone() {
        let view = WatchingView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        ChromiumPage.showOffScreenOnce(view)
        #expect(view.windowsSeen.isEmpty)
        #expect(view.superview == nil)
    }

    // MARK: A page Chromium hands over hidden (a pop-up opened in the background)

    @Test func unhidesWhatChromiumLeftHiddenInsideItsView() {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let hidden = NSView(frame: view.bounds), showing = NSView(frame: view.bounds)
        hidden.isHidden = true
        view.addSubview(hidden)
        view.addSubview(showing)

        #expect(ChromiumPage.unhideViews(inside: view))
        #expect(!hidden.isHidden)
        #expect(!showing.isHidden)
    }

    /// The answer decides whether the page still has to be told it is out of sight.
    @Test func reportsThatNothingWasHiddenForAnOrdinaryPage() {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        view.addSubview(NSView(frame: view.bounds))
        #expect(!ChromiumPage.unhideViews(inside: view))
        #expect(!ChromiumPage.unhideViews(inside: NSView()))
    }

    /// A page being closed while it downloads is hidden as a whole, on purpose: that stays.
    @Test func leavesTheViewItselfAsItIs() {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        view.isHidden = true
        #expect(!ChromiumPage.unhideViews(inside: view))
        #expect(view.isHidden)
    }

    // MARK: When a page made out of sight is put to rest

    private final class Counter {
        var times = 0
    }

    private func wait(_ seconds: TimeInterval) async throws {
        try await Task.sleep(for: .seconds(seconds))
    }

    @Test func restsShortlyAfterThePageHasLoaded() async throws {
        let rests = Counter()
        let timer = ChromiumRestTimer(afterLoading: 0.05, atLatest: 30) { rests.times += 1 }
        try await wait(0.15)
        #expect(rests.times == 0)

        timer.loadingFinished()
        #expect(rests.times == 0)
        try await wait(0.3)
        #expect(rests.times == 1)
    }

    @Test func restsAtLatestWhenThePageNeverFinishesLoading() async throws {
        let rests = Counter()
        let timer = ChromiumRestTimer(afterLoading: 30, atLatest: 0.05) { rests.times += 1 }
        try await wait(0.3)
        #expect(rests.times == 1)
        _ = timer
    }

    @Test func restsOnlyOnce() async throws {
        let rests = Counter()
        let timer = ChromiumRestTimer(afterLoading: 0.02, atLatest: 0.1) { rests.times += 1 }
        timer.loadingFinished()
        // A page that loads again (a redirect, a reload) doesn't start the wait over.
        timer.loadingFinished()
        try await wait(0.4)
        #expect(rests.times == 1)
    }

    @Test func doesNotRestAPageThatWasSeenOrClosedMeanwhile() async throws {
        let rests = Counter()
        let timer = ChromiumRestTimer(afterLoading: 0.02, atLatest: 0.05) { rests.times += 1 }
        timer.loadingFinished()
        timer.cancel()
        try await wait(0.3)
        #expect(rests.times == 0)
    }

    /// Long enough to draw what was loaded, and no longer: a page that counts as on screen goes on
    /// to fetch what it only fetches for a reader, and keeps it.
    @Test func pagesGetASecondToDrawAndAFewAtMost() {
        #expect(ChromiumRestTimer.timeToDraw >= 1)
        #expect(ChromiumRestTimer.timeToDraw <= 2)
        #expect(ChromiumRestTimer.longestWait > ChromiumRestTimer.timeToDraw)
        #expect(ChromiumRestTimer.longestWait <= 10)
    }
}
