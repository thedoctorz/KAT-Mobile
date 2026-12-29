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
    @StateObject private var store = SignalStore()
    @StateObject private var settings = KatSettings()

    var body: some View {
        TabView {
            ReceiveView(receiver: receiver, flipper: flipper, settings: settings)
                .tabItem { Label("Receive", systemImage: "antenna.radiowaves.left.and.right") }
            SignalsView(store: store, flipper: flipper)
                .tabItem { Label("Signals", systemImage: "square.stack.3d.up") }
            FlipperView(flipper: flipper)
                .tabItem { Label("Flipper", systemImage: "dot.radiowaves.up.forward") }
            AnalyzeView(flipper: flipper)
                .tabItem { Label("Analyze", systemImage: "waveform.badge.magnifyingglass") }
            MoreView(settings: settings)
                .tabItem { Label("More", systemImage: "ellipsis.circle") }
        }
        .onAppear {
            receiver.store = store
            settings.apply(to: receiver)
        }
    }
}
