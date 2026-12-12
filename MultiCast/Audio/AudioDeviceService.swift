import Combine
import CoreAudio
import Foundation
import os

/// A snapshot of one output-capable audio device.
struct AudioDevice: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable { case bluetooth, bluetoothLE, builtIn, usb, hdmi, airPlay, aggregate, virtual, other }

    var id: String { uid }
    let objectID: AudioObjectID
    let uid: String
    let name: String
    let kind: Kind
    let transportType: UInt32
    let nominalSampleRate: Double
    let outputChannels: Int
    let isAlive: Bool
    /// HAL-reported presentation latency (frames → ms at the nominal rate).
    let reportedLatencyMs: Double

    var isBluetooth: Bool { kind == .bluetooth || kind == .bluetoothLE }

    static func kind(for transport: UInt32) -> Kind {
        switch transport {
        case kAudioDeviceTransportTypeBluetooth: return .bluetooth
        case kAudioDeviceTransportTypeBluetoothLE: return .bluetoothLE
        case kAudioDeviceTransportTypeBuiltIn: return .builtIn
        case kAudioDeviceTransportTypeUSB: return .usb
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return .hdmi
        case kAudioDeviceTransportTypeAirPlay: return .airPlay
        case kAudioDeviceTransportTypeAggregate: return .aggregate
        case kAudioDeviceTransportTypeVirtual: return .virtual
        default: return .other
        }
    }

    var symbolName: String {
        switch kind {
        case .bluetooth, .bluetoothLE: return outputChannels <= 2 && name.localizedCaseInsensitiveContains("pods")
            ? "airpodspro" : "headphones"
        case .builtIn: return "laptopcomputer"
        case .usb: return "cable.connector"
        case .hdmi: return "tv"
        case .airPlay: return "airplayaudio"
        case .aggregate, .virtual: return "square.stack.3d.up"
        case .other: return "speaker.wave.2"
        }
    }
}

/// Live list of output devices, driven by CoreAudio property listeners.
@MainActor
final class AudioDeviceService: ObservableObject {
    enum Event: Equatable {
        case listChanged(added: Set<String>, removed: Set<String>)
        case died(uid: String)
        case formatChanged(uid: String)
        case defaultOutputChanged(uid: String?)
    }

    @Published private(set) var devices: [AudioDevice] = []
    @Published private(set) var defaultOutputUID: String?
    let events = PassthroughSubject<Event, Never>()

    private typealias Registration = (object: AudioObjectID, address: AudioObjectPropertyAddress,
                                      block: AudioObjectPropertyListenerBlock)
    private var systemRegistrations: [Registration] = []
    private var deviceRegistrations: [AudioObjectID: [Registration]] = [:]
    private var refreshScheduled = false

    init() {
        refresh(emit: false)
        let systemSelectors = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice]
        for selector in systemSelectors {
            listen(CA.systemObject, .init(selector), into: &systemRegistrations) { [weak self] in
                guard let self else { return }
                if selector == kAudioHardwarePropertyDefaultOutputDevice {
                    let uid = CA.defaultOutputDevice().flatMap { CA.getString($0, .init(kAudioDevicePropertyDeviceUID)) }
                    self.defaultOutputUID = uid
                    self.events.send(.defaultOutputChanged(uid: uid))
                } else {
                    self.scheduleRefresh()
                }
            }
        }
    }

    func stopListening() {
        for r in systemRegistrations { remove(r) }
        systemRegistrations.removeAll()
        for (_, regs) in deviceRegistrations { regs.forEach(remove) }
        deviceRegistrations.removeAll()
    }

    func device(uid: String) -> AudioDevice? { devices.first { $0.uid == uid } }

    /// Current CoreAudio object ID for a UID (IDs can change across reconnects; UIDs don't).
    func objectID(forUID uid: String) -> AudioObjectID? { device(uid: uid)?.objectID ?? CA.deviceID(forUID: uid) }

    func setDefaultOutput(uid: String) throws {
        guard let id = CA.deviceID(forUID: uid) else {
            throw CoreAudioError(status: kAudioHardwareBadDeviceError, operation: "find device \(uid)")
        }
        try CA.setDefaultOutputDevice(id)
    }

    // MARK: - Snapshotting

    /// Coalesces bursts of notifications (a BT connect fires several).
    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated {
                self?.refreshScheduled = false
                self?.refresh(emit: true)
            }
        }
    }

    func refresh(emit: Bool) {
        let old = Set(devices.map(\.uid))
        var snapshot: [AudioDevice] = []
        for id in CA.allDeviceIDs() {
            guard let device = Self.snapshot(id) else { continue }
            snapshot.append(device)
        }
        snapshot.sort { lhs, rhs in
            if lhs.isBluetooth != rhs.isBluetooth { return lhs.isBluetooth }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        devices = snapshot
        defaultOutputUID = CA.defaultOutputDevice().flatMap { CA.getString($0, .init(kAudioDevicePropertyDeviceUID)) }
        rebindDeviceListeners()
        let now = Set(snapshot.map(\.uid))
        if emit, old != now {
            let added = now.subtracting(old).sorted().joined(separator: ", ")
            let removed = old.subtracting(now).sorted().joined(separator: ", ")
            Log.devices.info("device list changed: +[\(added, privacy: .public)] -[\(removed, privacy: .public)]")
            events.send(.listChanged(added: now.subtracting(old), removed: old.subtracting(now)))
        }
    }

    private static func snapshot(_ id: AudioObjectID) -> AudioDevice? {
        let outputs = CA.channelCount(id, scope: kAudioObjectPropertyScopeOutput)
        guard outputs > 0, let uid = CA.getString(id, .init(kAudioDevicePropertyDeviceUID)) else { return nil }
        if MultiCastIDs.isOurs(uid) { return nil }   // never list our own aggregates
        let hidden = (try? CA.get(id, .init(kAudioDevicePropertyIsHidden), initial: UInt32(0))) ?? 0
        if hidden != 0 { return nil }
        let name = CA.getString(id, .init(kAudioObjectPropertyName)) ?? uid
        let transport = (try? CA.get(id, .init(kAudioDevicePropertyTransportType), initial: UInt32(0))) ?? 0
        let rate = (try? CA.get(id, .init(kAudioDevicePropertyNominalSampleRate), initial: Float64(0))) ?? 0
        let alive = (try? CA.get(id, .init(kAudioDevicePropertyDeviceIsAlive), initial: UInt32(1))) ?? 1
        let latencyFrames = CA.outputLatencyFrames(id)
        let latencyMs = rate > 0 ? Double(latencyFrames) / rate * 1000.0 : 0
        return AudioDevice(objectID: id, uid: uid, name: name, kind: AudioDevice.kind(for: transport),
                           transportType: transport, nominalSampleRate: rate, outputChannels: outputs,
                           isAlive: alive != 0, reportedLatencyMs: latencyMs)
    }

    // MARK: - Listeners

    private func rebindDeviceListeners() {
        let current = Set(devices.map(\.objectID))
        for (id, regs) in deviceRegistrations where !current.contains(id) {
            regs.forEach(remove)
            deviceRegistrations[id] = nil
        }
        for device in devices where deviceRegistrations[device.objectID] == nil {
            var regs: [Registration] = []
            let uid = device.uid
            listen(device.objectID, .init(kAudioDevicePropertyDeviceIsAlive), into: &regs) { [weak self] in
                guard let self else { return }
                let alive = (try? CA.get(device.objectID, .init(kAudioDevicePropertyDeviceIsAlive), initial: UInt32(0))) ?? 0
                if alive == 0 {
                    Log.devices.notice("device died: \(uid, privacy: .public)")
                    self.events.send(.died(uid: uid))
                }
                self.scheduleRefresh()
            }
            for selector in [kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyStreamConfiguration] {
                let scope = selector == kAudioDevicePropertyStreamConfiguration ? kAudioObjectPropertyScopeOutput
                                                                                 : kAudioObjectPropertyScopeGlobal
                listen(device.objectID, .init(selector, scope), into: &regs) { [weak self] in
                    Log.devices.info("format changed: \(uid, privacy: .public)")
                    self?.events.send(.formatChanged(uid: uid))
                    self?.scheduleRefresh()
                }
            }
            deviceRegistrations[device.objectID] = regs
        }
    }

    private func listen(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress,
                        into list: inout [Registration], _ handler: @escaping @MainActor () -> Void) {
        var addr = address
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            // Delivered on the main queue (see below), so this is main-actor code.
            MainActor.assumeIsolated { handler() }
        }
        let status = AudioObjectAddPropertyListenerBlock(object, &addr, DispatchQueue.main, block)
        if status == noErr {
            list.append((object, address, block))
        } else {
            Log.devices.error("listener \(CA.fourCC(address.mSelector), privacy: .public) on \(object) failed: \(status)")
        }
    }

    private func remove(_ r: Registration) {
        var addr = r.address
        AudioObjectRemovePropertyListenerBlock(r.object, &addr, DispatchQueue.main, r.block)
    }
}
