import Combine
import Foundation
import os

/// Live per-device status shown in the UI.
struct DeviceRuntime: Equatable {
    enum Phase: Equatable {
        case priming, playing, stalled, lost, retrying(attempt: Int), failed(String)
    }
    var phase: Phase = .priming
    var bufferMs: Double = 0
    var driftPPM: Double = 0
    var underruns: UInt64 = 0
    var resyncs: UInt64 = 0
    var level: Double = 0
    var targetMs: Double = 0
}

/// Latency alignment and health monitoring.
///
/// Alignment: every device's sound leaves the speaker at
///     presentation_d = target_d + halLatency_d
/// We want presentation_d = P + trim_d (trim = the user's delay slider), so
///     target_d = P + trim_d − halLatency_d.
/// P is the smallest value that keeps every target ≥ the base buffer:
///     target_d = base + (trim_d − hal_d) − min_k(trim_k − hal_k)
/// The C core then holds each ring at its target, and the drift controller
/// keeps it there as the clocks wander.
@MainActor
final class SyncController: ObservableObject {
    enum HealthEvent: Equatable {
        case outputStalled(uid: String)
        case captureStalled
        case captureSilent(seconds: Int)
    }

    @Published private(set) var runtime: [String: DeviceRuntime] = [:]
    var onHealthEvent: ((HealthEvent) -> Void)?

    private weak var engine: AudioEngine?
    private var timer: Timer?
    private var lastCaptured: UInt64 = 0
    private var lastCaptureAdvance = Date()
    private var lastLoud = Date()
    private var firstSeen: [String: Date] = [:]
    private var reportedStall: Set<String> = []
    private var reportedCaptureStall = false
    private var reportedSilence = false

    // MARK: - Pure alignment math (unit-tested)

    struct AlignmentInput: Equatable {
        var uid: String
        var halLatencyMs: Double
        var trimMs: Double
    }

    nonisolated static func targets(for devices: [AlignmentInput], baseMs: Double) -> [String: Double] {
        guard let minRel = devices.map({ $0.trimMs - $0.halLatencyMs }).min() else { return [:] }
        var out: [String: Double] = [:]
        for d in devices { out[d.uid] = baseMs + (d.trimMs - d.halLatencyMs) - minRel }
        return out
    }

    /// Fallback (Multi-Output aggregate) equivalent: extra latency frames per sub-device.
    nonisolated static func extraLatencyFrames(for devices: [AlignmentInput], sampleRate: Double) -> [String: UInt32] {
        targets(for: devices, baseMs: 0).mapValues { UInt32(max(0, ($0 / 1000.0 * sampleRate).rounded())) }
    }

    // MARK: - Monitoring

    func attach(_ engine: AudioEngine) {
        self.engine = engine
        firstSeen.removeAll()
        lastCaptured = engine.framesCaptured
        lastCaptureAdvance = Date()
        lastLoud = Date()
        reportedStall.removeAll()
        reportedCaptureStall = false
        reportedSilence = false
        timer?.invalidate()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func detach() {
        timer?.invalidate()
        timer = nil
        engine = nil
        runtime.removeAll()
    }

    /// AppModel sets non-engine phases (lost / retrying / failed) here.
    func setPhase(_ phase: DeviceRuntime.Phase, for uid: String) {
        var r = runtime[uid] ?? DeviceRuntime()
        r.phase = phase
        runtime[uid] = r
    }

    func clear(uid: String) {
        runtime[uid] = nil
        firstSeen[uid] = nil
        reportedStall.remove(uid)
    }

    private func poll() {
        guard let engine else { return }
        let now = HostClock.now()
        var next = runtime
        var anyLoud = false

        for (uid, output) in engine.outputs {
            let s = output.stats()
            var r = next[uid] ?? DeviceRuntime()
            r.bufferMs = s.fill_ema_frames / engine.sourceRate * 1000.0
            r.driftPPM = s.correction_ppm
            r.underruns = s.underruns
            r.resyncs = s.hard_resyncs
            r.level = s.peak
            if s.peak > 1e-4 { anyLoud = true }

            // Heartbeat: a device that stops calling us (Bluetooth link
            // dropped the stream, device asleep) is reported, not ignored.
            if firstSeen[uid] == nil { firstSeen[uid] = Date() }
            let born = firstSeen[uid] ?? Date()
            let age = s.last_render_host == 0 ? Date().timeIntervalSince(born)
                                              : HostClock.seconds(from: s.last_render_host, to: now)
            if age > 1.5 {
                r.phase = .stalled
                if !reportedStall.contains(uid) {
                    reportedStall.insert(uid)
                    Log.sync.error("output stalled: \(uid, privacy: .public) (\(age, format: .fixed(precision: 1)) s)")
                    onHealthEvent?(.outputStalled(uid: uid))
                }
            } else {
                reportedStall.remove(uid)
                r.phase = s.state == Int32(MC_STATE_RUNNING.rawValue) ? .playing : .priming
            }
            next[uid] = r
        }
        // Drop runtime for outputs that are gone unless AppModel tracks them.
        for uid in next.keys where engine.outputs[uid] == nil {
            switch next[uid]?.phase {
            case .lost?, .retrying?, .failed?: break
            default: next[uid] = nil
            }
        }
        runtime = next

        // Capture liveness.
        let captured = engine.framesCaptured
        if captured != lastCaptured {
            lastCaptured = captured
            lastCaptureAdvance = Date()
            reportedCaptureStall = false
        } else if !engine.outputs.isEmpty, Date().timeIntervalSince(lastCaptureAdvance) > 2.0, !reportedCaptureStall {
            reportedCaptureStall = true
            Log.sync.error("capture stalled")
            onHealthEvent?(.captureStalled)
        }
        if anyLoud {
            lastLoud = Date()
            reportedSilence = false
        } else if !engine.outputs.isEmpty, !reportedSilence {
            let quiet = Date().timeIntervalSince(lastLoud)
            if quiet > 15 {
                reportedSilence = true
                onHealthEvent?(.captureSilent(seconds: Int(quiet)))
            }
        }
    }
}
