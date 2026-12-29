import Foundation
import LocalAuthentication
import SwiftUI

/// Face ID / Touch ID / passcode gate, matching the Android app's App Lock. When enabled in
/// Settings, the app is covered and must be unlocked on launch and whenever it returns from the
/// background. If the device has no biometrics or passcode set, authentication falls back to the
/// device passcode; if that is unavailable too, the gate stays open (it cannot lock what the OS
/// cannot verify).
@MainActor
final class AppLock: ObservableObject {
    /// True while the app should be covered and unusable.
    @Published private(set) var locked = false

    private let enabled: () -> Bool

    init(enabled: @escaping () -> Bool) {
        self.enabled = enabled
        locked = enabled()
    }

    /// Called when the app becomes active. Re-locks if enabled and not already unlocked this session.
    func refresh() {
        if enabled(), !authenticating { locked = true; authenticate() }
        else if !enabled() { locked = false }
    }

    private var authenticating = false

    func authenticate() {
        guard locked, !authenticating else { return }
        let context = LAContext()
        context.localizedFallbackTitle = "Enter Passcode"
        var error: NSError?
        let policy: LAPolicy = .deviceOwnerAuthentication // biometrics, falling back to passcode
        guard context.canEvaluatePolicy(policy, error: &error) else {
            // No way to verify the owner — do not trap the user out of their own app.
            locked = false
            return
        }
        authenticating = true
        context.evaluatePolicy(policy, localizedReason: "Unlock KAT Mobile") { [weak self] ok, _ in
            Task { @MainActor in
                self?.authenticating = false
                if ok { self?.locked = false }
            }
        }
    }
}

/// The cover shown while locked.
struct LockCurtain: View {
    let onUnlock: () -> Void
    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(.secondary)
                Text("KAT Mobile is locked").font(.headline)
                Button { onUnlock() } label: { Label("Unlock", systemImage: "faceid") }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}
