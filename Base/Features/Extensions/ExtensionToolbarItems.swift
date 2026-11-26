import SwiftUI
import WebKit

/// Extension action buttons shown next to the address field in both layouts.
struct ExtensionToolbarItems: View {
    static let overflowAnchorKey = "overflow"
    private static let maxVisible = 4

    @Environment(BrowserStore.self) private var store

    var body: some View {
        let tab = store.selectedTab
        // Extensions aren't loaded in private windows.
        let items = store.isPrivate ? [] : ExtensionHost.shared.actionItems(for: tab)
        if !items.isEmpty {
            let overflow = items.count > Self.maxVisible
            let visible = overflow ? Array(items.prefix(Self.maxVisible - 1)) : items
            HStack(spacing: 2) {
                ForEach(visible) { item in
                    ExtensionActionButton(item: item, tab: tab)
                }
                if overflow {
                    Menu {
                        ForEach(items.dropFirst(visible.count)) { item in
                            Button {
                                ExtensionHost.shared.performAction(item, tab: tab, anchorKey: Self.overflowAnchorKey)
                            } label: {
                                Label {
                                    Text(item.action.label)
                                } icon: {
                                    if let icon = item.action.icon(for: CGSize(width: 16, height: 16)) { Image(nsImage: icon) }
                                }
                            }
                            .disabled(!item.action.isEnabled)
                        }
                    } label: {
                        Image(systemName: "puzzlepiece.extension")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("More Extensions")
                    .background(ExtensionAnchor(key: Self.overflowAnchorKey))
                }
            }
        }
    }
}

private struct ExtensionActionButton: View {
    let item: ExtensionHost.ActionItem
    let tab: Tab?

    var body: some View {
        let action = item.action
        Button {
            ExtensionHost.shared.performAction(item, tab: tab, anchorKey: item.context.uniqueIdentifier)
        } label: {
            Group {
                if let icon = action.icon(for: CGSize(width: 16, height: 16)) {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary)
                }
            }
            .frame(width: 16, height: 16)
            .overlay(alignment: .bottomTrailing) {
                if !action.badgeText.isEmpty {
                    Text(action.badgeText)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 2)
                        .background(Color.red, in: Capsule())
                        .offset(x: 5, y: 4)
                        .fixedSize()
                }
            }
            .padding(2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(action.isEnabled ? 1 : 0.4)
        .help(action.label)
        .background(ExtensionAnchor(key: item.context.uniqueIdentifier))
    }
}

/// Invisible view registered with the host so action popovers can anchor to the clicked button.
private struct ExtensionAnchor: NSViewRepresentable {
    let key: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        ExtensionHost.shared.registerAnchor(view, key: key)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        ExtensionHost.shared.registerAnchor(view, key: key)
    }
}
