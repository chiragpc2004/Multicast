import AudioToolbox
import CoreAudio
import Foundation
import os

/// A CoreAudio call failed. Carries the OSStatus as a four-char code when it is one.
struct CoreAudioError: Error, CustomStringConvertible, Equatable {
    let status: OSStatus
    let operation: String

    var description: String { "\(operation) failed (\(CoreAudioError.describe(status)))" }

    static func describe(_ status: OSStatus) -> String {
        let n = UInt32(bitPattern: status)
        let bytes = [UInt8(n >> 24 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)]
        if bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) {
            return "'\(String(decoding: bytes, as: UTF8.self))'"
        }
        return "\(status)"
    }
}

@inline(__always)
func caCheck(_ status: OSStatus, _ operation: @autoclosure () -> String) throws {
    guard status == noErr else { throw CoreAudioError(status: status, operation: operation()) }
}

extension AudioObjectPropertyAddress {
    init(_ selector: AudioObjectPropertySelector,
         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
         _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) {
        self.init(mSelector: selector, mScope: scope, mElement: element)
    }
}

/// Thin, typed wrappers over the AudioObject property API. Not for use on
/// real-time threads (they allocate and may block).
enum CA {
    static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    static func has(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var addr = address
        return AudioObjectHasProperty(id, &addr)
    }

    static func isSettable(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var addr = address
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(id, &addr, &settable) == noErr && settable.boolValue
    }

    /// Reads a fixed-size (POD) property.
    static func get<T>(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress, initial: T) throws -> T {
        var addr = address
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        try caCheck(AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value),
                    "get \(fourCC(address.mSelector)) on \(id)")
        return value
    }

    /// Reads a fixed-size property with a qualifier.
    static func get<T, Q>(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress,
                          qualifier: Q, initial: T) throws -> T {
        var addr = address
        var value = initial
        var q = qualifier
        var size = UInt32(MemoryLayout<T>.size)
        try caCheck(AudioObjectGetPropertyData(id, &addr, UInt32(MemoryLayout<Q>.size), &q, &size, &value),
                    "get \(fourCC(address.mSelector)) on \(id)")
        return value
    }

    /// Reads a variable-length array property.
    static func getArray<T>(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress, of: T.Type) throws -> [T] {
        var addr = address
        var size: UInt32 = 0
        try caCheck(AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size), "size \(fourCC(address.mSelector))")
        let count = Int(size) / MemoryLayout<T>.stride
        guard count > 0 else { return [] }
        return try [T](unsafeUninitializedCapacity: count) { buffer, initialized in
            initialized = 0
            guard let base = buffer.baseAddress else { return }
            var ioSize = size
            try caCheck(AudioObjectGetPropertyData(id, &addr, 0, nil, &ioSize, base),
                        "get \(fourCC(address.mSelector))")
            initialized = min(count, Int(ioSize) / MemoryLayout<T>.stride)
        }
    }

    static func getString(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> String? {
        var addr = address
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0)
        }
        guard status == noErr, let cf = value?.takeRetainedValue() else { return nil }
        return cf as String
    }

    static func set<T>(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress, _ value: T) throws {
        var addr = address
        var v = value
        try caCheck(AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<T>.size), &v),
                    "set \(fourCC(address.mSelector)) on \(id)")
    }

    static func fourCC(_ v: UInt32) -> String {
        let bytes = [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
        return bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) ? String(decoding: bytes, as: UTF8.self) : String(v)
    }

    // MARK: - Common device queries

    static func allDeviceIDs() -> [AudioObjectID] {
        (try? getArray(systemObject, .init(kAudioHardwarePropertyDevices), of: AudioObjectID.self)) ?? []
    }

    static func deviceID(forUID uid: String) -> AudioObjectID? {
        allDeviceIDs().first { getString($0, .init(kAudioDevicePropertyDeviceUID)) == uid }
    }

    static func defaultOutputDevice() -> AudioObjectID? {
        let id = (try? get(systemObject, .init(kAudioHardwarePropertyDefaultOutputDevice),
                           initial: AudioObjectID(kAudioObjectUnknown))) ?? AudioObjectID(kAudioObjectUnknown)
        return id == kAudioObjectUnknown ? nil : id
    }

    static func setDefaultOutputDevice(_ id: AudioObjectID) throws {
        try set(systemObject, .init(kAudioHardwarePropertyDefaultOutputDevice), id)
    }

    static func channelCount(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var addr = AudioObjectPropertyAddress(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// Output latency the HAL reports beyond the render timestamp, in frames:
    /// device latency + safety offset + first output stream's latency. (The IO
    /// buffer is not added: the AUHAL render timestamp already marks when the
    /// buffer's first frame is due, which is what the engine aligns on.)
    /// Bluetooth devices often under-report this; it is a starting point that
    /// the per-device trim corrects.
    static func outputLatencyFrames(_ id: AudioObjectID) -> UInt32 {
        let out = kAudioObjectPropertyScopeOutput
        let device = (try? get(id, .init(kAudioDevicePropertyLatency, out), initial: UInt32(0))) ?? 0
        let safety = (try? get(id, .init(kAudioDevicePropertySafetyOffset, out), initial: UInt32(0))) ?? 0
        var stream: UInt32 = 0
        if let streams = try? getArray(id, .init(kAudioDevicePropertyStreams, out), of: AudioStreamID.self),
           let first = streams.first {
            stream = (try? get(first, .init(kAudioStreamPropertyLatency), initial: UInt32(0))) ?? 0
        }
        return device &+ safety &+ stream
    }

    /// The audio-object ID that represents a process, if it is a CoreAudio client.
    static func processObject(pid: pid_t) -> AudioObjectID? {
        let id = try? get(systemObject, .init(kAudioHardwarePropertyTranslatePIDToProcessObject),
                          qualifier: pid, initial: AudioObjectID(kAudioObjectUnknown))
        guard let id, id != kAudioObjectUnknown else { return nil }
        return id
    }
}

/// Host-clock helpers shared by the engine and tests.
enum HostClock {
    static let ticksPerSecond: Double = mc_host_ticks_per_second()
    static func now() -> UInt64 { mc_host_now() }
    static func seconds(from a: UInt64, to b: UInt64) -> Double {
        b >= a ? Double(b - a) / ticksPerSecond : -Double(a - b) / ticksPerSecond
    }
}
