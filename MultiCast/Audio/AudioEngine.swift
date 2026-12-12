import CoreAudio
import Foundation
import os

/// The custom routing engine: one capture source → fan-out → N independent
/// device outputs, each with its own SPSC ring and drift-corrected resampler.
///
///     capture IOProc ──► mc_fanout ──► ring A ──► resampler A ──► AUHAL A ──► device A
///                                  └─► ring B ──► resampler B ──► AUHAL B ──► device B
///
/// All mutation happens on the main actor; the audio threads only ever see
/// the C core (route table swaps are RCU-style, see mc_fanout_set_routes).
@MainActor
final class AudioEngine {
    /// Opaque `mc_fanout *`, handed to capture sources.
    let fanout: OpaquePointer
    private(set) var sourceRate: Double
    private(set) var outputs: [String: DeviceOutput] = [:]

    init(sourceRate: Double) throws {
        guard let f = mc_fanout_create() else {
            throw CoreAudioError(status: kAudio_MemFullError, operation: "create fan-out")
        }
        fanout = f
        self.sourceRate = sourceRate
    }

    deinit {
        // Capture must be stopped and outputs closed by now (AppModel.stop()).
        mc_fanout_set_routes(fanout, nil, 0)
        mc_fanout_destroy(fanout)
    }

    /// Changing the source rate means every resampler is rebuilt. Callers
    /// re-add outputs afterwards.
    func resetSourceRate(_ rate: Double) {
        guard rate != sourceRate else { return }
        removeAll()
        sourceRate = rate
        Log.engine.info("source rate is now \(rate) Hz")
    }

    func addOutput(_ device: AudioDevice, targetMs: Double, gain: Float, driftCorrection: Bool,
                   bufferFrames: UInt32?) throws {
        if outputs[device.uid] != nil { removeOutput(uid: device.uid) }
        let output = try DeviceOutput(device: device, sourceRate: sourceRate, targetMs: targetMs,
                                      preferredBufferFrames: bufferFrames)
        output.setGain(gain)
        output.setDriftCorrection(driftCorrection)
        outputs[device.uid] = output
        publishRoutes()                      // start filling its ring; it primes before playing
        do {
            try output.start()
        } catch {
            outputs[device.uid] = nil
            publishRoutes()
            output.close()
            throw error
        }
    }

    func removeOutput(uid: String) {
        guard let output = outputs.removeValue(forKey: uid) else { return }
        publishRoutes()                      // producer can no longer reach its ring…
        output.close()                       // …and the device no longer calls into it.
    }                                        // DeviceOutput.deinit frees the consumer.

    func removeAll() {
        let all = outputs
        outputs.removeAll()
        publishRoutes()
        all.values.forEach { $0.close() }
    }

    var framesCaptured: UInt64 { mc_fanout_frames_written(fanout) }

    private func publishRoutes() {
        let consumers: [OpaquePointer?] = outputs.values.map { $0.consumer }
        consumers.withUnsafeBufferPointer { buf in
            mc_fanout_set_routes(fanout, buf.baseAddress, UInt32(buf.count))
        }
    }
}
