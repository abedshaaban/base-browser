import SwiftUI

/// The ⌘T / ⌘L floating command bar, plus the history sheet and transient toasts.
struct CommandBarOverlay: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        @Bindable var store = store
        ZStack {
            if store.commandBar.isPresented {
                CommandBarPanel(store: store, mode: store.commandBar.mode)
                    .id(store.commandBar.presentationID)
                    .transition(.opacity.animation(.easeOut(duration: 0.08)))
            }
        }
        .overlay(alignment: .top) {
            if let toast = store.commandBar.toast {
                Label(toast.message, systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
                    .padding(.top, 20)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .sheet(isPresented: $store.commandBar.isHistoryPresented) {
            HistoryView().environment(store)
        }
    }
}

private struct CommandBarPanel: View {
    @Environment(\.openSettings) private var openSettings
    @State private var model: CommandBarModel
    private let store: BrowserStore

    init(store: BrowserStore, mode: CommandBarState.Mode) {
        self.store = store
        _model = State(initialValue: CommandBarModel(store: store, mode: mode))
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                Color.black.opacity(0.18)
                    .contentShape(Rectangle())
                    .onTapGesture { model.cancel() }

                panel
                    .frame(width: min(640, geometry.size.width - 48))
                    .padding(.top, max(40, geometry.size.height * 0.16))
            }
        }
        .onAppear {
            model.start(actions: CommandBarAction.standard(store: store) { openSettings() })
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: model.mode == .newTab ? "magnifyingglass" : "globe")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
                CommandBarTextField(model: model)
            }
            .padding(.horizontal, 16)
            .frame(height: 52)

            if !model.items.isEmpty {
                Divider()
                VStack(spacing: 2) {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                        CommandBarRow(item: item, isSelected: index == model.selection)
                            .onHover { if $0 { model.selection = index } }
                            .onTapGesture { model.activate(index) }
                    }
                }
                .padding(6)
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.3), radius: 30, y: 14)
    }
}

private struct CommandBarRow: View {
    let item: CommandBarItem
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 16, height: 16)
            Text(title).lineLimit(1)
            if let subtitle {
                Text(subtitle).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            if let trailing {
                Text(trailing).font(.callout).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(isSelected ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
    }

    @ViewBuilder private var icon: some View {
        switch item {
        case .tab(let tab, _):
            FaviconView(tab: tab)
        case .open(let url, _):
            favicon(for: url, fallback: "globe")
        case .history(let entry):
            favicon(for: entry.url, fallback: "clock")
        case .search:
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        case .command(let action):
            Image(systemName: action.icon).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func favicon(for url: URL, fallback: String) -> some View {
        if let image = FaviconLoader.shared.cached(for: url) {
            Image(nsImage: image).resizable().interpolation(.high)
        } else {
            Image(systemName: fallback).foregroundStyle(.secondary)
        }
    }

    private var title: String {
        switch item {
        case .open(_, let text): "Open \(text)"
        case .search(let engine, let text): "Search \(engine.title) for “\(text)”"
        case .tab(let tab, _): tab.displayTitle
        case .history(let entry): entry.displayTitle
        case .command(let action): action.title
        }
    }

    private var subtitle: String? {
        switch item {
        case .tab(let tab, _): tab.url.map(Self.shortURL)
        case .history(let entry): entry.title.isEmpty ? nil : Self.shortURL(entry.url)
        default: nil
        }
    }

    private var trailing: String? {
        switch item {
        case .tab(_, let spaceName): "Switch to Tab · \(spaceName)"
        case .command(let action): action.shortcut
        case .open, .search: isSelected ? "⏎" : nil
        case .history: nil
        }
    }

    private static func shortURL(_ url: URL) -> String {
        HistoryStore.stripScheme(url.absoluteString)
    }
}
