import AudioToolbox
import CoreAudio
import Foundation
import os

/// Primary capture path (macOS 14.2+): a global Core Audio process tap that
/// excludes MultiCast itself and **mutes** the tapped audio on its original
/// device while we read it. That is what lets us "be the system output"
/// without a driver: everything the Mac plays is silenced at the source and
/// re-emitted only through our per-device outputs, so nothing doubles up.
///
/// Requires the "System Audio Recording" TCC permission
/// (NSAudioCaptureUsageDescription). If the user denies it the tap delivers
/// silence rather than an error; the UI surfaces that heuristically.
@available(macOS 14.2, *)
final class ProcessTapCapture: AudioCaptureSource {
    let displayName = "Core Audio tap"
    let mutesSystemOutput = true
    private(set) var sampleRate: Double = 48_000
    var onFailure: ((Error) -> Void)?

    /// Device whose clock drives the capture aggregate (the default output).
    let clockDeviceUID: String

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var tapUUID: UUID?
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var context: UnsafeMutablePointer<mc_capture_ctx>?

    init(clockDeviceUID: String) {
        self.clockDeviceUID = clockDeviceUID
    }

    deinit { stop() }

    func prepare() async throws {
        guard tapID == kAudioObjectUnknown else { return }
        // We must exclude our own process, or the tap would capture (and mute)
        // our own outputs → feedback. Refuse to run if we can't.
        guard let me = CA.processObject(pid: getpid()) else { throw CaptureError.ownProcessNotRegistered }

        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [me])
        description.name = "MultiCast system audio"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped   // unmutes by itself if we stop reading or crash

        var id = AudioObjectID(kAudioObjectUnknown)
        try caCheck(AudioHardwareCreateProcessTap(description, &id), "create process tap")
        tapID = id
        tapUUID = description.uuid

        let format = try CA.get(id, .init(kAudioTapPropertyFormat), initial: AudioStreamBasicDescription())
        let isFloat = format.mFormatID == kAudioFormatLinearPCM && (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        guard isFloat, format.mBitsPerChannel == 32, format.mSampleRate > 0 else {
            AudioHardwareDestroyProcessTap(id)
            tapID = AudioObjectID(kAudioObjectUnknown)
            throw CaptureError.unsupportedFormat("\(CA.fourCC(format.mFormatID)) \(format.mBitsPerChannel)-bit")
        }
        sampleRate = format.mSampleRate
        Log.capture.info("process tap ready: \(format.mSampleRate) Hz, \(format.mChannelsPerFrame) ch")
    }

    func start(into fanout: OpaquePointer) async throws {
        guard let uuid = tapUUID, tapID != kAudioObjectUnknown else { throw CaptureError.notPrepared }
        let aggregate = try AggregateDeviceFactory.createTapAggregate(tapUUID: uuid.uuidString,
                                                                      clockDeviceUID: clockDeviceUID)
        aggregateID = aggregate.id

        let ctx = UnsafeMutablePointer<mc_capture_ctx>.allocate(capacity: 1)
        ctx.initialize(to: mc_capture_ctx(fanout: fanout, sample_rate: sampleRate,
                                          host_ticks_per_sec: HostClock.ticksPerSecond))
        context = ctx

        var proc: AudioDeviceIOProcID?
        do {
            try caCheck(AudioDeviceCreateIOProcID(aggregate.id, mc_tap_ioproc_callback, ctx, &proc),
                        "create capture IOProc")
            procID = proc
            try caCheck(AudioDeviceStart(aggregate.id, proc), "start capture")
        } catch {
            stop()
            throw error
        }
        Log.capture.info("process tap capture running (clock: \(self.clockDeviceUID, privacy: .public))")
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)          // synchronous off the IO thread
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AggregateDeviceFactory.destroy(aggregateID)
        }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
            tapUUID = nil
        }
        if let context {
            context.deinitialize(count: 1)
            context.deallocate()
            self.context = nil
        }
    }
}
