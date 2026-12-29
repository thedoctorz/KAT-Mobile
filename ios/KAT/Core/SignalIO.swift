// Import and export for the signal library, matching the formats desktop/Android KAT reads and writes:
//   • Flipper RAW `.sub`      — RAW_Data pulse train + Frequency + Preset
//   • `.fob` / hex / pasted   — a decoded frame with no pulse train (identified by the core)
//   • `.katlib.json`          — the whole library, KAT's own interchange format
// A `.sub`/`.fob` is run through the same core decode path as a live capture, so an imported signal
// keeps full key-recovery and transmit behaviour.

import Foundation
import UniformTypeIdentifiers

enum SignalIO {
    /// One parsed `.sub` RAW file.
    struct SubRaw {
        let frequency: UInt32
        let fm: Bool
        let pulses: [Int32]
    }

    /// Parse a Flipper RAW `.sub`. Returns nil when the file carries no RAW_Data (e.g. a protocol-only
    /// `.sub`), so the caller can fall back to the fob decoder.
    static func parseSub(_ text: String) -> SubRaw? {
        var frequency: UInt32 = 433_920_000
        var fm = false
        var raw: [Int32] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            switch key {
            case "Frequency": if let f = UInt32(value) { frequency = f }
            case "Preset", "Custom_preset_name":
                let v = value.uppercased()
                if v.contains("FSK") || v.contains("FM") || v.contains("GFSK") || v.contains("MSK") { fm = true }
            case "RAW_Data":
                for tok in value.split(separator: " ") { if let p = Int32(tok) { raw.append(p) } }
            default: break
            }
        }
        guard !raw.isEmpty else { return nil }
        return SubRaw(frequency: frequency, fm: fm, pulses: raw)
    }

    /// Turn imported text into captures ready for the store. A `.sub` with pulses goes through the core
    /// decode path (receivePath false — the file is already clean); anything else through the fob decoder.
    static func captures(fromText text: String) -> [Capture] {
        if let sub = SignalIO.parseSub(text) {
            let decs = KatCore.decode(pulses: sub.pulses, frequency: UInt64(sub.frequency),
                                      fm: sub.fm, receivePath: false)
            let mod = sub.fm ? "FM" : "AM"
            return [Capture(time: Date(), frequency: sub.frequency, modulation: mod,
                            protocols: decs, pulses: sub.pulses, pulseCount: sub.pulses.count, snrDb: 0)]
        }
        // A `.fob`, hex frame or pasted line: identify, keep no pulse train (replay rebuilds from the key).
        let decs = KatCore.fobDecode(text)
        guard !decs.isEmpty else { return [] }
        return [Capture(time: Date(), frequency: 433_920_000, modulation: "AM",
                        protocols: decs, pulses: [], pulseCount: 0, snrDb: 0)]
    }
}

extension SignalStore {
    /// Import one file's contents. Library JSON is merged by identity; a `.sub`/`.fob`/text is decoded
    /// and folded into the library exactly like a live reception. Returns how many signals it added or
    /// merged, so the UI can report the result.
    @discardableResult
    func importData(_ data: Data, filename: String) -> Int {
        // A KAT library export is a JSON array of StoredSignal.
        if filename.hasSuffix(".json"), let list = try? JSONDecoder().decode([StoredSignal].self, from: data) {
            return mergeLibrary(list)
        }
        guard let text = String(data: data, encoding: .utf8) else { return 0 }
        let caps = SignalIO.captures(fromText: text)
        for c in caps { ingest(c) }
        return caps.reduce(0) { $0 + ($1.protocols.isEmpty ? 0 : 1) }
    }

    /// Merge imported library rows: an identity already present bumps its repeat count and keeps the
    /// earliest firstSeen / latest lastSeen; a new identity is inserted. Returns the count touched.
    @discardableResult
    func mergeLibrary(_ incoming: [StoredSignal]) -> Int {
        var merged = signals
        for sig in incoming {
            if let i = merged.firstIndex(where: { $0.identity == sig.identity }) {
                merged[i].repeats += sig.repeats
                merged[i].firstSeen = min(merged[i].firstSeen, sig.firstSeen)
                merged[i].lastSeen = max(merged[i].lastSeen, sig.lastSeen)
            } else {
                merged.append(sig)
            }
        }
        replaceAll(merged.sorted { $0.lastSeen > $1.lastSeen })
        return incoming.count
    }

    /// Write the whole library to a temp `.json` for ShareLink / the share sheet. Plaintext (the export
    /// is meant to travel to desktop KAT), not the at-rest sealed form.
    func exportLibrary() -> URL? {
        guard !signals.isEmpty, let json = try? JSONEncoder().encode(signals) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kat-library.json")
        do { try json.write(to: url, options: .atomic); return url } catch { return nil }
    }
}
