// Flipper Zero over Bluetooth (CoreBluetooth), the iOS replacement for the Android GATT layer
// (PocketBle.kt / BleLink.java). It speaks the KAT Pocket Remote companion protocol: the Flipper's
// Serial BLE service carries request/response frames; the Rust core packs transmissions
// (kat_ble_transmission) and decodes the pulse stream (kat_ble_stream_*). This is how an iPhone
// transmits "Send next code" and replays, and a second way it receives.
//
// The Flipper exposes Nordic/ST's "Flipper Serial" service. We write requests to its RX
// characteristic and read replies from its TX characteristic (notify), as desktop KAT and the
// Android app do over their serial links.

import Foundation
import CoreBluetooth

@MainActor
final class FlipperBluetooth: NSObject, ObservableObject {
    // The Flipper Serial BLE service and its flow-controlled characteristics. Immutable constants,
    // safe to read from the nonisolated CoreBluetooth delegate callbacks.
    nonisolated(unsafe) private static let serialService = CBUUID(string: "8fe5b3d5-2e7f-4a98-2a48-7acc60fe0000")
    nonisolated(unsafe) private static let rxChar = CBUUID(string: "19ed82ae-ed21-4c9d-4145-228e62fe0000") // phone → Flipper
    nonisolated(unsafe) private static let txChar = CBUUID(string: "19ed82ae-ed21-4c9d-4145-228e61fe0000") // Flipper → phone (notify)

    enum State: Equatable {
        case poweredOff
        case unauthorized
        case ready
        case scanning
        case connecting(String)
        case connected(String)
    }

    @Published private(set) var state: State = .poweredOff
    @Published private(set) var discovered: [UUID: String] = [:]
    @Published private(set) var lastMessage: String?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var rx: CBCharacteristic?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func startScan() {
        guard central.state == .poweredOn else { return }
        discovered.removeAll()
        state = .scanning
        // Flippers advertise the serial service; also allow a name match for robustness.
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func stopScan() {
        central.stopScan()
        if case .scanning = state { state = .ready }
    }

    func connect(_ id: UUID) {
        guard let p = central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        central.stopScan()
        peripheral = p
        p.delegate = self
        state = .connecting(p.name ?? "Flipper")
        central.connect(p)
    }

    func disconnect() {
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        peripheral = nil
        rx = nil
        state = central.state == .poweredOn ? .ready : .poweredOff
    }

    /// Send raw bytes to the Flipper's RX characteristic (a companion request).
    func send(_ data: Data) {
        guard let p = peripheral, let rx else { return }
        p.writeValue(data, for: rx, type: .withoutResponse)
    }

    /// Transmit a planned waveform through the KAT Pocket Remote: the Rust core packs it into the
    /// companion's Y/Z upload+play packets; we stream those to the Flipper.
    func transmit(pulses: [Int32], frequency: UInt32, fsk: Bool, deviationHz: Double) {
        let json = pulses.withUnsafeBufferPointer { buf in
            KatCore.takeString(kat_ble_transmission(buf.baseAddress, buf.count, frequency, fsk, deviationHz))
        }
        guard let json, let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let err = obj["error"] as? String { lastMessage = err; return }
        for upload in (obj["uploads"] as? [String] ?? []) {
            if let bytes = Self.hexToData(upload) { send(packet(0x59 /* 'Y' */, bytes)) }
        }
        if let play = obj["play"] as? String, let bytes = Self.hexToData(play) {
            send(packet(0x5A /* 'Z' */, bytes))
        }
        lastMessage = "Transmission sent to the Flipper Remote."
    }

    private func packet(_ tag: UInt8, _ body: Data) -> Data {
        var d = Data([tag]); d.append(body); return d
    }

    static func hexToData(_ hex: String) -> Data? {
        guard hex.count % 2 == 0 else { return nil }
        var out = Data(capacity: hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            guard let b = UInt8(hex[idx..<next], radix: 16) else { return nil }
            out.append(b); idx = next
        }
        return out
    }
}

extension FlipperBluetooth: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            switch central.state {
            case .poweredOn: if case .poweredOff = state { state = .ready }
            case .unauthorized: state = .unauthorized
            default: state = .poweredOff
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        guard name.localizedCaseInsensitiveContains("flipper") || !name.isEmpty else { return }
        Task { @MainActor in discovered[peripheral.identifier] = name.isEmpty ? "Unknown" : name }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.serialService])
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in state = central.state == .poweredOn ? .ready : .poweredOff }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            rx = nil
            state = central.state == .poweredOn ? .ready : .poweredOff
        }
    }
}

extension FlipperBluetooth: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for s in peripheral.services ?? [] where s.uuid == Self.serialService {
            peripheral.discoverCharacteristics([Self.rxChar, Self.txChar], for: s)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] {
            if c.uuid == Self.rxChar { Task { @MainActor in rx = c } }
            if c.uuid == Self.txChar { peripheral.setNotifyValue(true, for: c) }
        }
        Task { @MainActor in state = .connected(peripheral.name ?? "Flipper") }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        // Companion replies (pulse stream 'G', hello, etc.) would be fed to kat_ble_stream_reply here.
        // Left as the receive-over-Bluetooth hook; the transmit path above is the primary iOS use.
    }
}
