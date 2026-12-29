import SwiftUI

struct AboutView: View {
    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("KAT core", value: KatCore.version)
                    LabeledContent("Edition", value: "iOS (native)")
                }
                Section("Radios") {
                    row("HackRF (One / Pro)", "USB-C via NetRF — receive, spectrum, key recovery", "antenna.radiowaves.left.and.right")
                    row("Flipper Zero", "Bluetooth companion — receive and transmit", "dot.radiowaves.up.forward")
                    row("RTL-SDR", "Not available on iOS (cannot present as a network device)", "xmark.circle")
                }
                Section {
                    Text("KAT Mobile for iOS runs KAT's own Rust signal core — the decoders, encoders and key-recovery engines — behind a native SwiftUI interface. A HackRF running NetRF firmware appears to iPhone as a USB-C network adapter, so the app reaches it over plain sockets without a USB driver.")
                        .font(.footnote).foregroundStyle(.secondary)
                } header: { Text("How it works") }
                Section {
                    Text("Use only on systems and vehicles you own or are explicitly authorized to test.")
                        .font(.footnote).foregroundStyle(.secondary)
                } header: { Text("Legal") }
            }
            .navigationTitle("About")
        }
    }

    private func row(_ title: String, _ subtitle: String, _ icon: String) -> some View {
        HStack(alignment: .top) {
            Image(systemName: icon).frame(width: 24).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
