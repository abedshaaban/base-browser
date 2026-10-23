import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
            SpacesSettingsView()
                .tabItem { Label("Spaces", systemImage: "square.stack") }
            ProfilesSettingsView()
                .tabItem { Label("Profiles", systemImage: "person.2") }
            PrivacySettingsView()
                .tabItem { Label("Privacy", systemImage: "hand.raised") }
            CookieImportView()
                .tabItem { Label("Import", systemImage: "square.and.arrow.down") }
            ExtensionsSettingsView()
                .tabItem { Label("Extensions", systemImage: "puzzlepiece.extension") }
        }
        .frame(width: 600, height: 460)
    }
}
