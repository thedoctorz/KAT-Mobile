import SwiftUI

/// The "More" tab: protocols, settings and about, so the tab bar keeps five primary entries.
struct MoreView: View {
    @ObservedObject var settings: KatSettings

    var body: some View {
        NavigationStack {
            List {
                NavigationLink { CatalogView() } label: { Label("Protocols", systemImage: "list.bullet") }
                NavigationLink { SettingsView(settings: settings) } label: { Label("Settings", systemImage: "gearshape") }
                NavigationLink { AboutView() } label: { Label("About", systemImage: "info.circle") }
            }
            .navigationTitle("More")
        }
    }
}
