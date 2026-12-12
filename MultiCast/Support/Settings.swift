import Foundation
import ServiceManagement
import os

/// App-wide settings, persisted in UserDefaults.
@MainActor
final class AppSettings: ObservableObject {
    private let defaults: UserDefaults

    @Published var captureMethod: CaptureMethod { didSet { defaults.set(captureMethod.rawValue, forKey: Keys.capture) } }
    /// Used by ScreenCaptureKit and the test tone; the Core Audio tap runs at the system's mix rate.
    @Published var sampleRate: Double { didSet { defaults.set(sampleRate, forKey: Keys.rate) } }
    /// Requested IO buffer size for each output device (devices may refuse).
    @Published var bufferFrames: Int { didSet { defaults.set(bufferFrames, forKey: Keys.buffer) } }
    /// Safety buffer each ring holds before the alignment offsets are added.
    @Published var baseLatencyMs: Double { didSet { defaults.set(baseLatencyMs, forKey: Keys.base) } }
    @Published var driftCorrection: Bool { didSet { defaults.set(driftCorrection, forKey: Keys.drift) } }
    @Published var compensateReportedLatency: Bool { didSet { defaults.set(compensateReportedLatency, forKey: Keys.halComp) } }
    @Published var restoreOutputOnQuit: Bool { didSet { defaults.set(restoreOutputOnQuit, forKey: Keys.restore) } }
    @Published var masterVolume: Double { didSet { defaults.set(masterVolume, forKey: Keys.master) } }
    @Published var hasCompletedOnboarding: Bool { didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.onboarding) } }
    @Published private(set) var launchAtLogin: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Keys.capture: CaptureMethod.automatic.rawValue,
            Keys.rate: 48_000.0,
            Keys.buffer: 512,
            Keys.base: 40.0,
            Keys.drift: true,
            Keys.halComp: true,
            Keys.restore: true,
            Keys.master: 1.0,
            Keys.onboarding: false,
        ])
        captureMethod = CaptureMethod(rawValue: defaults.string(forKey: Keys.capture) ?? "") ?? .automatic
        sampleRate = defaults.double(forKey: Keys.rate)
        bufferFrames = defaults.integer(forKey: Keys.buffer)
        baseLatencyMs = defaults.double(forKey: Keys.base)
        driftCorrection = defaults.bool(forKey: Keys.drift)
        compensateReportedLatency = defaults.bool(forKey: Keys.halComp)
        restoreOutputOnQuit = defaults.bool(forKey: Keys.restore)
        masterVolume = defaults.double(forKey: Keys.master)
        hasCompletedOnboarding = defaults.bool(forKey: Keys.onboarding)
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Log.ui.error("launch at login: \(error.localizedDescription, privacy: .public)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    private enum Keys {
        static let capture = "settings.captureMethod"
        static let rate = "settings.sampleRate"
        static let buffer = "settings.bufferFrames"
        static let base = "settings.baseLatencyMs"
        static let drift = "settings.driftCorrection"
        static let halComp = "settings.compensateReportedLatency"
        static let restore = "settings.restoreOutputOnQuit"
        static let master = "settings.masterVolume"
        static let onboarding = "settings.onboardingDone"
    }
}

/// Per-device volume and delay trim, keyed by device UID so they survive
/// reconnects and reboots (CoreAudio object IDs do not).
struct DeviceSettings: Codable, Equatable {
    var volume: Double = 1.0      // 0…1
    var trimMs: Double = 0        // −200…+200; positive = this device plays later
}

@MainActor
final class DeviceSettingsStore: ObservableObject {
    @Published private(set) var all: [String: DeviceSettings]
    private let defaults: UserDefaults
    private static let key = "deviceSettings.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode([String: DeviceSettings].self, from: data) {
            all = decoded
        } else {
            all = [:]
        }
    }

    subscript(uid: String) -> DeviceSettings {
        get { all[uid] ?? DeviceSettings() }
        set {
            var v = newValue
            v.volume = min(max(v.volume, 0), 1)
            v.trimMs = min(max(v.trimMs, -200), 200)
            all[uid] = v
            persist()
        }
    }

    func resetTrims() {
        for k in all.keys { all[k]?.trimMs = 0 }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: Self.key) }
    }
}
