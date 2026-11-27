import SwiftUI

/// Extension buttons shown next to the address field in both layouts: one per running extension
/// with a toolbar button. A click opens its pop-up; Base can't fire an extension's own click
/// handler (Chromium runs extensions outside a Chrome window), so a button without a pop-up offers
/// a menu instead.
struct ExtensionToolbarItems: View {
    private static let maxVisible = 4

    @Environment(BrowserStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @State private var overflowAnchor = ExtensionAnchor.Reference()

    var body: some View {
        // Extensions don't run in private windows.
        let items = store.isPrivate ? [] : ExtensionHost.shared.actionItems()
        if !items.isEmpty {
            let overflow = items.count > Self.maxVisible
            let visible = overflow ? Array(items.prefix(Self.maxVisible - 1)) : items
            HStack(spacing: 2) {
                ForEach(visible) { item in
                    ExtensionActionButton(item: item, manage: manage)
                }
                if overflow {
                    Menu {
                        ForEach(items.dropFirst(visible.count)) { item in
                            overflowEntry(for: item)
                        }
                        .systemAppearance()
                    } label: {
                        Image(systemName: "puzzlepiece.extension")
                    }
                    .menuStyle(.borderlessButton)
                    .pointerStyle(.link)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("More Extensions")
                    .accessibilityLabel("More Extensions")
                    .background(ExtensionAnchor(reference: overflowAnchor))
                }
            }
        }
    }

    /// A pop-up opens under the overflow button; an extension without one gets its menu as a submenu.
    @ViewBuilder
    private func overflowEntry(for item: ExtensionHost.ActionItem) -> some View {
        let label = Label {
            Text(item.name)
        } icon: {
            if let icon = item.icon { Image(nsImage: icon) }
        }
        if item.popupURL != nil {
            Button {
                guard let view = overflowAnchor.view, view.window != nil else { return }
                ExtensionHost.shared.showPopup(for: item, anchor: view, store: store)
            } label: {
                label
            }
        } else {
            Menu {
                Text(ExtensionActionButton.cantOpenNote)
                if item.optionsURL != nil {
                    Button("Options") { ExtensionHost.shared.openOptions(for: item.id, in: store) }
                }
                Button("Remove…") { ExtensionHost.shared.confirmUninstall(item.id) }
            } label: {
                label
            }
        }
    }

    private func manage() {
        SettingsTab.extensions.select()
        openSettings()
    }
}

/// Options, Manage Extensions… and Remove…: the right-click menu of a button.
private struct ExtensionMenuItems: View {
    let item: ExtensionHost.ActionItem
    let store: BrowserStore
    let manage: () -> Void

    var body: some View {
        if item.optionsURL != nil {
            Button("Options") { ExtensionHost.shared.openOptions(for: item.id, in: store) }
        }
        Button("Manage Extensions…", action: manage)
        Divider()
        Button("Remove…") { ExtensionHost.shared.confirmUninstall(item.id) }
    }
}

private struct ExtensionActionButton: View {
    static let cantOpenNote = "Base can’t open this extension from the toolbar"

    let item: ExtensionHost.ActionItem
    let manage: () -> Void
    @Environment(BrowserStore.self) private var store
    @State private var anchor = ExtensionAnchor.Reference()

    var body: some View {
        Button(action: click) {
            Group {
                if let icon = item.icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary)
                }
            }
            .frame(width: 16, height: 16)
            .padding(2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help(item.tooltip)
        .accessibilityLabel(item.tooltip)
        .background(ExtensionAnchor(reference: anchor))
        .contextMenu { ExtensionMenuItems(item: item, store: store, manage: manage).systemAppearance() }
    }

    private func click() {
        guard let view = anchor.view, view.window != nil else { return }
        if item.popupURL != nil {
            ExtensionHost.shared.showPopup(for: item, anchor: view, store: store)
        } else {
            noPopupMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.maxY + 4), in: view)
        }
    }

    /// Chrome would tell the extension it was clicked; Base can't, so it says so.
    private func noPopupMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let title = NSMenuItem(title: item.name, action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        let note = NSMenuItem(title: Self.cantOpenNote, action: nil, keyEquivalent: "")
        note.isEnabled = false
        menu.addItem(note)
        menu.addItem(.separator())
        let (id, store) = (item.id, store)
        if item.optionsURL != nil {
            menu.addItem(menuItem("Options") { ExtensionHost.shared.openOptions(for: id, in: store) })
        }
        menu.addItem(menuItem("Remove…") { ExtensionHost.shared.confirmUninstall(id) })
        return menu
    }

    private func menuItem(_ title: String, action: @escaping () -> Void) -> NSMenuItem {
        let target = MenuAction(action)
        let item = NSMenuItem(title: title, action: #selector(MenuAction.invoke), keyEquivalent: "")
        item.target = target
        item.representedObject = target
        return item
    }
}

/// An invisible view behind a button, for the pop-up and menu to be anchored to.
private struct ExtensionAnchor: NSViewRepresentable {
    /// Holds the view without SwiftUI redrawing for it.
    final class Reference {
        weak var view: NSView?
    }

    let reference: Reference

    func makeNSView(context: Context) -> NSView {
        let view = FlippedView()
        reference.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        reference.view = view
    }

    /// Measured from the top, so a menu can be placed just under the button.
    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }
}
