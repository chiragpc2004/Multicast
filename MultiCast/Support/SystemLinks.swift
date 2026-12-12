import AppKit
import CoreAudio
import Foundation

enum SystemLink: String, Equatable {
    case bluetooth, privacyAudioCapture, sound, audioMIDISetup

    func open() {
        switch self {
        case .bluetooth:
            openURL("x-apple.systempreferences:com.apple.BluetoothSettings")
        case .privacyAudioCapture:
            // "Screen & System Audio Recording" pane (covers both the tap and SCK permissions).
            openURL("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        case .sound:
            openURL("x-apple.systempreferences:com.apple.Sound-Settings.extension")
        case .audioMIDISetup:
            let url = URL(fileURLWithPath: "/System/Applications/Utilities/Audio MIDI Setup.app")
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    var title: String {
        switch self {
        case .bluetooth: return "Bluetooth Settings…"
        case .privacyAudioCapture: return "Privacy Settings…"
        case .sound: return "Sound Settings…"
        case .audioMIDISetup: return "Audio MIDI Setup"
        }
    }

    private func openURL(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }
}

/// Best-effort hardware volume, used only by the Multi-Output fallback path
/// (the custom engine applies gain itself, in the C core).
enum HardwareVolume {
    static func set(_ deviceID: AudioObjectID, scalar: Float) {
        let value = Float32(min(max(scalar, 0), 1))
        let scope = kAudioObjectPropertyScopeOutput
        let main = AudioObjectPropertyAddress(kAudioDevicePropertyVolumeScalar, scope, kAudioObjectPropertyElementMain)
        if CA.isSettable(deviceID, main) {
            try? CA.set(deviceID, main, value)
            return
        }
        for channel: UInt32 in 1...2 {
            let addr = AudioObjectPropertyAddress(kAudioDevicePropertyVolumeScalar, scope, channel)
            if CA.isSettable(deviceID, addr) { try? CA.set(deviceID, addr, value) }
        }
    }
}
