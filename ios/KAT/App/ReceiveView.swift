import SwiftUI

struct ReceiveView: View {
    @ObservedObject var receiver: NetRFReceiver
    @ObservedObject var flipper: FlipperBluetooth
    @ObservedObject var settings: KatSettings
    @State private var selfTest: SelfTest.Result?
    @State private var freqMHz = "433.92"

    var body: some View {
        NavigationStack {
            List {
                Section("HackRF over NetRF (USB-C)") {
                    HStack {
                        TextField("Frequency (MHz)", text: $freqMHz)
                            .keyboardType(.decimalPad)
                        Button("Tune") { if let hz = mhz(freqMHz) { receiver.tune(to: hz) } }
                            .buttonStyle(.bordered)
                            .disabled(receiver.state != .receiving)
                    }
                    Picker("Demod", selection: $receiver.fm) {
                        Text("AM / OOK").tag(false)
                        Text("FM / 2-FSK").tag(true)
                    }
                    .pickerStyle(.segmented)

                    statusRow
                    if receiver.state == .receiving { powerMeter }

                    switch receiver.state {
                    case .receiving:
                        Button(role: .destructive) { receiver.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                    case .connecting:
                        HStack { ProgressView(); Text("Connecting…") }
                    default:
                        Button { settings.apply(to: receiver); if let hz = mhz(freqMHz) { receiver.frequencyHz = hz }; receiver.start() } label: {
                            Label("Start receiving", systemImage: "play.fill")
                        }
                    }
                }

                Section {
                    Toggle(isOn: Binding(get: { receiver.hopping },
                                         set: { $0 ? receiver.startHopping() : receiver.stopHopping() })) {
                        Label("Sweep bands", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .disabled(receiver.state != .receiving)
                    if receiver.hopping {
                        LabeledContent("Now on",
                                       value: String(format: "%.3f MHz", Double(receiver.hopSet[receiver.hopIndex % receiver.hopSet.count]) / 1e6))
                    }
                    Stepper("Dwell \(receiver.dwellMs) ms", value: $receiver.dwellMs, in: 250...5000, step: 250)
                } header: { Text("Frequency hopping") }
                footer: { Text("Cycles the common car, gate and sensor bands when you don't know a remote's frequency.") }

                if let stats = receiver.stats, receiver.state == .receiving {
                    Section("Link") {
                        LabeledContent("Dropped packets", value: "\(stats.droppedPackets)")
                        LabeledContent("Radio shortfalls", value: "\(stats.radioShortfalls)")
                    }
                }

                captureSection
                selfTestSection
            }
            .navigationTitle("Receive")
            .toolbar {
                if !receiver.captures.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) { Button("Clear") { receiver.clear() } }
                }
            }
        }
    }

    private var statusRow: some View {
        HStack {
            Circle().fill(statusColor).frame(width: 10, height: 10)
            Text(statusText).font(.subheadline).foregroundStyle(.secondary)
            Spacer()
        }
    }

    private var powerMeter: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(receiver.signalActive ? "Signal" : "Quiet").font(.caption).bold()
                    .foregroundStyle(receiver.signalActive ? .green : .secondary)
                Spacer()
                Text(String(format: "%.0f dB", receiver.powerDb)).font(.caption.monospaced())
            }
            GeometryReader { geo in
                let frac = max(0, min(1, (Double(receiver.powerDb) + 100) / 106))
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(receiver.signalActive ? Color.green : Color.blue)
                        .frame(width: geo.size.width * frac)
                }
            }
            .frame(height: 8)
        }
    }

    @ViewBuilder private var captureSection: some View {
        if receiver.captures.isEmpty {
            Section("Captures") {
                Text("Captured key fobs, gates and sensors will appear here.")
                    .foregroundStyle(.secondary).font(.footnote)
            }
        } else {
            Section("Captures (\(receiver.captures.count))") {
                ForEach(receiver.captures) { cap in
                    NavigationLink { DecodeDetailView(capture: cap, flipper: flipper) } label: { CaptureRow(capture: cap) }
                }
            }
        }
    }

    private var selfTestSection: some View {
        Section("Core self-test") {
            Button { selfTest = SelfTest.run() } label: { Label("Run core self-test", systemImage: "checkmark.seal") }
            if let r = selfTest {
                Label(r.summary, systemImage: r.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(r.ok ? .green : .red).font(.footnote)
            }
            Text("Decodes a synthetic Princeton signal through the Rust core — no radio needed.")
                .foregroundStyle(.secondary).font(.caption)
        }
    }

    private var statusColor: Color {
        switch receiver.state {
        case .receiving: return .green
        case .connecting: return .orange
        case .failed: return .red
        case .idle: return .gray
        }
    }

    private var statusText: String {
        switch receiver.state {
        case .idle: return "Not connected"
        case .connecting: return "Connecting to \(receiver.deviceIP)…"
        case .receiving: return "Receiving at \(String(format: "%.3f", Double(receiver.frequencyHz) / 1e6)) MHz"
        case .failed(let m): return m
        }
    }

    private func mhz(_ s: String) -> UInt32? {
        guard let v = Double(s), v > 0, v < 7250 else { return nil }
        return UInt32(v * 1_000_000)
    }
}

struct CaptureRow: View {
    let capture: Capture
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(capture.title).font(.headline)
                Spacer()
                Text(capture.modulation).font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
            }
            if let best = capture.protocols.first {
                Text(best.integrity).font(.caption).foregroundStyle(.secondary)
            }
            Text("\(capture.pulseCount) pulses · SNR \(String(format: "%.1f", capture.snrDb)) dB · \(capture.time.formatted(date: .omitted, time: .standard))")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}
