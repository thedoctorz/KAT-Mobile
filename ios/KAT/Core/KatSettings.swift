import Foundation
import SwiftUI
import UIKit

/// App settings, persisted in UserDefaults as JSON. Mirrors the iOS-relevant subset of the Android
/// app's `RadioSettings`. Radio fields are applied to the live receiver before each start; display
/// and detection prefs are read where they matter.
@MainActor
final class KatSettings: ObservableObject {
    enum Demod: String, Codable, CaseIterable, Identifiable {
        case auto = "AUTO", am = "AM", fm = "FM"
        var id: String { rawValue }
    }

    /// Light/dark override, as the Android app's theme setting.
    enum Appearance: String, Codable, CaseIterable, Identifiable {
        case system = "System", light = "Light", dark = "Dark"
        var id: String { rawValue }
        var colorScheme: ColorScheme? {
            switch self { case .system: return nil; case .light: return .light; case .dark: return .dark }
        }
    }

    /// Accent colour for controls and highlights.
    enum Accent: String, Codable, CaseIterable, Identifiable {
        case green = "Green", blue = "Blue", orange = "Orange", red = "Red", purple = "Purple", teal = "Teal"
        var id: String { rawValue }
        var color: Color {
            switch self {
            case .green: return .green; case .blue: return .blue; case .orange: return .orange
            case .red: return .red; case .purple: return .purple; case .teal: return .teal
            }
        }
    }

    // Radio (HackRF over NetRF)
    @Published var sampleRate: UInt32 { didSet { save() } }
    @Published var lnaDb: UInt8 { didSet { save() } }
    @Published var vgaDb: UInt8 { didSet { save() } }
    @Published var amp: Bool { didSet { save() } }
    @Published var demod: Demod { didSet { save() } }

    // Transmit power (HackRF; desktop KAT's tx_vga/tx_amp). Flipper ignores these.
    @Published var txVga: UInt8 { didSet { save() } }
    @Published var txAmp: Bool { didSet { save() } }

    // Flipper
    @Published var flipperExternal: Bool { didSet { save() } }
    @Published var flipperFm: Bool { didSet { save() } }
    @Published var flipperAmPreset: String { didSet { save() } }
    @Published var flipperFmPreset: String { didSet { save() } }
    @Published var flipperPeakDbm: Int { didSet { save() } }

    // Behaviour / display
    @Published var ignoreDuplicates: Bool { didSet { save() } }
    @Published var showUnknown: Bool { didSet { save() } }
    @Published var psaKeySearch: Bool { didSet { save() } }
    @Published var keepScreenOn: Bool { didSet { applyScreen(); save() } }
    @Published var appLock: Bool { didSet { save() } }

    // Appearance
    @Published var appearance: Appearance { didSet { save() } }
    @Published var accent: Accent { didSet { save() } }

    static let sampleRates: [UInt32] = [2_000_000, 4_000_000, 8_000_000, 10_000_000, 16_000_000, 20_000_000]
    static let amPresets = ["AM270", "AM650"]
    static let fmPresets = ["FM238", "FM476", "F3", "F4"]

    private static let key = "kat.settings.v1"

    init() {
        let s = Self.load()
        sampleRate = s.sampleRate; lnaDb = s.lnaDb; vgaDb = s.vgaDb; amp = s.amp; demod = s.demod
        txVga = s.txVga; txAmp = s.txAmp
        flipperExternal = s.flipperExternal; flipperFm = s.flipperFm
        flipperAmPreset = s.flipperAmPreset; flipperFmPreset = s.flipperFmPreset; flipperPeakDbm = s.flipperPeakDbm
        ignoreDuplicates = s.ignoreDuplicates; showUnknown = s.showUnknown
        psaKeySearch = s.psaKeySearch; keepScreenOn = s.keepScreenOn; appLock = s.appLock
        appearance = s.appearance; accent = s.accent
        applyScreen()
    }

    /// Push the radio + demod choices into the receiver (call before starting RX).
    func apply(to receiver: NetRFReceiver) {
        receiver.sampleRate = sampleRate
        receiver.lnaDb = lnaDb
        receiver.vgaDb = vgaDb
        receiver.amp = amp
        // AUTO keeps the user's last AM/FM identify path; AM/FM pin it.
        switch demod {
        case .am: receiver.fm = false
        case .fm: receiver.fm = true
        case .auto: break
        }
    }

    private func applyScreen() { UIApplication.shared.isIdleTimerDisabled = keepScreenOn }

    // MARK: Persistence

    private struct Snapshot: Codable {
        var sampleRate: UInt32 = 2_000_000
        var lnaDb: UInt8 = 32
        var vgaDb: UInt8 = 30
        var amp = false
        var demod: Demod = .auto
        var txVga: UInt8 = 47
        var txAmp = true
        var flipperExternal = false
        var flipperFm = false
        var flipperAmPreset = "AM650"
        var flipperFmPreset = "FM238"
        var flipperPeakDbm = -65
        var ignoreDuplicates = true
        var showUnknown = true
        var psaKeySearch = true
        var keepScreenOn = true
        var appLock = false
        var appearance: Appearance = .system
        var accent: Accent = .green
    }

    private static func load() -> Snapshot {
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(Snapshot.self, from: data) else { return Snapshot() }
        return s
    }

    private func save() {
        let s = Snapshot(sampleRate: sampleRate, lnaDb: lnaDb, vgaDb: vgaDb, amp: amp, demod: demod,
                         txVga: txVga, txAmp: txAmp, flipperExternal: flipperExternal, flipperFm: flipperFm,
                         flipperAmPreset: flipperAmPreset, flipperFmPreset: flipperFmPreset, flipperPeakDbm: flipperPeakDbm,
                         ignoreDuplicates: ignoreDuplicates, showUnknown: showUnknown,
                         psaKeySearch: psaKeySearch, keepScreenOn: keepScreenOn, appLock: appLock,
                         appearance: appearance, accent: accent)
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
