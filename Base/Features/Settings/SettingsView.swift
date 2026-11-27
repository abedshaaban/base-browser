import SwiftUI

/// The panes of the Settings window. The raw value is saved so the window reopens where it was left.
enum SettingsTab: String {
    case general, spaces, profiles, privacy, shortcuts, cookieImport, extensions

    /// Makes Settings open on this pane (call before opening the window).
    func select() {
        UserDefaults.standard.set(rawValue, forKey: DefaultsKey.settingsTab)
    }
}

struct SettingsView: View {
    @AppStorage(DefaultsKey.settingsTab) private var tab = SettingsTab.general.rawValue

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general.rawValue)
            SpacesSettingsView()
                .tabItem { Label("Spaces", systemImage: "square.stack") }
                .tag(SettingsTab.spaces.rawValue)
            ProfilesSettingsView()
                .tabItem { Label("Profiles", systemImage: "person.2") }
                .tag(SettingsTab.profiles.rawValue)
            PrivacySettingsView()
                .tabItem { Label("Privacy", systemImage: "hand.raised") }
                .tag(SettingsTab.privacy.rawValue)
            ShortcutsSettingsView()
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }
                .tag(SettingsTab.shortcuts.rawValue)
            BrowserImportPane()
                .tabItem { Label("Import", systemImage: "square.and.arrow.down") }
                .tag(SettingsTab.cookieImport.rawValue)
            ExtensionsSettingsView()
                .tabItem { Label("Extensions", systemImage: "puzzlepiece.extension") }
                .tag(SettingsTab.extensions.rawValue)
        }
        .frame(width: 640, height: 500)
        // A pane that no longer exists was open last.
        .onAppear { if SettingsTab(rawValue: tab) == nil { tab = SettingsTab.general.rawValue } }
    }
}
