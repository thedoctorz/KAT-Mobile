import SwiftUI

/// A captured signal opened up: its decoded fields, key recovery, and transmit (replay, next code,
/// or a specific button) through a connected Flipper. This is the iOS counterpart of the Android
/// app's analysis + transmit flow, driven entirely by the Rust core over the C ABI.
struct DecodeDetailView: View {
    let title: String
    let frequency: UInt32
    let modulation: String
    let pulses: [Int32]
    @ObservedObject var flipper: FlipperBluetooth

    /// The frame we act on. Starts as the capture's best decode; key recovery may replace it with a
    /// recovered (plain, encoder-capable) version.
    @State private var working: Decode
    @State private var actions: TxActions?
    @State private var keyResult: KeySearchResult?
    @State private var keySearching = false
    @State private var lastPlan: TxPlan?
    @State private var note: String?

    /// From a live capture.
    init(capture: Capture, flipper: FlipperBluetooth) {
        let best = capture.protocols.first(where: { $0.integrity.contains("OK") }) ?? capture.protocols.first
        self.init(title: capture.title, frequency: capture.frequency, modulation: capture.modulation,
                  pulses: capture.pulses, decode: best?.decode ?? capture.protocols.first!.decode, flipper: flipper)
    }

    /// From any decoded frame (e.g. an imported `.sub`/`.fob`/hex), with whatever context we have.
    init(title: String, frequency: UInt32, modulation: String, pulses: [Int32], decode: Decode,
         flipper: FlipperBluetooth) {
        self.title = title
        self.frequency = frequency
        self.modulation = modulation
        self.pulses = pulses
        self.flipper = flipper
        _working = State(initialValue: decode)
    }

    var body: some View {
        List {
            fieldsSection
            keySection
            transmitSection
            if let plan = lastPlan { planSection(plan) }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if actions == nil { actions = KatCore.txActions(for: working) } }
    }

    // MARK: Decoded fields

    private var fieldsSection: some View {
        Section("Decoded") {
            LabeledContent("Protocol", value: working.protocol)
            LabeledContent("Frequency", value: String(format: "%.3f MHz", Double(frequency) / 1_000_000))
            LabeledContent("Modulation", value: modulation)
            LabeledContent("Bits", value: "\(working.bits)")
            if let s = working.serial { LabeledContent("Serial", value: String(format: "0x%08X", s)) }
            if let b = working.button { LabeledContent("Button", value: String(format: "0x%02X", b)) }
            if let c = working.counter { LabeledContent("Counter", value: "\(c)") }
            LabeledContent("Checksum", value: working.crc_valid ? "valid" : "—")
            if let extra = working.extra, !extra.isEmpty { LabeledContent("Detail", value: extra) }
            LabeledContent("Data", value: working.data).font(.system(.footnote, design: .monospaced))
        }
    }

    // MARK: Key recovery

    @ViewBuilder private var keySection: some View {
        Section("Key") {
            if actions?.key_known == true {
                Label("Key already known — this capture can be re-encoded.", systemImage: "checkmark.seal")
                    .foregroundStyle(.secondary)
            } else if working.key_search == true {
                Button {
                    keySearching = true
                    note = nil
                    let target = working
                    Task.detached {
                        let r = KatCore.keySearch(for: target)
                        await MainActor.run {
                            keySearching = false
                            keyResult = r
                            if r?.result == "recovered", let d = r?.decode {
                                working = d
                                actions = KatCore.txActions(for: d)
                            }
                        }
                    }
                } label: {
                    if keySearching { HStack { ProgressView(); Text("Searching…") } }
                    else { Label("Recover key", systemImage: "key.horizontal") }
                }
                .disabled(keySearching)
                if let r = keyResult { keyResultRow(r) }
            } else {
                Text("No key search applies to this protocol.").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func keyResultRow(_ r: KeySearchResult) -> some View {
        switch r.result {
        case "recovered":
            Label("Key recovered\(r.label.map { " (\($0))" } ?? "").", systemImage: "key.fill")
                .foregroundStyle(.green)
        case "not_found":
            Label("No key found\(r.label.map { " (\($0))" } ?? "").", systemImage: "xmark.circle")
                .foregroundStyle(.orange)
        case "not_needed":
            Label("No key needed.", systemImage: "checkmark").foregroundStyle(.secondary)
        default:
            Label("Search did not complete.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }
    }

    // MARK: Transmit

    @ViewBuilder private var transmitSection: some View {
        Section {
            if let a = actions, a.encodes || a.rebuilds_replay || !pulses.isEmpty {
                if a.gate {
                    txButton("Send next code", systemImage: "arrow.forward.circle") { transmit(action: "next") }
                }
                ForEach(a.buttons) { b in
                    txButton(b.label, systemImage: "button.programmable") { transmit(action: "button", button: b.code) }
                }
                if !a.gate && a.buttons.isEmpty && a.encodes {
                    txButton("Send captured code", systemImage: "arrow.forward.circle") { transmit(action: "next") }
                }
                if !pulses.isEmpty {
                    txButton("Replay recording", systemImage: "arrow.uturn.forward") { transmit(action: "replay") }
                }
            } else {
                Text("This capture cannot be re-transmitted.").foregroundStyle(.secondary)
            }
        } header: {
            Text("Transmit")
        } footer: {
            if case .connected = flipper.state {
                Text("Sends through the connected Flipper on \(String(format: "%.3f MHz", Double(frequency) / 1_000_000)).")
            } else {
                Text("Connect a Flipper on the Flipper tab to send. Until then, a plan is shown.")
            }
            if let note { Text(note).foregroundStyle(.orange) }
        }
    }

    private func txButton(_ title: String, systemImage: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Label(title, systemImage: systemImage) }
    }

    private func transmit(action: String, button: UInt8? = nil) {
        note = nil
        guard let plan = KatCore.txPlan(decode: working, pulses: pulses, frequency: frequency,
                                        received: modulation, action: action, button: button) else {
            note = "Could not build a transmission for this capture."
            return
        }
        lastPlan = plan
        if case .connected = flipper.state {
            flipper.transmit(pulses: plan.pulses, frequency: plan.frequency, fsk: plan.fsk, deviationHz: plan.deviation_hz)
            note = "Sent \(plan.preset) · \(plan.pulses.count) edges · \(plan.air_us) µs on air."
            // A rolling code advances: keep the post-send decode so the next press is the code after.
            if let sent = plan.sent { working = sent; actions = KatCore.txActions(for: sent) }
        }
    }

    private func planSection(_ plan: TxPlan) -> some View {
        Section("Last plan") {
            LabeledContent("Preset", value: plan.preset)
            LabeledContent("Modulation", value: plan.modulation)
            if let label = plan.button_label { LabeledContent("Button", value: label) }
            LabeledContent("Edges", value: "\(plan.pulses.count)")
            LabeledContent("Air time", value: "\(plan.air_us) µs")
        }
    }
}
