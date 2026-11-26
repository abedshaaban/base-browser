import AppKit

/// The page's context menu when Chromium is the engine. Chromium reports what was clicked and Base
/// builds the whole menu; with WebKit, Base adjusts the menu WebKit made.
extension PageContextMenu {
    func chromiumMenu(for info: ChromiumContextInfo, page: ChromiumPage) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        var items: [NSMenuItem] = []
        let link = info.linkAddress.flatMap(URL.init(string:))
        let image = info.imageAddress.flatMap(URL.init(string:))
        let media = info.mediaAddress.flatMap(URL.init(string:))
        let selection = Self.usableSelection(in: info)

        if let link { items += chromiumLinkItems(link) }
        if let image { items += chromiumImageItems(image, page: page) }
        if let media { items += chromiumMediaItems(media, info: info, page: page) }
        if let word = info.misspelledWord { items += spellingItems(for: word, suggestions: info.spellingSuggestions, page: page) }
        // (A right-click on a link selects its text on macOS; that isn't a selection to act on.)
        if let selection, link == nil {
            let location = info.location
            items.append(item("Look Up “\(Self.shortened(selection))”", symbol: "character.book.closed") {
                page.view.showDefinition(for: NSAttributedString(string: selection), at: location)
            })
            items += selectionItems(for: selection)
            items.append(.separator())
        }
        if info.isEditable {
            items += editItems(info, page: page)
        } else if selection != nil, link == nil {
            items.append(item("Copy", symbol: "doc.on.doc") { page.performEdit("copy") })
            items.append(.separator())
        }
        if link == nil, image == nil, media == nil, !info.isEditable, selection == nil {
            items += navigationItems()
            if let pageURL = tab.url { items += pageItems(for: pageURL) }
        }
        if let frame = info.frameAddress.flatMap(URL.init(string:)), Self.opensInTab(frame, from: tab.url) {
            items.append(.separator())
            items.append(item("Open Frame in New Tab", symbol: "rectangle.split.2x1") { open(frame, select: true) })
        }
        items.append(.separator())
        let location = info.location
        items.append(item("Inspect Element", symbol: "hammer") { page.inspectElement(at: location) })

        for menuItem in Self.tidied(items) { menu.addItem(menuItem) }
        return menu
    }

    /// No separator first, last, or next to another one.
    static func tidied(_ items: [NSMenuItem]) -> [NSMenuItem] {
        var result: [NSMenuItem] = []
        for item in items where !(item.isSeparatorItem && (result.last?.isSeparatorItem ?? true)) {
            result.append(item)
        }
        if result.last?.isSeparatorItem == true { result.removeLast() }
        return result
    }

    private func chromiumLinkItems(_ link: URL) -> [NSMenuItem] {
        var items: [NSMenuItem] = Self.opensInTab(link, from: tab.url) ? linkItems(for: link) : []
        if Self.canDownload(link) {
            items.append(item("Download Linked File", symbol: "arrow.down.circle") { download(link) })
        }
        if let email = Self.emailAddress(in: link) {
            items.append(item("Copy Email Address", symbol: "envelope") { copy(email) })
        } else {
            items.append(item("Copy Link", symbol: "link") { copy(link.absoluteString) })
        }
        return items + [.separator()]
    }

    /// The selected text the menu may show and send to a search: trimmed, and never text the page
    /// won't let be copied. Chromium refuses to copy out of a password field, so this keeps a
    /// password out of the menu's titles and out of a search address.
    static func usableSelection(in info: ChromiumContextInfo) -> String? {
        let selection = info.selection.trimmingCharacters(in: .whitespacesAndNewlines)
        if selection.isEmpty || (info.isEditable && !info.canCopy) { return nil }
        return selection
    }

    private func chromiumImageItems(_ image: URL, page: ChromiumPage) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if Self.opensInTab(image, from: tab.url) || image.absoluteString.lowercased().hasPrefix("data:image/") {
            items.append(item("Open Image in New Tab", symbol: "photo.on.rectangle") { open(image, select: true) })
        }
        if Self.canDownload(image) {
            items.append(item("Save Image to Downloads", symbol: "arrow.down.circle") { download(image) })
        }
        items.append(item("Copy Image", symbol: "doc.on.doc") { copyImage(at: image, from: page) })
        items.append(item("Copy Image Address", symbol: "link") { copy(image.absoluteString) })
        return items + [.separator()]
    }

    /// Puts the picture itself on the pasteboard. The page fetches it again (from its cache, as a
    /// rule), so this works for images only the page can reach: behind a sign-in, or `blob:`.
    private func copyImage(at image: URL, from page: ChromiumPage) {
        let store = store
        // The bridge answers on the main queue.
        page.fetchImage(at: image.absoluteString) { png in
            MainActor.assumeIsolated {
                guard let png, let picture = NSImage(data: png), let tiff = picture.tiffRepresentation else {
                    store.showToast("Couldn’t copy this image", symbol: "exclamationmark.triangle.fill")
                    return
                }
                let copied = NSPasteboardItem()
                copied.setData(png, forType: .png)
                copied.setData(tiff, forType: .tiff)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([copied])
            }
        }
    }

    /// Play, mute, controls and repeat for the video or audio that was clicked, then where it lives.
    private func chromiumMediaItems(_ media: URL, info: ChromiumContextInfo, page: ChromiumPage) -> [NSMenuItem] {
        let isAudio = info.mediaIsAudio
        let kind = isAudio ? "Audio" : "Video"
        var items: [NSMenuItem] = []
        if let frame = info.frameIdentifier, let source = info.mediaAddress {
            func control(_ title: String, _ symbol: String, _ action: String) -> NSMenuItem {
                item(title, symbol: symbol) { page.runJavaScript(Self.mediaScript(action, source: source), inFrame: frame) }
            }
            items.append(info.mediaIsPaused ? control("Play", "play", "media.play()") : control("Pause", "pause", "media.pause()"))
            if info.mediaHasAudio {
                items.append(info.mediaIsMuted
                    ? control("Unmute", "speaker.wave.2", "media.muted = false")
                    : control("Mute", "speaker.slash", "media.muted = true"))
            }
            if info.mediaCanToggleControls {
                items.append(info.mediaShowsControls
                    ? control("Hide Controls", "slider.horizontal.3", "media.controls = false")
                    : control("Show Controls", "slider.horizontal.3", "media.controls = true"))
            }
            let loop = control("Loop", "repeat", "media.loop = \(!info.mediaLoops)")
            loop.state = info.mediaLoops ? .on : .off
            items += [loop, .separator()]
        }
        if Self.opensInTab(media, from: tab.url) {
            items.append(item("Open \(kind) in New Tab", symbol: isAudio ? "waveform" : "play.rectangle") { open(media, select: true) })
        }
        if Self.canDownload(media) {
            items.append(item("Download \(kind)", symbol: "arrow.down.circle") { download(media) })
        }
        items.append(item("Copy \(kind) Address", symbol: "link") { copy(media.absoluteString) })
        return items + [.separator()]
    }

    /// A script that finds the video or audio the menu was opened on and runs `action` on it (as
    /// `media`). Chromium names what was clicked by its address, so that is how it is found again;
    /// when the page has only one, that is the one.
    static func mediaScript(_ action: String, source: String) -> String {
        // A JSON string is a JavaScript string: whatever the address contains stays inside the quotes.
        let address = (try? JSONEncoder().encode(source)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        return """
        (() => {
          const all = [...document.querySelectorAll('video, audio')];
          const media = all.find((each) => each.currentSrc === \(address)) || (all.length === 1 ? all[0] : null);
          if (media) { \(action); }
        })()
        """
    }

    private func spellingItems(for word: String, suggestions: [String], page: ChromiumPage) -> [NSMenuItem] {
        var items = suggestions.prefix(5).map { suggestion in
            item(suggestion) { page.replaceMisspelling(with: suggestion) }
        }
        if items.isEmpty {
            let none = NSMenuItem(title: "No Guesses Found", action: nil, keyEquivalent: "")
            none.isEnabled = false
            items.append(none)
        }
        items.append(item("Learn Spelling") { page.learnSpelling(word) })
        return items + [.separator()]
    }

    private func editItems(_ info: ChromiumContextInfo, page: ChromiumPage) -> [NSMenuItem] {
        func edit(_ title: String, _ command: String, enabled: Bool) -> NSMenuItem {
            let menuItem = item(title) { page.performEdit(command) }
            menuItem.isEnabled = enabled
            return menuItem
        }
        return [
            edit("Undo", "undo", enabled: info.canUndo),
            edit("Redo", "redo", enabled: info.canRedo),
            .separator(),
            edit("Cut", "cut", enabled: info.canCut),
            edit("Copy", "copy", enabled: info.canCopy),
            edit("Paste", "paste", enabled: info.canPaste),
            edit("Paste and Match Style", "pasteAndMatchStyle", enabled: info.canPaste),
            edit("Select All", "selectAll", enabled: info.canSelectAll),
            .separator(),
        ]
    }

    private func navigationItems() -> [NSMenuItem] {
        let back = item("Back", symbol: "chevron.left") { tab.goBack() }
        back.isEnabled = tab.canGoBack
        let forward = item("Forward", symbol: "chevron.right") { tab.goForward() }
        forward.isEnabled = tab.canGoForward
        return [back, forward, item("Reload", symbol: "arrow.clockwise") { tab.reload() }]
    }
}
