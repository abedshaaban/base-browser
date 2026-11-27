import AppKit

extension BrowserStore {
    /// Where a profile's Chromium data lives. Nil for private windows: nothing is kept on disk.
    func chromiumProfilePath(for profileID: UUID) -> String? {
        guard !isPrivate else { return nil }
        // Chromium only accepts profile folders directly inside its data folder.
        return PageEngine.rootDirectory.appending(path: "Profile-\(profileID.uuidString)", directoryHint: .isDirectory).path
    }

    /// Live Chromium page for a tab (wakes it up if suspended). Nil while Chromium isn't running.
    func page(for tab: Tab) -> ChromiumPage? {
        tab.ensurePage(profilePath: chromiumProfilePath(for: tab.profileID))
    }

    /// Makes sure a tab has its page and is loading.
    func wake(_ tab: Tab) {
        _ = page(for: tab)
    }

    /// A new tab for a page that asked for one (a link with a target, window.open, ⌘-click).
    /// The tab shows no address until its page arrives: the opener can write into it meanwhile, and
    /// must not get to do that under somebody else's address. It goes in `space`, else next to
    /// `anchor` (from a favorite: in the space showing). Either way it is in the opener's profile,
    /// which Chromium makes the new page in: `profileID`, else the space's.
    func openChromiumTab(after anchor: Tab?, in space: Space? = nil, profileID: UUID? = nil, select selectsTab: Bool) -> ChromiumPage {
        let space = space ?? anchor.flatMap { self.space(showing: $0) } ?? activeSpace
        let profileID = profileID ?? space.profileID
        let tab = Tab(profileID: profileID, url: nil)
        tab.owner = self
        let page = ChromiumPage(profilePath: chromiumProfilePath(for: profileID))
        tab.attach(page)
        insert(tab, into: space, after: anchor)
        if selectsTab { select(tab) }
        scheduleSave()
        return page
    }
}

extension BrowserStore {
    /// A video (or the page) asked for the whole screen, or gave it back. The page fills its view, so
    /// the window goes full screen and the sidebar and top bar step aside while it lasts.
    func pageFullscreenChanged(_ isFullscreen: Bool, in page: ChromiumPage) {
        // A page that isn't the one with the screen has nothing to give back.
        if !isFullscreen, let fullscreenPage, fullscreenPage !== page { return }
        isPageFullscreen = isFullscreen
        fullscreenPage = isFullscreen ? page : nil
        guard let window = page.view.window else { return }
        if isFullscreen != window.styleMask.contains(.fullScreen) {
            // Only leave full screen if the page is what put the window there.
            if isFullscreen {
                pageEnteredWindowFullscreen = true
            } else if pageEnteredWindowFullscreen {
                pageEnteredWindowFullscreen = false
            } else {
                return
            }
            // After this call: it comes from inside Chromium, and the window's animation runs its own loop.
            DispatchQueue.main.async { window.toggleFullScreen(nil) }
        }
    }

    /// A page that has the screen is about to go away or out of sight (its tab is suspended, closed or
    /// no longer the one showing): it gives the screen back and the browser's controls return. The
    /// page can't report that itself any more, so it is done here.
    func endPageFullscreen(of page: ChromiumPage) {
        guard isPageFullscreen, fullscreenPage === page else { return }
        page.exitFullscreen()
        pageFullscreenChanged(false, in: page)
    }

    /// The tab showing changed: a page in full screen that is no longer showing gives the screen back.
    func endPageFullscreenIfHidden() {
        guard let page = fullscreenPage, selectedTab?.page !== page else { return }
        endPageFullscreen(of: page)
    }

    /// The window left full screen some other way (the green button, ⌃⌘F, Mission Control): the page
    /// that had the screen gives it back too, or the sidebar and top bar would stay hidden.
    func observeWindowFullscreenExit() {
        fullscreenExitObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didExitFullScreenNotification, object: nil, queue: .main
        ) { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, let page = self.fullscreenPage, page.view.window == nil || page.view.window === window else { return }
                self.pageEnteredWindowFullscreen = false
                self.isPageFullscreen = false
                self.fullscreenPage = nil
                page.exitFullscreen()
            }
        }
    }
}
