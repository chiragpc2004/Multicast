import CoreAudio
import Foundation
import os

/// A capture source that synthesises beeps on its own clock (the host clock).
/// Used for bring-up ("do both devices play the same tone in sync?") and for
/// trimming delays by ear: it alternates a 200 ms beep left / right each second.
final class TestToneSource: AudioCaptureSource {
    let displayName = "Test tone"
    let mutesSystemOutput = false
    let sampleRate: Double
    var onFailure: ((Error) -> Void)?

    private let queue = DispatchQueue(label: "app.multicast.tone", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var tone: OpaquePointer?          // mc_tone *, only touched on `queue`
    private let frequency: Double

    init(sampleRate: Double = 48_000, frequency: Double = 880) {
        self.sampleRate = sampleRate
        self.frequency = frequency
    }

    deinit { stop() }

    func prepare() async throws {}

    func start(into fanout: OpaquePointer) async throws {
        guard let t = mc_tone_create(sampleRate, frequency, 0.25, HostClock.ticksPerSecond) else {
            throw CoreAudioError(status: kAudio_MemFullError, operation: "create test tone")
        }
        queue.sync { tone = t }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .microseconds(500))
        timer.setEventHandler { [weak self] in
            guard let self, let tone = self.tone else { return }
            mc_tone_pump(tone, fanout, HostClock.now())
        }
        self.timer = timer
        timer.resume()
        Log.capture.info("test tone running at \(self.sampleRate) Hz")
    }

    func stop() {
        timer?.cancel()
        timer = nil
        queue.sync {                          // wait out any in-flight pump
            if let tone { mc_tone_destroy(tone) }
            tone = nil
        }
    }
}
