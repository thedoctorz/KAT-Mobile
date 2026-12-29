import SwiftUI

/// Decode a frame with no radio attached: paste a Flipper RAW `.sub`, a hex frame, or a KAT `.fob`
/// body and run it through the core's fob decoder. Results open in the same detail view as a live
/// capture, so key recovery and transmit work on them too.
struct AnalyzeView: View {
    @ObservedObject var flipper: FlipperBluetooth
    @State private var text = ""
    @State private var results: [Decoded] = []
    @State private var decoded = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 140)
                        .font(.system(.footnote, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button {
                        results = KatCore.fobDecode(text)
                        decoded = true
                    } label: { Label("Decode", systemImage: "waveform.badge.magnifyingglass") }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("Paste a signal")
                } footer: {
                    Text("A Flipper RAW .sub file's contents, a KAT .fob body, or a raw hex frame.")
                }

                if decoded {
                    Section(results.isEmpty ? "No match" : "Decoded (\(results.count))") {
                        if results.isEmpty {
                            Text("No protocol read this frame.").foregroundStyle(.secondary)
                        }
                        ForEach(results) { d in
                            NavigationLink {
                                DecodeDetailView(title: d.name, frequency: 433_920_000, modulation: "AM",
                                                 pulses: [], decode: d.decode, flipper: flipper)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(d.name).font(.headline)
                                    Text("\(d.bits) bits · \(d.integrity)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Analyze")
        }
    }
}
