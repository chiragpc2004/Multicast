import CoreAudio
import Foundation
import os

/// Remembers the user's default output before MultiCast changes anything, and
/// puts it back on stop, quit, SIGTERM — or on the next launch if the app
/// died while routing (the "dirty" flag is still set).
@MainActor
final class OutputRestoreGuard {
    private let defaults: UserDefaults
    private enum Keys {
        static let active = "restore.active"
        static let previousUID = "restore.previousDefaultOutputUID"
        static let changed = "restore.defaultOutputChanged"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var isActive: Bool { defaults.bool(forKey: Keys.active) }

    /// Call before routing starts. Records the current default output once.
    func begin() {
        if !isActive {
            let uid = CA.defaultOutputDevice().flatMap { CA.getString($0, .init(kAudioDevicePropertyDeviceUID)) }
            // Never record one of our own aggregates as "the user's" output.
            if let uid, !MultiCastIDs.isOurs(uid) {
                defaults.set(uid, forKey: Keys.previousUID)
            }
        }
        defaults.set(true, forKey: Keys.active)
        defaults.synchronize()
    }

    /// Call whenever MultiCast itself changes the default output.
    func noteDefaultOutputChanged() {
        defaults.set(true, forKey: Keys.changed)
        defaults.synchronize()
    }

    /// Call after routing has stopped cleanly.
    func end(restoreDefaultOutput: Bool) {
        if restoreDefaultOutput { restore() }
        defaults.set(false, forKey: Keys.active)
        defaults.set(false, forKey: Keys.changed)
        defaults.synchronize()
    }

    /// On launch: clean up after a crash.
    func recoverIfNeeded() {
        let destroyed = AggregateDeviceFactory.destroyLeftovers()
        guard isActive else { return }
        Log.recovery.notice("previous session ended while routing (\(destroyed) aggregates removed)")
        // Only put the output back if we were the ones who moved it.
        if defaults.bool(forKey: Keys.changed) { restore() }
        defaults.set(false, forKey: Keys.active)
        defaults.set(false, forKey: Keys.changed)
    }

    private func restore() {
        guard let uid = defaults.string(forKey: Keys.previousUID) else { return }
        guard let id = CA.deviceID(forUID: uid) else {
            Log.recovery.notice("previous output \(uid, privacy: .public) is not connected; leaving default as is")
            return
        }
        if CA.defaultOutputDevice() == id { return }
        do {
            try CA.setDefaultOutputDevice(id)
            Log.recovery.info("restored default output to \(uid, privacy: .public)")
        } catch {
            Log.recovery.error("restore default output failed: \(String(describing: error), privacy: .public)")
        }
    }
}
