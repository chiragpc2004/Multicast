import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import os
import ScreenCaptureKit

/// Secondary capture path: ScreenCaptureKit system audio. Works without the
/// 14.2 tap API but **cannot mute** the original output, so macOS keeps
/// playing system audio on the default device. AppModel therefore makes one
/// selected device the default output ("anchor") and the engine mirrors to
/// the rest. The anchor can't be delayed, so mirrors lag it by the buffer.
final class ScreenCaptureKitCapture: NSObject, AudioCaptureSource, SCStreamOutput, SCStreamDelegate {
    let displayName = "ScreenCaptureKit"
    let mutesSystemOutput = false
    let sampleRate: Double
    var onFailure: ((Error) -> Void)?

    private var stream: SCStream?
    private var filter: SCContentFilter?
    private let queue = DispatchQueue(label: "app.multicast.sck-audio", qos: .userInteractive)
    // Touched only on `queue` once capture starts (and torn down after the stream stops).
    private var context: UnsafeMutablePointer<mc_capture_ctx>?

    init(sampleRate: Double = 48_000) {
        self.sampleRate = sampleRate
    }

    deinit { stop() }

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the system prompt the first time; afterwards the user must use System Settings.
    @discardableResult
    static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    func prepare() async throws {
        guard Self.hasPermission || Self.requestPermission() else { throw CaptureError.screenRecordingDenied }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw CaptureError.screenRecordingDenied
        }
        guard let display = content.displays.first else { throw CaptureError.noDisplay }
        filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
    }

    func start(into fanout: OpaquePointer) async throws {
        guard let filter else { throw CaptureError.notPrepared }
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true     // never re-capture our own outputs
        config.sampleRate = Int(sampleRate)
        config.channelCount = 2
        // Video is mandatory in SCK; make it as cheap as possible.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.queueDepth = 3

        let ctx = UnsafeMutablePointer<mc_capture_ctx>.allocate(capacity: 1)
        ctx.initialize(to: mc_capture_ctx(fanout: fanout, sample_rate: sampleRate,
                                          host_ticks_per_sec: HostClock.ticksPerSecond))
        queue.sync { context = ctx }

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)  // drained, avoids SCK warnings
            try await stream.startCapture()
        } catch {
            releaseContext()
            throw error
        }
        self.stream = stream
        Log.capture.info("ScreenCaptureKit capture running at \(self.sampleRate) Hz")
    }

    func stop() {
        if let stream {
            // stopCapture is async; block briefly so stop() keeps its synchronous contract.
            let done = DispatchSemaphore(value: 0)
            stream.stopCapture { _ in done.signal() }
            _ = done.wait(timeout: .now() + 2)
            try? stream.removeStreamOutput(self, type: .audio)
            try? stream.removeStreamOutput(self, type: .screen)
            self.stream = nil
        }
        releaseContext()
    }

    private func releaseContext() {
        // Drain the handler queue so no callback is mid-write when we free.
        queue.sync {
            if let context {
                context.deinitialize(count: 1)
                context.deallocate()
                self.context = nil
            }
        }
    }

    // MARK: SCStreamOutput (runs on `queue`; a normal-priority dispatch queue, not an IOProc)

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, let ctx = context, sampleBuffer.isValid else { return }
        let frames = UInt32(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frames > 0 else { return }
        let pts = sampleBuffer.presentationTimeStamp
        let host: UInt64 = pts.isValid ? CMClockConvertHostTimeToSystemUnits(pts) : 0
        try? sampleBuffer.withAudioBufferList { list, _ in
            mc_fanout_write_abl(ctx, list.unsafePointer, frames, host)
        }
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Log.capture.error("ScreenCaptureKit stopped: \(error.localizedDescription, privacy: .public)")
        DispatchQueue.main.async { [weak self] in self?.onFailure?(error) }
    }
}
