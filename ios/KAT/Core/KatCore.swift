// Swift interface to the KAT Rust core (libkat_rx.a). Thin wrappers around the C ABI in kat_core.h
// that own the result strings (freeing them with kat_string_free) and decode the JSON into the
// Codable models below. These mirror the Android app's serde types, so both apps read the same shapes.

import Foundation

/// A C handle passed between the main actor and a background queue. The Rust side owns the memory and
/// is internally synchronised; we only ever touch one handle from one queue at a time, so this is safe.
struct RawHandle: @unchecked Sendable {
    let ptr: OpaquePointer
}

// MARK: - Models

/// One protocol in the catalog.
struct CatalogEntry: Codable, Identifiable, Hashable {
    let name: String
    let rf: String
    let coding: String
    let format: String
    var id: String { name }
}

/// A decoded frame as KAT keeps it on a capture (matches mobile_tx::Decode).
struct Decode: Codable, Hashable {
    var `protocol`: String
    var serial: UInt32?
    var button: UInt8?
    var counter: UInt16?
    var crc_valid: Bool
    var data: String
    var bits: Int
    var encoder_capable: Bool
    var extra: String?
    var key_search: Bool?
    var unchecked: Bool?
}

/// One protocol that read a burst (matches mobile_tx::Decoded).
struct Decoded: Codable, Identifiable, Hashable {
    let name: String
    let bits: Int
    let integrity: String
    let decode: Decode
    var id: String { "\(name)-\(decode.data)" }
}

/// A burst cut out of the IQ by the receive pipeline (matches mobile_rx::ReceiveBurst, snake_case).
struct ReceiveBurst: Codable, Hashable {
    let start_sample: UInt64
    let end_sample: UInt64
    let modulation: String
    let pulses: [Int32]
    let snr_db: Float
    let offset_hz: Float
}

/// One receive-pipeline poll (matches mobile_rx::ReceiveOutput; camelCase for the top level).
struct ReceiveOutput: Codable {
    let active: Bool
    let powerDb: Float
    let bursts: [ReceiveBurst]
    let error: String?
}

/// A transmit button offered by a protocol's encoder (matches mobile_tx::TxButton).
struct TxButton: Codable, Hashable, Identifiable {
    let code: UInt8
    let label: String
    var id: UInt8 { code }
}

/// What a capture can transmit (matches mobile_tx::TxActions).
struct TxActions: Codable {
    let encodes: Bool
    let gate: Bool
    let buttons: [TxButton]
    let key_known: Bool
    let rebuilds_replay: Bool
}

/// A planned transmission ready for the radio (matches mobile_tx::TxPlan).
struct TxPlan: Codable {
    let pulses: [Int32]
    let frequency: UInt32
    let modulation: String
    let fsk: Bool
    let deviation_hz: Double
    let preset: String
    let air_us: UInt64
    let button: UInt8?
    let button_label: String?
    let sent: Decode?
}

/// Outcome of a key-recovery search (matches mobile_tx::KeySearchResult).
struct KeySearchResult: Codable {
    let result: String
    let label: String?
    let decode: Decode?
}

/// Link health of a running NetRF receiver.
struct NetRfStats: Codable {
    let droppedPackets: UInt64
    let radioShortfalls: UInt32
    let frequency: UInt32
}

// MARK: - Core calls (stateless)

enum KatCore {
    /// The kat-core version the binary links.
    static var version: String { takeString(kat_core_version()) ?? "?" }

    /// The full protocol catalog.
    static func catalog() -> [CatalogEntry] {
        decodeJSON(takeString(kat_catalog()), default: [])
    }

    /// Identify and decode a burst's pulses (signed µs; positive while high).
    static func decode(pulses: [Int32], frequency: UInt64, fm: Bool, receivePath: Bool) -> [Decoded] {
        let json = pulses.withUnsafeBufferPointer { buf in
            takeString(kat_decode(buf.baseAddress, buf.count, frequency, fm, receivePath))
        }
        return decodeJSON(json, default: [])
    }

    /// What a decoded capture can transmit (encoder capability, gate vs car, buttons).
    static func txActions(for decode: Decode) -> TxActions? {
        guard let json = encode(decode) else { return nil }
        return json.withCString { decodeJSON(takeString(kat_tx_actions($0)), default: Optional<TxActions>.none) }
    }

    /// Run the protocol's key-recovery search over a captured frame.
    static func keySearch(for decode: Decode) -> KeySearchResult? {
        guard let json = encode(decode) else { return nil }
        return json.withCString { decodeJSON(takeString(kat_key_search($0)), default: Optional<KeySearchResult>.none) }
    }

    /// Build a transmission (the on-air pulses, preset and modulation) for a capture.
    /// `action` is "replay", "next", or "button" (with `button`).
    static func txPlan(decode: Decode, pulses: [Int32], frequency: UInt32, received: String,
                       action: String, button: UInt8? = nil) -> TxPlan? {
        let req = TxRequestWire(action: action, button: button, decode: decode, pulses: pulses,
                                frequency: frequency, received: received, preset: nil)
        guard let json = encode(req) else { return nil }
        return json.withCString { decodeJSON(takeString(kat_tx_plan($0)), default: Optional<TxPlan>.none) }
    }

    /// Decode a pasted fob string (a `.sub` file's content, a hex frame, etc.).
    static func fobDecode(_ text: String) -> [Decoded] {
        text.withCString { decodeJSON(takeString(kat_fob_decode($0)), default: []) }
    }

    /// The transmit request wire shape (matches mobile_tx::TxRequest).
    private struct TxRequestWire: Encodable {
        let action: String
        let button: UInt8?
        let decode: Decode?
        let pulses: [Int32]
        let frequency: UInt32
        let received: String?
        let preset: String?
    }

    private static func encode<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Point the core at a key folder (the app's Documents dir); returns a one-line status.
    @discardableResult
    static func setConfigDir(_ path: String) -> String {
        path.withCString { takeString(kat_set_config_dir($0)) ?? "" }
    }

    // MARK: JSON / string helpers

    /// Takes ownership of a C string from the core, copies it to a Swift String, frees the original.
    static func takeString(_ ptr: UnsafeMutablePointer<CChar>?) -> String? {
        guard let ptr else { return nil }
        defer { kat_string_free(ptr) }
        return String(cString: ptr)
    }

    static func decodeJSON<T: Decodable>(_ json: String?, default fallback: T) -> T {
        guard let data = json?.data(using: .utf8), let value = try? JSONDecoder().decode(T.self, from: data) else {
            return fallback
        }
        return value
    }
}
