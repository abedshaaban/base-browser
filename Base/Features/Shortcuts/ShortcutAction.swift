import Foundation

/// Every command whose keyboard shortcut can be changed in Settings → Shortcuts.
/// The raw value is what gets saved, so renaming a case forgets the user's shortcut for it.
nonisolated enum ShortcutAction: String, CaseIterable, Identifiable, Sendable {
    case newTab, newPrivateWindow, openLocation, openFile, closeTab, reopenClosedTab
    case pinTab, nextTab, previousTab
    case reload, reloadIgnoringCache, stopLoading, back, forward
    case findOnPage, findNext, findPrevious, copyURL, savePage, printPage
    case zoomIn, zoomOut, actualSize
    case toggleSidebar, toggleLayout, showDownloads
    case newSpace, nextSpace, previousSpace
    case showHistory, clearHistory
    case bookmarkPage, showBookmarks
    case showInspector, inspectElement, showElements, showConsole, showPageSource

    nonisolated enum Category: String, CaseIterable, Identifiable, Sendable {
        case tabs = "Tabs & Windows"
        case page = "Page"
        case view = "View"
        case spaces = "Spaces"
        case history = "History"
        case bookmarks = "Bookmarks"
        case developer = "Developer"

        var id: String { rawValue }
        var title: String { rawValue }
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newTab: "New Tab"
        case .newPrivateWindow: "New Private Window"
        case .openLocation: "Open Location"
        case .openFile: "Open File"
        case .closeTab: "Close Tab"
        case .reopenClosedTab: "Reopen Closed Tab"
        case .pinTab: "Pin / Unpin Tab"
        case .nextTab: "Next Tab"
        case .previousTab: "Previous Tab"
        case .reload: "Reload Page"
        case .reloadIgnoringCache: "Reload Ignoring Cache"
        case .stopLoading: "Stop Loading"
        case .back: "Back"
        case .forward: "Forward"
        case .findOnPage: "Find on Page"
        case .findNext: "Find Next"
        case .findPrevious: "Find Previous"
        case .copyURL: "Copy URL"
        case .savePage: "Save Page As"
        case .printPage: "Print"
        case .zoomIn: "Zoom In"
        case .zoomOut: "Zoom Out"
        case .actualSize: "Actual Size"
        case .toggleSidebar: "Toggle Sidebar"
        case .toggleLayout: "Toggle Layout (Sidebar / Top Bar)"
        case .showDownloads: "Show Downloads"
        case .newSpace: "New Space"
        case .nextSpace: "Next Space"
        case .previousSpace: "Previous Space"
        case .showHistory: "Show History"
        case .clearHistory: "Clear History"
        case .bookmarkPage: "Bookmark This Page"
        case .showBookmarks: "Show Bookmarks"
        case .showInspector: "Show / Hide Developer Tools"
        case .inspectElement: "Inspect Element"
        case .showElements: "Show Elements"
        case .showConsole: "Show JavaScript Console"
        case .showPageSource: "Show Page Source"
        }
    }

    var category: Category {
        switch self {
        case .newTab, .newPrivateWindow, .openLocation, .openFile, .closeTab, .reopenClosedTab, .pinTab, .nextTab, .previousTab:
            .tabs
        case .reload, .reloadIgnoringCache, .stopLoading, .back, .forward, .findOnPage, .findNext, .findPrevious, .copyURL, .savePage, .printPage:
            .page
        case .zoomIn, .zoomOut, .actualSize, .toggleSidebar, .toggleLayout, .showDownloads:
            .view
        case .newSpace, .nextSpace, .previousSpace:
            .spaces
        case .showHistory, .clearHistory:
            .history
        case .bookmarkPage, .showBookmarks:
            .bookmarks
        case .showInspector, .inspectElement, .showElements, .showConsole, .showPageSource:
            .developer
        }
    }

    /// Commands for getting around tabs, spaces and windows. Their keys work on every page: a page
    /// never sees them, so it can't take them over the way it may take ⌘S or ⌘F (see `ShortcutMap.isReserved`).
    var belongsToBrowser: Bool {
        switch self {
        case .newTab, .newPrivateWindow, .openLocation, .closeTab, .reopenClosedTab, .nextTab, .previousTab, .nextSpace, .previousSpace:
            true
        default:
            false
        }
    }

    /// The shortcut the command ships with; nil for commands that have none until the user gives them one.
    var defaultShortcut: KeyShortcut? {
        switch self {
        case .newTab: KeyShortcut("t")
        case .newPrivateWindow: KeyShortcut("p", [.command, .shift])
        case .openLocation: KeyShortcut("l")
        case .openFile: KeyShortcut("o")
        case .closeTab: KeyShortcut("w")
        case .reopenClosedTab: KeyShortcut("t", [.command, .shift])
        case .pinTab: KeyShortcut("d")
        case .nextTab: KeyShortcut("tab", .control)
        case .previousTab: KeyShortcut("tab", [.control, .shift])
        case .reload: KeyShortcut("r")
        case .reloadIgnoringCache: KeyShortcut("r", [.command, .shift])
        case .stopLoading: KeyShortcut(".")
        case .back: KeyShortcut("[")
        case .forward: KeyShortcut("]")
        case .findOnPage: KeyShortcut("f")
        case .findNext: KeyShortcut("g")
        case .findPrevious: KeyShortcut("g", [.command, .shift])
        case .copyURL: KeyShortcut("c", [.command, .shift])
        case .savePage: KeyShortcut("s", [.command, .option])
        case .printPage: KeyShortcut("p")
        case .zoomIn: KeyShortcut("+")
        case .zoomOut: KeyShortcut("-")
        case .actualSize: KeyShortcut("0")
        case .toggleSidebar: KeyShortcut("s")
        case .toggleLayout: KeyShortcut("s", [.command, .shift])
        case .showDownloads: KeyShortcut("l", [.command, .option])
        case .newSpace: KeyShortcut("n", [.command, .shift])
        case .nextSpace: KeyShortcut("right", [.command, .option])
        case .previousSpace: KeyShortcut("left", [.command, .option])
        case .showHistory: KeyShortcut("y")
        case .bookmarkPage: KeyShortcut("d", [.command, .shift])
        case .showBookmarks: KeyShortcut("b", [.command, .option])
        case .showInspector: KeyShortcut("i", [.command, .option])
        case .inspectElement: KeyShortcut("c", [.command, .option])
        case .showConsole: KeyShortcut("j", [.command, .option])
        case .showPageSource: KeyShortcut("u", [.command, .option])
        case .clearHistory, .showElements: nil
        }
    }
}
