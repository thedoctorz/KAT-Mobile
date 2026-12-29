import Foundation

/// The persisted signal library. Each distinct remote press is one `StoredSignal`; receiving the same
/// press again bumps its repeat count rather than adding a row, exactly as the Android app groups
/// history by protocol with repeats counted. Saved as JSON in the app's Documents folder so the
/// library survives relaunch. (The Android app seals each record in an AES-GCM vault; that
/// encryption is the separate Vault group — this is the plain-persistence foundation it builds on.)
@MainActor
final class SignalStore: ObservableObject {
    @Published private(set) var signals: [StoredSignal] = []

    private let url: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("signals.json")
    }()

    init() { load() }

    /// Fold a fresh capture into the library: merge into its group if the same press was already
    /// heard, otherwise insert a new signal.
    func ingest(_ capture: Capture) {
        let best = capture.protocols.first(where: { $0.integrity.contains("OK") }) ?? capture.protocols.first
        guard let decode = best?.decode else { return }
        let id = Self.identity(protocol: decode.protocol, data: decode.data, serial: decode.serial,
                               button: decode.button, counter: decode.counter, pulses: capture.pulses)
        if let i = signals.firstIndex(where: { $0.identity == id }) {
            signals[i].repeats += 1
            signals[i].lastSeen = capture.time
            signals[i].decode = decode          // a recovered key / advanced counter updates in place
            signals.sort { $0.lastSeen > $1.lastSeen }
        } else {
            signals.insert(StoredSignal(identity: id, title: best?.name ?? "Unknown",
                                        frequency: capture.frequency, modulation: capture.modulation,
                                        pulses: capture.pulses, decode: decode,
                                        integrity: best?.integrity ?? "", bits: best?.bits ?? decode.bits,
                                        firstSeen: capture.time, lastSeen: capture.time, repeats: 1), at: 0)
        }
        if signals.count > 500 { signals.removeLast(signals.count - 500) }
        save()
    }

    func delete(_ signal: StoredSignal) {
        signals.removeAll { $0.id == signal.id }
        save()
    }

    func clear() { signals.removeAll(); save() }

    /// Replace the whole library (used by library-JSON import after merging) and persist.
    func replaceAll(_ list: [StoredSignal]) {
        signals = list
        if signals.count > 500 { signals.removeLast(signals.count - 500) }
        save()
    }

    // MARK: Persistence

    private func load() {
        guard let onDisk = try? Data(contentsOf: url) else { return }
        // Sealed (AES-GCM) by default; fall back to a plaintext file written by an earlier build.
        let json = Vault.open(onDisk) ?? onDisk
        guard let list = try? JSONDecoder().decode([StoredSignal].self, from: json) else { return }
        signals = list.sorted { $0.lastSeen > $1.lastSeen }
    }

    private func save() {
        guard let json = try? JSONEncoder().encode(signals) else { return }
        // Encrypt at rest; if the Keychain is somehow unavailable, keep working with plaintext.
        let blob = Vault.seal(json) ?? json
        try? blob.write(to: url, options: .atomic)
    }

    // MARK: Identity (mirrors Android Capture.identity)

    /// What makes two receptions one signal, as desktop KAT's duplicate check: a decode's protocol,
    /// its data's first 64 bits, serial, button and counter — so every distinct press is its own
    /// entry. For an undecoded signal, the pulse train's fingerprint.
    static func identity(protocol proto: String, data: String, serial: UInt32?, button: UInt8?,
                         counter: UInt16?, pulses: [Int32]) -> String {
        if proto != "Unknown", !data.isEmpty {
            let d64 = String(data.prefix(64))
            return "decode|\(proto)|\(d64)|\(serial.map(String.init) ?? "")|\(button.map(String.init) ?? "")|\(counter.map(String.init) ?? "")"
        }
        return "pulses|\(fingerprint(pulses))"
    }

    /// The pulse train (leading lows and trailing long gaps dropped) in 20 µs steps, hashed with a
    /// launch-stable FNV-1a — Swift's built-in Hasher is seeded per process, so it cannot anchor an
    /// identity that must match across relaunches.
    static func fingerprint(_ pulses: [Int32]) -> UInt64 {
        var trimmed = Array(pulses.drop(while: { $0 <= 0 }))
        while let last = trimmed.last, last <= 0, -last >= 3000 { trimmed.removeLast() }
        var hash: UInt64 = 0xcbf29ce484222325
        for p in trimmed {
            let step = Int64(p < 0 ? -1 : 1) * Int64(abs(Int(p)) / 20)
            withUnsafeBytes(of: step.littleEndian) { bytes in
                for b in bytes { hash = (hash ^ UInt64(b)) &* 0x100000001b3 }
            }
        }
        return hash
    }
}

/// One grouped signal in the library.
struct StoredSignal: Codable, Identifiable, Hashable {
    var id = UUID()
    let identity: String
    let title: String
    let frequency: UInt32
    let modulation: String
    let pulses: [Int32]
    var decode: Decode
    let integrity: String
    let bits: Int
    var firstSeen: Date
    var lastSeen: Date
    var repeats: Int
}
