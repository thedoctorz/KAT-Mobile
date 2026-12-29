import SwiftUI

@main
struct KATApp: App {
    init() {
        // Point the core at the app's Documents folder for saved/recovered keys, as the Android app
        // uses its files dir.
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        if let docs { KatCore.setConfigDir(docs.path) }
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {
    @StateObject private var receiver = NetRFReceiver()
    @StateObject private var flipper = FlipperBluetooth()

    var body: some View {
        TabView {
            ReceiveView(receiver: receiver, flipper: flipper)
                .tabItem { Label("Receive", systemImage: "antenna.radiowaves.left.and.right") }
            FlipperView(flipper: flipper)
                .tabItem { Label("Flipper", systemImage: "dot.radiowaves.up.forward") }
            AnalyzeView(flipper: flipper)
                .tabItem { Label("Analyze", systemImage: "waveform.badge.magnifyingglass") }
            CatalogView()
                .tabItem { Label("Protocols", systemImage: "list.bullet") }
            AboutView()
                .tabItem { Label("About", systemImage: "info.circle") }
        }
    }
}
