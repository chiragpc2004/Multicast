import Foundation

/// How system audio gets into the engine. Kept behind a protocol so an
/// AudioServerPlugIn virtual driver can be dropped in later without touching
/// the engine (it would just be another source that writes into the fan-out).
protocol AudioCaptureSource: AnyObject {
    var displayName: String { get }
    /// Rate of the delivered stream; valid after `prepare()`.
    var sampleRate: Double { get }
    /// True if this source silences the original system output while
    /// capturing (process tap). If false, macOS keeps playing system audio to
    /// the default output itself and the engine must not also drive that device.
    var mutesSystemOutput: Bool { get }
    /// Called (on the main queue) if capture fails after starting.
    var onFailure: ((Error) -> Void)? { get set }

    /// Permission checks and resource creation. Does not produce audio yet.
    func prepare() async throws
    /// Begin writing into the given `mc_fanout *`.
    func start(into fanout: OpaquePointer) async throws
    /// Synchronous: when it returns, the source no longer touches the fan-out.
    func stop()
}

enum CaptureMethod: String, CaseIterable, Identifiable, Codable {
    case automatic, processTap, screenCaptureKit, systemMultiOutput

    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .processTap: return "Core Audio tap (macOS 14.2+)"
        case .screenCaptureKit: return "ScreenCaptureKit"
        case .systemMultiOutput: return "System Multi-Output (fallback)"
        }
    }

    /// What `.automatic` resolves to on this OS.
    var resolved: CaptureMethod {
        guard self == .automatic else { return self }
        if #available(macOS 14.2, *) { return .processTap }
        return .screenCaptureKit
    }
}

enum CaptureError: LocalizedError, Equatable {
    case ownProcessNotRegistered
    case tapUnavailable
    case unsupportedFormat(String)
    case screenRecordingDenied
    case noDisplay
    case notPrepared

    var errorDescription: String? {
        switch self {
        case .ownProcessNotRegistered:
            return "MultiCast couldn't identify its own audio process, so it can't exclude itself from the capture. Try again in a moment."
        case .tapUnavailable:
            return "System audio taps need macOS 14.2 or later."
        case .unsupportedFormat(let s):
            return "Captured audio is in an unsupported format (\(s))."
        case .screenRecordingDenied:
            return "Screen & System Audio Recording permission is off for MultiCast. Turn it on in System Settings › Privacy & Security."
        case .noDisplay:
            return "ScreenCaptureKit found no display to attach the audio capture to."
        case .notPrepared:
            return "Capture was started before it was prepared."
        }
    }
}
