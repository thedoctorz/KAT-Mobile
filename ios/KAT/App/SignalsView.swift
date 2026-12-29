import SwiftUI

/// The saved signal library: distinct presets heard, newest first, each with its repeat count, as
/// the Android app's Signals list. Tapping one opens the same detail view as a live capture (so key
/// recovery and transmit work), and each can be shared as a Flipper RAW `.sub`.
struct SignalsView: View {
    @ObservedObject var store: SignalStore
    @ObservedObject var flipper: FlipperBluetooth

    var body: some View {
        NavigationStack {
            List {
                if store.signals.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "tray").font(.largeTitle).foregroundStyle(.secondary)
                        Text("No signals yet").font(.headline)
                        Text("Received key fobs, gates and sensors are saved here, grouped by signal.")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 40)
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(store.signals) { sig in
                        NavigationLink {
                            DecodeDetailView(title: sig.title, frequency: sig.frequency, modulation: sig.modulation,
                                             pulses: sig.pulses, decode: sig.decode, flipper: flipper)
                        } label: { row(sig) }
                        .swipeActions {
                            Button(role: .destructive) { store.delete(sig) } label: { Label("Delete", systemImage: "trash") }
                            if let sub = SubFile.make(from: sig) {
                                ShareLink(item: sub) { Label("Share", systemImage: "square.and.arrow.up") }.tint(.blue)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Signals")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Clear", role: .destructive) { store.clear() }.disabled(store.signals.isEmpty)
                }
            }
        }
    }

    private func row(_ sig: StoredSignal) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(sig.title).font(.headline)
                Spacer()
                if sig.repeats > 1 {
                    Text("×\(sig.repeats)").font(.caption.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.tint.opacity(0.15), in: Capsule())
                }
                Text(sig.modulation).font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
            }
            Text("\(String(format: "%.3f MHz", Double(sig.frequency) / 1_000_000)) · \(sig.bits) bits · \(sig.integrity)")
                .font(.caption).foregroundStyle(.secondary)
            Text(sig.lastSeen.formatted(date: .abbreviated, time: .shortened))
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Writes a signal as a Flipper RAW `.sub` into a temp file for ShareLink. The preset is chosen the
/// way desktop KAT exports: an FM protocol never goes out as OOK.
enum SubFile {
    static func make(from sig: StoredSignal) -> URL? {
        guard !sig.pulses.isEmpty else { return nil }
        let fm = sig.modulation == "FM"
        let preset = fm ? "FuriHalSubGhzPreset2FSKDev476Async" : "FuriHalSubGhzPresetOok650Async"
        let raw = sig.pulses.map(String.init).joined(separator: " ")
        let text = """
        Filetype: Flipper SubGhz RAW File
        Version: 1
        Frequency: \(sig.frequency)
        Preset: \(preset)
        Protocol: RAW
        RAW_Data: \(raw)

        """
        let safe = sig.title.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe)-\(sig.id.uuidString.prefix(8)).sub")
        do { try text.write(to: url, atomically: true, encoding: .utf8); return url } catch { return nil }
    }
}
