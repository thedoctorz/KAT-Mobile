import SwiftUI

struct FlipperView: View {
    @ObservedObject var flipper: FlipperBluetooth

    var body: some View {
        NavigationStack {
            List {
                Section {
                    statusRow
                } footer: {
                    Text("The Flipper Zero, running the KAT Pocket Remote companion, is the iOS transmit path (\u{201C}Send next code\u{201D} and replay) and a second receive path — over Bluetooth, since iOS cannot drive the Flipper over USB.")
                }

                switch flipper.state {
                case .connected(let name):
                    Section("Connected") {
                        Label(name, systemImage: "dot.radiowaves.up.forward").foregroundStyle(.green)
                        Button(role: .destructive) { flipper.disconnect() } label: { Text("Disconnect") }
                    }
                case .unauthorized:
                    Section { Text("Bluetooth permission is off. Enable it in Settings to use a Flipper.").foregroundStyle(.secondary) }
                case .poweredOff:
                    Section { Text("Turn on Bluetooth to connect a Flipper.").foregroundStyle(.secondary) }
                default:
                    Section {
                        Button { flipper.startScan() } label: { Label("Scan for Flipper", systemImage: "magnifyingglass") }
                    }
                    if !flipper.discovered.isEmpty {
                        Section("Found") {
                            ForEach(Array(flipper.discovered.sorted { $0.value < $1.value }), id: \.key) { id, name in
                                Button { flipper.connect(id) } label: {
                                    HStack { Text(name); Spacer(); Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
                                }
                            }
                        }
                    }
                }

                if let msg = flipper.lastMessage {
                    Section { Text(msg).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Flipper")
        }
    }

    private var statusRow: some View {
        HStack {
            Circle().fill(color).frame(width: 10, height: 10)
            Text(text).font(.subheadline)
            Spacer()
            if case .scanning = flipper.state { ProgressView() }
        }
    }

    private var color: Color {
        switch flipper.state {
        case .connected: return .green
        case .connecting, .scanning: return .orange
        case .unauthorized, .poweredOff: return .red
        case .ready: return .gray
        }
    }

    private var text: String {
        switch flipper.state {
        case .poweredOff: return "Bluetooth off"
        case .unauthorized: return "Bluetooth not allowed"
        case .ready: return "Ready"
        case .scanning: return "Scanning…"
        case .connecting(let n): return "Connecting to \(n)…"
        case .connected(let n): return "Connected: \(n)"
        }
    }
}
