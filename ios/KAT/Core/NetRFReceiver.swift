// Drives a HackRF over NetRF (USB-C / CDC-NCM) from the Rust core. Opening and the IQ poll loop run
// on a background queue; observed state is published on the main actor for SwiftUI. Each burst the
// pipeline returns is run through kat_decode for protocol identity, exactly as the Android
// ReceivePipeline calls the recognizer per burst.

import Foundation
import Combine

/// One identified capture shown in the receive list.
struct Capture: Identifiable, Hashable {
    let id = UUID()
    let time: Date
    let frequency: UInt32
    let modulation: String
    let protocols: [Decoded]
    let pulses: [Int32]
    let pulseCount: Int
    let snrDb: Float

    /// The best protocol name to show (the first with a passing check, else the first).
    var title: String {
        protocols.first(where: { $0.integrity.contains("OK") })?.name ?? protocols.first?.name ?? "Unknown"
    }
}

@MainActor
final class NetRFReceiver: ObservableObject {
    enum State: Equatable {
        case idle
        case connecting
        case receiving
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var powerDb: Float = -100
    @Published private(set) var signalActive = false
    @Published private(set) var captures: [Capture] = []
    @Published private(set) var stats: NetRfStats?

    /// The persisted library; each new capture is folded into it (grouped by identity).
    weak var store: SignalStore?

    /// HackRF receive settings.
    @Published var deviceIP = "10.77.0.1"
    @Published var frequencyHz: UInt32 = 433_920_000
    @Published var sampleRate: UInt32 = 2_000_000
    @Published var lnaDb: UInt8 = 32
    @Published var vgaDb: UInt8 = 30
    @Published var amp = false
    /// AM (OOK) vs FM (2-FSK) demodulation for identifying bursts.
    @Published var fm = false

    // MARK: Frequency hopping
    /// The common car/gate/sensor bands KAT sweeps when it doesn't know a remote's frequency.
    static let defaultHopSet: [UInt32] = [
        300_000_000, 303_875_000, 310_000_000, 315_000_000, 318_000_000,
        390_000_000, 418_000_000, 433_420_000, 433_920_000, 434_420_000,
        868_350_000, 915_000_000,
    ]
    @Published var hopSet: [UInt32] = NetRFReceiver.defaultHopSet
    @Published var dwellMs: UInt32 = 1500
    @Published private(set) var hopping = false
    @Published private(set) var hopIndex = 0

    private var handle: OpaquePointer?
    private var pumping = false
    private var hopTask: Task<Void, Never>?
    private let queue = DispatchQueue(label: "app.katmobile.netrf", qos: .userInitiated)

    func start() {
        switch state {
        case .connecting, .receiving: return
        case .idle, .failed: break
        }
        state = .connecting
        let ip = deviceIP, freq = frequencyHz, rate = sampleRate, lna = lnaDb, vga = vgaDb, amp = amp
        queue.async { [weak self] in
            let opened = ip.withCString { kat_netrf_open($0, freq, rate, lna, vga, amp) }
            let boxed = opened.map(RawHandle.init(ptr:))
            Task { @MainActor [weak self] in
                guard let self else {
                    if let boxed { kat_netrf_close(boxed.ptr) }
                    return
                }
                guard let boxed else {
                    self.state = .failed("No NetRF HackRF answered at \(ip). Plug it into USB-C with NetRF firmware, and allow local-network access.")
                    return
                }
                self.handle = boxed.ptr
                self.state = .receiving
                self.pumping = true
                self.pumpLoop()
            }
        }
    }

    func stop() {
        stopHopping()
        pumping = false
        if let h = handle { kat_netrf_close(h); handle = nil }
        state = .idle
        signalActive = false
        powerDb = -100
    }

    func tune(to hz: UInt32) {
        frequencyHz = hz
        guard let h = handle else { return }
        let box = RawHandle(ptr: h)
        queue.async { _ = kat_netrf_tune(box.ptr, hz) }
    }

    /// Sweep `hopSet`, dwelling `dwellMs` on each band, retuning the HackRF in place. The pump loop keeps
    /// decoding across hops, so a remote on any band in the set is caught without the user guessing the
    /// frequency — the same hopper the Android app offers when the band is unknown.
    func startHopping() {
        guard !hopSet.isEmpty, state == .receiving, !hopping else { return }
        hopping = true
        hopTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.hopping, self.state == .receiving {
                let hz = self.hopSet[self.hopIndex % self.hopSet.count]
                self.tune(to: hz)
                try? await Task.sleep(nanoseconds: UInt64(max(250, self.dwellMs)) * 1_000_000)
                self.hopIndex = (self.hopIndex + 1) % self.hopSet.count
            }
        }
    }

    func stopHopping() {
        hopping = false
        hopTask?.cancel()
        hopTask = nil
    }

    func clear() { captures.removeAll() }

    /// One poll cycle: drain packets in the core, decode any bursts, reschedule.
    private func pumpLoop() {
        guard pumping, let h = handle else { return }
        let freq = frequencyHz, fm = fm
        let box = RawHandle(ptr: h)
        queue.async { [weak self] in
            let json = KatCore.takeString(kat_netrf_poll(box.ptr, 256))
            let out: ReceiveOutput = KatCore.decodeJSON(json, default: ReceiveOutput(active: false, powerDb: -100, bursts: [], error: nil))
            let statsJSON = KatCore.takeString(kat_netrf_stats(box.ptr))
            let stats: NetRfStats? = statsJSON.flatMap { try? JSONDecoder().decode(NetRfStats.self, from: Data($0.utf8)) }

            var newCaptures: [Capture] = []
            for burst in out.bursts {
                let decs = KatCore.decode(pulses: burst.pulses, frequency: UInt64(freq), fm: burst.modulation == "FM" || fm, receivePath: true)
                guard !decs.isEmpty else { continue }
                newCaptures.append(Capture(time: Date(), frequency: freq, modulation: burst.modulation,
                                           protocols: decs, pulses: burst.pulses,
                                           pulseCount: burst.pulses.count, snrDb: burst.snr_db))
            }

            Task { @MainActor [weak self] in
                guard let self, self.pumping else { return }
                self.signalActive = out.active
                self.powerDb = out.powerDb
                self.stats = stats
                if !newCaptures.isEmpty {
                    self.captures.insert(contentsOf: newCaptures, at: 0)
                    for cap in newCaptures { self.store?.ingest(cap) }
                }
                if self.captures.count > 200 { self.captures.removeLast(self.captures.count - 200) }
                // Keep the loop responsive but not a busy-spin when idle.
                try? await Task.sleep(nanoseconds: newCaptures.isEmpty && !out.active ? 60_000_000 : 5_000_000)
                self.pumpLoop()
            }
        }
    }
}
