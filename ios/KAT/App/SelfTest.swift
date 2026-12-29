import Foundation

/// An on-device check that the Rust core works through the FFI without any radio: a synthetic
/// Princeton OOK burst (the same one kat-core's `receive_only` test uses) decoded via kat_decode.
/// Proves the whole Swift→Rust→decoder path on the simulator or a phone.
enum SelfTest {
    /// Four copies of a 24-bit Princeton frame at te = 390 µs.
    static func princetonPulses() -> [Int32] {
        var p: [Int32] = [-11700]
        for _ in 0..<4 {
            for c in "101001011001011010010110" {
                if c == "1" { p.append(contentsOf: [1170, -390]) } else { p.append(contentsOf: [390, -1170]) }
            }
            p.append(contentsOf: [390, -11700])
        }
        return p
    }

    struct Result {
        let catalogCount: Int
        let decoded: [Decoded]
        var ok: Bool { catalogCount > 100 && decoded.contains { $0.name == "Princeton" } }
        var summary: String {
            let names = decoded.map(\.name).joined(separator: ", ")
            return ok
                ? "Core OK — \(catalogCount) protocols; decoded: \(names.isEmpty ? "—" : names)"
                : "Core check failed (\(catalogCount) protocols; decoded: \(names.isEmpty ? "none" : names))"
        }
    }

    static func run() -> Result {
        let count = KatCore.catalog().count
        let decoded = KatCore.decode(pulses: princetonPulses(), frequency: 433_920_000, fm: false, receivePath: false)
        return Result(catalogCount: count, decoded: decoded)
    }
}
