import CoreAudio
import Foundation
import os

/// Creates and destroys the aggregate devices MultiCast uses:
///  * the **fallback** path: a stacked ("Multi-Output") aggregate the OS
///    drives directly, with the HAL's own drift compensation;
///  * the private aggregate that hosts a **process tap** for capture.
enum AggregateDeviceFactory {

    struct SubDevice {
        let uid: String
        /// Extra output latency in frames (used to align devices in the fallback path).
        var extraLatencyFrames: UInt32 = 0
    }

    /// Fallback: a Multi-Output-style aggregate. The first sub-device is the
    /// clock master; every other sub-device gets HAL drift compensation.
    /// It is public (not private) because it has to be selectable as the
    /// system default output.
    static func createMultiOutput(name: String, subDevices: [SubDevice]) throws -> (id: AudioObjectID, uid: String) {
        guard let master = subDevices.first else {
            throw CoreAudioError(status: kAudioHardwareIllegalOperationError, operation: "create multi-output (no devices)")
        }
        let uid = MultiCastIDs.multiOutputPrefix + UUID().uuidString
        let subs: [[String: Any]] = subDevices.map { sub in
            var d: [String: Any] = [
                kAudioSubDeviceUIDKey: sub.uid,
                kAudioSubDeviceDriftCompensationKey: sub.uid == master.uid ? 0 : 1,
            ]
            if sub.extraLatencyFrames > 0 { d[kAudioSubDeviceExtraOutputLatencyKey] = sub.extraLatencyFrames }
            return d
        }
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: name,
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceIsStackedKey: 1,     // Multi-Output: every sub-device plays the same channels
            kAudioAggregateDeviceIsPrivateKey: 0,
            kAudioAggregateDeviceMainSubDeviceKey: master.uid,
            kAudioAggregateDeviceClockDeviceKey: master.uid,
            kAudioAggregateDeviceSubDeviceListKey: subs,
        ]
        var id = AudioObjectID(kAudioObjectUnknown)
        try caCheck(AudioHardwareCreateAggregateDevice(description as CFDictionary, &id), "create multi-output aggregate")
        Log.engine.info("created multi-output aggregate \(id) with \(subDevices.count) sub-devices")
        return (id, uid)
    }

    /// Private aggregate whose only input is the given process tap, clocked by
    /// `clockDeviceUID` (normally the current default output).
    @available(macOS 14.2, *)
    static func createTapAggregate(tapUUID: String, clockDeviceUID: String) throws -> (id: AudioObjectID, uid: String) {
        let uid = MultiCastIDs.tapAggregatePrefix + UUID().uuidString
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MultiCast Capture",
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceMainSubDeviceKey: clockDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceTapAutoStartKey: 1,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: clockDeviceUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: 1,
                kAudioSubTapUIDKey: tapUUID,
            ]],
        ]
        var id = AudioObjectID(kAudioObjectUnknown)
        try caCheck(AudioHardwareCreateAggregateDevice(description as CFDictionary, &id), "create tap aggregate")
        return (id, uid)
    }

    static func destroy(_ id: AudioObjectID) {
        let status = AudioHardwareDestroyAggregateDevice(id)
        if status != noErr {
            Log.engine.error("destroy aggregate \(id) failed: \(CoreAudioError.describe(status), privacy: .public)")
        }
    }

    /// Destroys any MultiCast aggregate still registered (e.g. after a crash).
    /// Includes hidden devices, which the device list filters out.
    @discardableResult
    static func destroyLeftovers() -> Int {
        var count = 0
        for id in CA.allDeviceIDs() {
            guard let uid = CA.getString(id, .init(kAudioDevicePropertyDeviceUID)), MultiCastIDs.isOurs(uid) else { continue }
            let transport = (try? CA.get(id, .init(kAudioDevicePropertyTransportType), initial: UInt32(0))) ?? 0
            guard transport == kAudioDeviceTransportTypeAggregate else { continue }
            Log.recovery.notice("destroying leftover aggregate \(uid, privacy: .public)")
            destroy(id)
            count += 1
        }
        return count
    }
}
