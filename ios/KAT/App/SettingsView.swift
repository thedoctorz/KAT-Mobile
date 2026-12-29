import SwiftUI

/// App settings — the iOS-relevant subset of the Android app's settings, persisted via KatSettings.
struct SettingsView: View {
    @ObservedObject var settings: KatSettings

    var body: some View {
        Form {
            Section("Radio (HackRF over NetRF)") {
                Picker("Sample rate", selection: $settings.sampleRate) {
                    ForEach(KatSettings.sampleRates, id: \.self) { r in
                        Text("\(r / 1_000_000) MS/s").tag(r)
                    }
                }
                Picker("Demodulation", selection: $settings.demod) {
                    ForEach(KatSettings.Demod.allCases) { Text($0.rawValue).tag($0) }
                }
                Stepper("LNA gain: \(settings.lnaDb) dB", value: $settings.lnaDb, in: 0...40, step: 8)
                Stepper("VGA gain: \(settings.vgaDb) dB", value: $settings.vgaDb, in: 0...62, step: 2)
                Toggle("RF amplifier", isOn: $settings.amp)
            }

            Section {
                Picker("TX gain", selection: $settings.txVga) {
                    ForEach([UInt8(47), 40, 30, 20, 10, 0], id: \.self) { Text("\($0) dB").tag($0) }
                }
                Toggle("TX amplifier", isOn: $settings.txAmp)
            } header: {
                Text("Transmit power")
            } footer: {
                Text("Applies to HackRF transmit. HackRF TX over NetRF is not yet available (RX-only firmware); a Flipper transmits regardless of these.")
            }

            Section("Flipper Zero") {
                Toggle("Use external CC1101", isOn: $settings.flipperExternal)
                Toggle("Receive on the FM preset", isOn: $settings.flipperFm)
                Picker("AM preset", selection: $settings.flipperAmPreset) {
                    ForEach(KatSettings.amPresets, id: \.self) { Text($0).tag($0) }
                }
                Picker("FM preset", selection: $settings.flipperFmPreset) {
                    ForEach(KatSettings.fmPresets, id: \.self) { Text($0).tag($0) }
                }
                Stepper("Peak threshold: \(settings.flipperPeakDbm) dBm", value: $settings.flipperPeakDbm, in: -100...(-30), step: 5)
            }

            Section("Signals") {
                Toggle("Group duplicate receptions", isOn: $settings.ignoreDuplicates)
                Toggle("Show unknown signals", isOn: $settings.showUnknown)
                Toggle("PSA key search in background", isOn: $settings.psaKeySearch)
            }

            Section("Display") {
                Toggle("Keep screen on", isOn: $settings.keepScreenOn)
            }

            Section("Appearance") {
                Picker("Theme", selection: $settings.appearance) {
                    ForEach(KatSettings.Appearance.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Accent", selection: $settings.accent) {
                    ForEach(KatSettings.Accent.allCases) { a in
                        Label { Text(a.rawValue) } icon: { Image(systemName: "circle.fill").foregroundStyle(a.color) }.tag(a)
                    }
                }
            }

            Section {
                Toggle("App Lock (Face ID / passcode)", isOn: $settings.appLock)
            } footer: {
                Text("Require Face ID, Touch ID or your passcode to open the app. The saved session is always encrypted at rest.")
            }
        }
        .navigationTitle("Settings")
    }
}
