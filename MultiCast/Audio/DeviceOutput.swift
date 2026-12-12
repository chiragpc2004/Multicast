import AudioToolbox
import CoreAudio
import Foundation
import os

/// One physical output device driven by its own AUHAL output unit and its own
/// ring buffer / drift-corrected resampler (an `mc_consumer` in the C core).
///
/// Lifetime rules (enforced by `AudioEngine`):
///  1. the consumer is removed from the fan-out route table *before* `close()`,
///  2. `close()` stops and disposes the AU, after which CoreAudio guarantees no
///     further render callbacks, and only then is the consumer freed.
@MainActor
final class DeviceOutput {
    let uid: String
    let name: String
    let deviceID: AudioObjectID
    let deviceRate: Double
    /// Opaque `mc_consumer *`. Owned by this object.
    let consumer: OpaquePointer
    private var unit: AudioUnit?
    private(set) var isRunning = false

    init(device: AudioDevice, sourceRate: Double, targetMs: Double, ringSeconds: Double = 2.0,
         preferredBufferFrames: UInt32?) throws {
        uid = device.uid
        name = device.name
        deviceID = device.objectID
        let rate = device.nominalSampleRate > 0 ? device.nominalSampleRate : 48_000
        deviceRate = rate
        guard let c = mc_consumer_create(sourceRate, rate, ringSeconds, targetMs, HostClock.ticksPerSecond) else {
            throw CoreAudioError(status: kAudio_MemFullError, operation: "allocate ring for \(device.name)")
        }
        consumer = c
        do {
            if let frames = preferredBufferFrames { Self.trySetBufferSize(device.objectID, frames) }
            unit = try Self.makeUnit(deviceID: device.objectID, rate: rate, consumer: c)
        } catch {
            mc_consumer_destroy(c)
            throw error
        }
    }

    deinit {
        // close() must have run on the main actor already (AudioEngine does
        // this). As a last resort dispose here; the consumer outlives the AU.
        if let unit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        mc_consumer_destroy(consumer)
    }

    func start() throws {
        guard let unit, !isRunning else { return }
        try caCheck(AudioOutputUnitStart(unit), "start output on \(name)")
        isRunning = true
        Log.engine.info("output started: \(self.name, privacy: .public) @ \(self.deviceRate) Hz")
    }

    /// Stops and disposes the AU. Synchronous: when this returns the render
    /// callback will never run again.
    func close() {
        guard let unit else { return }
        if isRunning { AudioOutputUnitStop(unit) }
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
        self.unit = nil
        isRunning = false
        Log.engine.info("output closed: \(self.name, privacy: .public)")
    }

    func setGain(_ gain: Float) { mc_consumer_set_gain(consumer, gain) }
    func setTargetLatency(ms: Double) { mc_consumer_set_target_ms(consumer, ms) }
    func setDriftCorrection(_ on: Bool) { mc_consumer_set_drift_correction(consumer, on) }

    func stats() -> mc_consumer_stats {
        var s = mc_consumer_stats()
        mc_consumer_get_stats(consumer, &s)
        return s
    }

    // MARK: - AUHAL setup

    private static func makeUnit(deviceID: AudioObjectID, rate: Double, consumer: OpaquePointer) throws -> AudioUnit {
        var desc = AudioComponentDescription(componentType: kAudioUnitType_Output,
                                             componentSubType: kAudioUnitSubType_HALOutput,
                                             componentManufacturer: kAudioUnitManufacturer_Apple,
                                             componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &desc) else {
            throw CoreAudioError(status: kAudioUnitErr_InvalidElement, operation: "find AUHAL")
        }
        var maybeUnit: AudioUnit?
        try caCheck(AudioComponentInstanceNew(component, &maybeUnit), "create AUHAL")
        guard let unit = maybeUnit else {
            throw CoreAudioError(status: kAudioUnitErr_FailedInitialization, operation: "create AUHAL")
        }
        do {
            var dev = deviceID
            try caCheck(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                             &dev, UInt32(MemoryLayout<AudioObjectID>.size)), "bind AUHAL to device")

            // We hand the AU stereo Float32 non-interleaved at the device's
            // nominal rate; the AU maps it onto the device's channel layout.
            // (Our resampler already handles src→device rate, so no AU SRC runs.)
            var format = AudioStreamBasicDescription(
                mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
                mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
            try caCheck(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                                             &format, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)),
                        "set AUHAL stream format")

            var callback = AURenderCallbackStruct(inputProc: mc_auhal_render_callback,
                                                  inputProcRefCon: UnsafeMutableRawPointer(consumer))
            try caCheck(AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                                             &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)),
                        "set render callback")
            try caCheck(AudioUnitInitialize(unit), "initialize AUHAL")
            return unit
        } catch {
            AudioComponentInstanceDispose(unit)
            throw error
        }
    }

    private static func trySetBufferSize(_ id: AudioObjectID, _ frames: UInt32) {
        let addr = AudioObjectPropertyAddress(kAudioDevicePropertyBufferFrameSize)
        guard CA.isSettable(id, addr) else { return }
        do { try CA.set(id, addr, frames) } catch {
            Log.engine.notice("buffer size \(frames) refused on \(id): \(String(describing: error), privacy: .public)")
        }
    }
}
