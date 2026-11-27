import AppKit
import SwiftUI

/// The space's name, under the favorites. Clicking it folds the space's pinned list away or opens it
/// again, as in Arc: a chevron stands in for the icon under the pointer to say so, and stays while
/// the list is folded. The "•••" at its end (and a right-click) has the space's menu; Rename Space
/// edits the name right here, and Change Icon… opens the icon picker by it.
struct SpaceHeader: View {
    let space: Space
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state
    @Environment(\.sidebarLook) private var look
    @State private var isHovered = false
    @State private var draftName = ""
    @FocusState private var isNameFocused: Bool

    var body: some View {
        let isRenaming = state.renamingSpaceID == space.id
        // Under a held tab the name is the end of the favorites, not a button.
        let showsHover = isHovered && !state.drag.isActive
        let showsChevron = (showsHover || space.isPinnedListCollapsed) && !isRenaming
        HStack(spacing: 0) {
            // Only this part folds the list: the "•••" beside it is a target of its own.
            HStack(spacing: 6) {
                ZStack {
                    SpaceIconView(icon: space.icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(look.showsAccent(space.colorHex) ? AnyShapeStyle(Color(hex: space.colorHex)) : AnyShapeStyle(.primary))
                        .opacity(showsChevron ? 0 : 1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(space.isPinnedListCollapsed ? 0 : 90))
                        .opacity(showsChevron ? 1 : 0)
                }
                .frame(width: 14)
                .animation(.easeOut(duration: 0.12), value: showsChevron)
                if isRenaming {
                    TextField("Space Name", text: $draftName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .focused($isNameFocused)
                        .onSubmit(finishRenaming)
                        .onExitCommand { state.renamingSpaceID = nil }
                        .onAppear(perform: beginRenaming)
                        .onChange(of: isNameFocused) { _, focused in
                            if !focused { finishRenaming() }
                        }
                } else {
                    Text(space.name.isEmpty ? "Untitled Space" : space.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: clicked)
            // The name being edited shows the text cursor, as any text field does.
            .pointerStyle(isRenaming ? nil : .link)
            .accessibilityElement(children: isRenaming ? .contain : .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(space.name.isEmpty ? "Untitled Space" : space.name)
            .accessibilityValue(space.isPinnedListCollapsed ? "collapsed" : "expanded")
            .accessibilityAction { toggle() }

            SpaceHeaderMenuButton(space: space)
                .opacity(showsHover && !isRenaming ? 1 : 0)
                .allowsHitTesting(showsHover && !isRenaming)
                .animation(.easeOut(duration: 0.12), value: showsHover)
        }
        .padding(.leading, 6)
        .padding(.top, 2)
        .padding(.bottom, 4)
        .onHover { isHovered = $0 }
        .popover(isPresented: isChangingIcon, arrowEdge: .trailing) {
            SpaceIconPopover(space: space)
                .systemAppearance()
        }
        // On a view of its own: one view showing two pop-overs is unreliable.
        .background {
            Color.clear.popover(isPresented: isChangingColor, arrowEdge: .trailing) {
                SpaceColorPopover(space: space)
                    .systemAppearance()
            }
        }
    }

    /// Like a folder row: every click folds or opens at once, rather than waiting to see whether a
    /// second click follows. The second click of a double-click undoes the first and starts renaming.
    private func clicked() {
        guard state.renamingSpaceID != space.id else { return }
        toggle()
        if NSApp.currentEvent?.clickCount == 2 { state.renamingSpaceID = space.id }
    }

    private func toggle() {
        withAnimation(.snappy(duration: 0.25)) { store.togglePinnedListCollapsed(in: space) }
    }

    private func beginRenaming() {
        draftName = space.name
        // The field takes the keyboard once it is in the window.
        DispatchQueue.main.async { isNameFocused = true }
    }

    private func finishRenaming() {
        guard state.renamingSpaceID == space.id else { return }
        store.renameSpace(space, to: draftName)
        state.renamingSpaceID = nil
    }

    private var isChangingIcon: Binding<Bool> {
        Binding(get: { state.changingIconSpaceID == space.id }, set: { if !$0 { state.changingIconSpaceID = nil } })
    }

    private var isChangingColor: Binding<Bool> {
        Binding(get: { state.changingColorSpaceID == space.id }, set: { if !$0 { state.changingColorSpaceID = nil } })
    }
}

/// The "•••" at the end of the space's name: the same menu as a right-click there.
private struct SpaceHeaderMenuButton: View {
    let space: Space
    @State private var isHovered = false

    var body: some View {
        Menu {
            SpaceMenuItems(space: space, inList: true).systemAppearance()
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 20)
                // As the sidebar's row buttons (the ×) show they are a target of their own.
                .background(RoundedRectangle(cornerRadius: 5).fill(.primary.opacity(isHovered ? 0.09 : 0)))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovered = $0 }
        .help("Space Options")
        .accessibilityLabel("Space Options")
    }
}

/// Change Icon…: the space's icon picker, by its name. Each pick applies at once.
private struct SpaceIconPopover: View {
    let space: Space
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state

    var body: some View {
        let icon = Binding(get: { space.icon }, set: { icon in store.updateSpace(space) { $0.icon = icon } })
        SpaceIconPicker(icon: icon, color: Color(hex: space.colorHex), focusesEmojiField: true) {
            state.changingIconSpaceID = nil
        }
        .padding(14)
        .frame(width: 320)
    }
}

/// Change Color…: the space's color picker, by its name. The window takes each change at once.
private struct SpaceColorPopover: View {
    let space: Space
    @Environment(BrowserStore.self) private var store

    var body: some View {
        SpaceColorPicker(theme: Binding(get: { space.theme }, set: { theme in store.updateSpace(space) { $0.theme = theme } }))
        .padding(16)
        .frame(width: 320)
    }
}

/// The line above "New Tab". Near it, "Clear" shows at its end, the line making room: it closes the
/// space's regular tabs, which can be reopened like any closed tab. The row keeps its height with or
/// without the button, so nothing below moves when the pointer comes by.
struct SidebarTabsDivider: View {
    let space: Space
    @Environment(BrowserStore.self) private var store
    @Environment(SidebarState.self) private var state
    @State private var isHovered = false

    var body: some View {
        // Not under a held tab: the line is where it pins or unpins, not a button to aim for.
        let showsClear = isHovered && !space.tabs.isEmpty && !state.drag.isActive
        HStack(spacing: 6) {
            Rectangle()
                .fill(.primary.opacity(0.1))
                .frame(height: 1)
            if showsClear {
                SidebarClearButton {
                    withAnimation(.snappy(duration: 0.25)) { store.clearTabs(in: space) }
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 20)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: showsClear)
    }
}

private struct SidebarClearButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "arrow.down")
                    .font(.system(size: 8, weight: .bold))
                Text("Clear")
                    .font(.system(size: 11, weight: .medium))
            }
            .padding(.horizontal, 5)
            .frame(height: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarRowButtonStyle(isHovered: isHovered))
        .foregroundStyle(.secondary)
        .onHover { isHovered = $0 }
        .help("Close this space’s tabs that aren’t pinned")
    }
}
