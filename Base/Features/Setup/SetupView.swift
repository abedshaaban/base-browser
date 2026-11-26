import SwiftUI

/// The setup assistant: shown once on first launch, and any time from Base → Set Up Base…
/// Four short steps — welcome, import from another browser, a few preferences, done — all skippable.
struct SetupView: View {
    enum Step: Int, CaseIterable {
        case welcome, importData, preferences, done
    }

    @Environment(BrowserStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(DefaultsKey.searchEngine) private var searchEngine = SearchEngine.google.rawValue
    @State private var step = Step.welcome
    @State private var importModel = BrowserImportModel()
    @State private var isDefaultBrowser = false

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case .welcome: welcome
                case .importData: importData
                case .preferences: preferences
                case .done: done
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 32)
            .padding(.top, 28)

            Divider()
            footer
        }
        .frame(width: 600, height: 580)
        .onAppear { isDefaultBrowser = store.isDefaultBrowser }
        // However the assistant is closed, it doesn't come back on its own.
        .onDisappear { UserDefaults.standard.set(true, forKey: DefaultsKey.setupCompleted) }
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .padding(.top, 24)
            Text("Welcome to Base").font(.largeTitle.weight(.semibold))
            Text("A fast, simple browser. Let’s bring your things over and set a few preferences — it takes a minute.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            VStack(alignment: .leading, spacing: 14) {
                highlight("square.and.arrow.down", "Import from your old browser", "Bookmarks, history and the logins you’re signed in to.")
                highlight("square.stack", "Spaces keep things apart", "Work and personal tabs, each with their own cookies.")
                highlight("command", "Everything from the keyboard", "One bar to open pages, switch tabs and run commands.")
            }
            .padding(.top, 10)
        }
    }

    private var importData: some View {
        VStack(alignment: .leading, spacing: 12) {
            header("Import from another browser", "Pick the browser you’ve been using and what to bring over. Nothing is removed from it.")
            BrowserImportView(model: importModel, showsOptions: false)
        }
    }

    private var preferences: some View {
        @Bindable var store = store
        return VStack(alignment: .leading, spacing: 12) {
            header("Make it yours", "You can change all of this later in Settings.")
            Form {
                Picker("Tabs", selection: $store.layoutMode) {
                    ForEach(LayoutMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Search engine", selection: $searchEngine) {
                    ForEach(SearchEngine.allCases) { Text($0.title).tag($0.rawValue) }
                }
                LabeledContent("Default browser") {
                    if isDefaultBrowser {
                        Label("Base is your default browser", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                    } else {
                        Button("Make Base the Default…") {
                            Task {
                                await store.requestDefaultBrowser()
                                isDefaultBrowser = store.isDefaultBrowser
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
        }
    }

    private var done: some View {
        let keys = ShortcutMap.current
        return VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.green)
                .padding(.top, 20)
            Text("You’re all set").font(.largeTitle.weight(.semibold))
            VStack(alignment: .leading, spacing: 14) {
                tip(keys[.newTab]?.display, "New tab", "Type an address, a search, a bookmark or a command.")
                tip(keys[.openLocation]?.display, "Go somewhere else", "Edit the address of the page you’re on.")
                tip(keys[.showBookmarks]?.display, "Bookmarks", "Everything you imported is under the Bookmarks menu too.")
                tip("⌘,", "Settings", "Change any keyboard shortcut under Shortcuts.")
            }
            .padding(.top, 8)
        }
    }

    // MARK: Pieces

    private var footer: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(Step.allCases, id: \.self) { item in
                    Circle()
                        .fill(item == step ? Color.accentColor : Color.secondary.opacity(0.3))
                        .frame(width: 7, height: 7)
                }
            }
            .accessibilityLabel("Step \(step.rawValue + 1) of \(Step.allCases.count)")
            Spacer()
            if step == .welcome {
                Button("Skip Setup") { dismiss() }
            } else {
                Button("Back") { move(-1) }
                    .disabled(importModel.isRunning)
            }
            Button(primaryTitle) {
                if step == .done { dismiss() } else { move(1) }
            }
            .keyboardShortcut(step == .importData ? nil : .defaultAction)
            .disabled(importModel.isRunning)
            .accessibilityIdentifier("setup-primary")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var primaryTitle: String {
        switch step {
        case .welcome: "Get Started"
        case .importData: importModel.importedSomething ? "Continue" : "Skip This Step"
        case .preferences: "Continue"
        case .done: "Start Browsing"
        }
    }

    private func move(_ offset: Int) {
        if let next = Step(rawValue: step.rawValue + offset) { step = next }
    }

    private func header(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title2.weight(.semibold))
            Text(subtitle).foregroundStyle(.secondary)
        }
    }

    private func highlight(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(text).foregroundStyle(.secondary).font(.callout)
            }
        }
    }

    private func tip(_ keys: String?, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(keys ?? "—")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .frame(width: 56)
                .padding(.vertical, 3)
                .background(.quaternary.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(text).foregroundStyle(.secondary).font(.callout)
            }
        }
    }
}

extension BrowserStore {
    /// Opens the assistant by itself the first time the app runs with a real profile.
    func presentSetupIfFirstRun(defaults: UserDefaults = .standard, isTestRun: Bool = AppPaths.isRunningTests) {
        guard !isPrivate, !isTestRun, !defaults.bool(forKey: DefaultsKey.setupCompleted) else { return }
        isSetupPresented = true
    }
}
