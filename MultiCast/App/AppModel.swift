import AppKit
import Combine
import CoreAudio
import Foundation
import os

/// Orchestrates devices, capture, engine, sync and recovery. All state lives
/// on the main actor; nothing here runs on an audio thread.
@MainActor
final class AppModel: ObservableObject {
    enum Status: Equatable { case idle, starting, routing, degraded }

    struct Banner: Identifiable, Equatable {
        enum Kind { case info, warning, error }
        let id = UUID()
        var kind: Kind
        var text: String
        var action: SystemLink?
        /// Banners with the same key replace each other (one per device / topic).
        var key: String
    }

    // Services
    let devices = AudioDeviceService()
    let settings = AppSettings()
    let deviceSettings = DeviceSettingsStore()
    let presets = PresetStore()
    let sync = SyncController()
    let battery = BatteryMonitor()
    private let restoreGuard = OutputRestoreGuard()

    // UI state
    @Published var selection: Set<String> { didSet { persistSelection() } }
    @Published private(set) var status: Status = .idle
    @Published private(set) var banners: [Banner] = []
    @Published private(set) var activeMethod: CaptureMethod?
    @Published private(set) var anchorUID: String?
    @Published var testToneEnabled = false

    // Engine state
    private var engine: AudioEngine?
    private var capture: AudioCaptureSource?
    private var multiOutput: (id: AudioObjectID, uid: String)?
    private var didChangeDefaultOutput = false
    private var generation = 0
    private var retryTasks: [String: Task<Void, Never>] = [:]
    private var retryAttempts: [String: Int] = [:]
    private var rebuildTasks: [String: Task<Void, Never>] = [:]
    private var multiOutputRebuild: Task<Void, Never>?
    private var captureRestarts = 0
    private var lastKnownLatencyMs: [String: Double] = [:]
    private var lastKnownName: [String: String] = [:]
    private var resumeAfterWake = false
    private var cancellables: Set<AnyCancellable> = []
    private var signalSources: [DispatchSourceSignal] = []

    private static let selectionKey = "selection.v1"
    private static let namesKey = "deviceNames.v1"
    private static let maxRetries = 8

    init() {
        selection = Set(UserDefaults.standard.stringArray(forKey: Self.selectionKey) ?? [])
        lastKnownName = (UserDefaults.standard.dictionary(forKey: Self.namesKey) as? [String: String]) ?? [:]
        restoreGuard.recoverIfNeeded()

        devices.events
            .sink { [weak self] event in self?.handle(event) }
            .store(in: &cancellables)
        devices.$devices
            .sink { [weak self] list in
                guard let self else { return }
                for d in list {
                    if d.reportedLatencyMs > 0 { self.lastKnownLatencyMs[d.uid] = d.reportedLatencyMs }
                    self.lastKnownName[d.uid] = d.name
                }
                UserDefaults.standard.set(self.lastKnownName, forKey: Self.namesKey)
            }
            .store(in: &cancellables)
        // Re-publish child changes so views observing the model refresh.
        for publisher in [devices.objectWillChange.eraseToAnyPublisher(),
                          sync.objectWillChange.eraseToAnyPublisher(),
                          deviceSettings.objectWillChange.eraseToAnyPublisher(),
                          settings.objectWillChange.eraseToAnyPublisher(),
                          presets.objectWillChange.eraseToAnyPublisher(),
                          battery.objectWillChange.eraseToAnyPublisher()] {
            publisher.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        }
        sync.onHealthEvent = { [weak self] event in self?.handle(event) }
        settings.$driftCorrection.dropFirst().sink { [weak self] on in
            self?.engine?.outputs.values.forEach { $0.setDriftCorrection(on) }
        }.store(in: &cancellables)
        settings.$baseLatencyMs.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.applyTargetsAndGains() } }
        }.store(in: &cancellables)
        settings.$compensateReportedLatency.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.applyTargetsAndGains() } }
        }.store(in: &cancellables)
        settings.$masterVolume.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.applyTargetsAndGains(timingChanged: false) } }
        }.store(in: &cancellables)

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.willSleep() }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didWake() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutdownForQuit() }
        }
        installSignalHandlers()
        battery.start()
    }

    // MARK: - Derived UI state

    var isActive: Bool { status != .idle }

    var outputDevices: [AudioDevice] { devices.devices }

    /// Devices actually being driven (engine outputs, or Multi-Output members).
    var activeDeviceCount: Int {
        if multiOutput != nil { return selection.count }
        return (engine?.outputs.count ?? 0) + (anchorUID == nil ? 0 : 1)
    }

    var statusSymbol: String {
        switch status {
        case .idle: return "hifispeaker.2"
        case .starting: return "hifispeaker.arrow.forward"
        case .routing: return "hifispeaker.2.fill"
        case .degraded: return "exclamationmark.triangle.fill"
        }
    }

    var statusText: String {
        switch status {
        case .idle: return selection.count < 2 ? "Select two or more outputs" : "Ready"
        case .starting: return "Starting…"
        case .routing:
            let via = testToneEnabled ? "test tone" : (activeMethod?.title ?? "")
            return "Playing on \(activeDeviceCount) devices · \(via)"
        case .degraded: return "Some devices need attention"
        }
    }

    func runtime(for uid: String) -> DeviceRuntime? { sync.runtime[uid] }

    func displayName(for uid: String) -> String { lastName(uid) }

    // MARK: - Start / stop

    func toggle() {
        if isActive { stop() } else { Task { await start() } }
    }

    func start() async {
        guard status == .idle else { return }
        guard !selection.isEmpty else {
            post(.warning, "Select at least one output device.", key: "selection")
            return
        }
        generation += 1
        let gen = generation
        status = .starting
        clearBanner(key: "start")
        restoreGuard.begin()
        captureRestarts = 0
        let method = settings.captureMethod.resolved
        do {
            if method == .systemMultiOutput && !testToneEnabled {
                try startMultiOutput()
            } else {
                try await startEngine(method: method, generation: gen)
            }
            guard gen == generation else { return }
            activeMethod = testToneEnabled ? nil : method
            refreshStatus()
            Log.engine.info("routing started via \(method.rawValue, privacy: .public)")
        } catch {
            guard gen == generation else { return }
            Log.engine.error("start failed: \(String(describing: error), privacy: .public)")
            teardown()
            restoreGuard.end(restoreDefaultOutput: didChangeDefaultOutput)
            didChangeDefaultOutput = false
            status = .idle
            let action: SystemLink? = (error as? CaptureError) == .screenRecordingDenied ? .privacyAudioCapture : nil
            post(.error, "Couldn't start: \(error.localizedDescription)", action: action, key: "start")
        }
    }

    /// "Stop / restore normal output".
    func stop() {
        generation += 1
        teardown()
        restoreGuard.end(restoreDefaultOutput: didChangeDefaultOutput)
        didChangeDefaultOutput = false
        status = .idle
        banners.removeAll { $0.kind != .error || $0.key.hasPrefix("device.") }
        Log.engine.info("routing stopped")
    }

    private func teardown() {
        retryTasks.values.forEach { $0.cancel() }
        retryTasks.removeAll()
        retryAttempts.removeAll()
        rebuildTasks.values.forEach { $0.cancel() }
        rebuildTasks.removeAll()
        multiOutputRebuild?.cancel()
        multiOutputRebuild = nil
        capture?.stop()                    // producer stops touching the fan-out first
        capture = nil
        sync.detach()
        engine?.removeAll()                // then outputs, then the fan-out itself
        engine = nil
        if let mo = multiOutput {
            AggregateDeviceFactory.destroy(mo.id)
            multiOutput = nil
        }
        anchorUID = nil
        activeMethod = nil
    }

    private func makeSource(method: CaptureMethod) throws -> AudioCaptureSource {
        if testToneEnabled { return TestToneSource(sampleRate: settings.sampleRate) }
        switch method {
        case .processTap, .automatic:
            guard #available(macOS 14.2, *) else { throw CaptureError.tapUnavailable }
            return ProcessTapCapture(clockDeviceUID: captureClockUID())
        case .screenCaptureKit:
            return ScreenCaptureKitCapture(sampleRate: settings.sampleRate)
        case .systemMultiOutput:
            throw CaptureError.notPrepared
        }
    }

    /// The tap aggregate needs a real device as its clock. Prefer built-in,
    /// then any wired output: putting a Bluetooth headset with a microphone
    /// into an aggregate that runs input I/O can flip it into the hands-free
    /// (HFP) profile, which wrecks audio quality for everything.
    private func captureClockUID() -> String {
        let candidates = devices.devices.filter { $0.isAlive && !MultiCastIDs.isOurs($0.uid) }
        if let builtIn = candidates.first(where: { $0.kind == .builtIn }) { return builtIn.uid }
        if let def = devices.defaultOutputUID, let d = devices.device(uid: def), !d.isBluetooth, !MultiCastIDs.isOurs(def) {
            return def
        }
        if let wired = candidates.first(where: { !$0.isBluetooth && $0.kind != .aggregate }) { return wired.uid }
        return devices.defaultOutputUID ?? selection.sorted().first ?? ""
    }

    private func startEngine(method: CaptureMethod, generation gen: Int) async throws {
        let source = try makeSource(method: method)
        do {
            try await source.prepare()
        } catch CaptureError.ownProcessNotRegistered {
            // Our process becomes a CoreAudio client once it does I/O. Touch
            // the HAL with a short-lived output, then try once more.
            try await primeProcessObject()
            try await source.prepare()
        }
        guard gen == generation else { source.stop(); return }

        let engine = try AudioEngine(sourceRate: source.sampleRate)
        self.engine = engine
        sync.attach(engine)

        var driven = selection.compactMap { devices.device(uid: $0) }
        let missing = selection.subtracting(driven.map(\.uid))
        for uid in missing { markLost(uid, atStart: true) }
        guard !driven.isEmpty else { throw CoreAudioError(status: kAudioHardwareBadDeviceError, operation: "find selected devices") }

        // Without a muting source, macOS keeps playing to the default output:
        // make one selected device the default ("anchor") and mirror the rest.
        if !source.mutesSystemOutput && !testToneEnabled {
            let anchor = driven.first { $0.uid == devices.defaultOutputUID } ?? driven[0]
            if devices.defaultOutputUID != anchor.uid {
                try devices.setDefaultOutput(uid: anchor.uid)
                didChangeDefaultOutput = true
                restoreGuard.noteDefaultOutputChanged()
            }
            anchorUID = anchor.uid
            driven.removeAll { $0.uid == anchor.uid }
            post(.info, "ScreenCaptureKit can't silence macOS's own output, so \(anchor.name) is played by macOS directly and its delay slider is disabled. The others follow it.", key: "anchor")
        }

        for device in driven { addOutput(device) }
        applyTargetsAndGains()

        source.onFailure = { [weak self] error in self?.captureFailed(error) }
        try await source.start(into: engine.fanout)
        guard gen == generation else { source.stop(); return }
        capture = source
    }

    /// Opens and closes a silent AUHAL so CoreAudio registers our process object.
    private func primeProcessObject() async throws {
        guard let device = devices.devices.first else { return }
        let probe = try DeviceOutput(device: device, sourceRate: 48_000, targetMs: 1000, preferredBufferFrames: nil)
        try probe.start()
        try await Task.sleep(nanoseconds: 200_000_000)
        probe.close()
    }

    private func addOutput(_ device: AudioDevice) {
        guard let engine else { return }
        let ds = deviceSettings[device.uid]
        do {
            try engine.addOutput(device, targetMs: settings.baseLatencyMs,
                                 gain: Float(ds.volume * settings.masterVolume),
                                 driftCorrection: settings.driftCorrection,
                                 bufferFrames: UInt32(settings.bufferFrames))
            sync.clear(uid: device.uid)
            retryAttempts[device.uid] = nil
            clearBanner(key: "device.\(device.uid)")
            applyTargetsAndGains()
        } catch {
            Log.engine.error("add output \(device.name, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            scheduleRetry(device.uid, reason: "macOS refused an audio stream to \(device.name)")
        }
    }

    // MARK: - Alignment & gain

    /// Pushes alignment targets and gains to the engine. In the fallback path
    /// delays are baked into the aggregate, so a timing change rebuilds it.
    func applyTargetsAndGains(timingChanged: Bool = true) {
        if multiOutput != nil {
            if timingChanged { scheduleMultiOutputRebuild() }
            applyFallbackVolumes()
            return
        }
        guard let engine else { return }
        let uids = Array(engine.outputs.keys)
        let inputs = uids.map { uid in
            SyncController.AlignmentInput(
                uid: uid,
                halLatencyMs: settings.compensateReportedLatency ? (lastKnownLatencyMs[uid] ?? 0) : 0,
                trimMs: deviceSettings[uid].trimMs)
        }
        // The base must cover one device IO buffer plus capture jitter.
        var floorMs = 15.0
        for (_, out) in engine.outputs {
            let frames = (try? CA.get(out.deviceID, .init(kAudioDevicePropertyBufferFrameSize), initial: UInt32(512))) ?? 512
            floorMs = max(floorMs, 1.5 * Double(frames) / out.deviceRate * 1000.0 + 12.0)
        }
        let base = max(settings.baseLatencyMs, floorMs)
        let targets = SyncController.targets(for: inputs, baseMs: base)
        for (uid, out) in engine.outputs {
            if let t = targets[uid] { out.setTargetLatency(ms: t) }
            out.setGain(Float(deviceSettings[uid].volume * settings.masterVolume))
        }
    }

    func setVolume(_ volume: Double, for uid: String) {
        deviceSettings[uid] = { var s = deviceSettings[uid]; s.volume = volume; return s }()
        if multiOutput != nil {
            applyFallbackVolumes()
        } else {
            engine?.outputs[uid]?.setGain(Float(deviceSettings[uid].volume * settings.masterVolume))
        }
    }

    func setTrim(_ ms: Double, for uid: String) {
        deviceSettings[uid] = { var s = deviceSettings[uid]; s.trimMs = ms.rounded(); return s }()
        applyTargetsAndGains()
    }

    // MARK: - Selection

    func setSelected(_ on: Bool, uid: String) {
        if on { selection.insert(uid) } else { selection.remove(uid) }
        guard isActive else { return }
        if multiOutput != nil { scheduleMultiOutputRebuild(); return }
        if uid == anchorUID { restart(); return }
        if on, let device = devices.device(uid: uid) {
            addOutput(device)
        } else if !on {
            retryTasks[uid]?.cancel(); retryTasks[uid] = nil
            engine?.removeOutput(uid: uid)
            sync.clear(uid: uid)
            clearBanner(key: "device.\(uid)")
            applyTargetsAndGains()
        }
        refreshStatus()
    }

    func apply(_ preset: Preset) {
        for (uid, s) in preset.deviceSettings { deviceSettings[uid] = s }
        let wasActive = isActive
        if wasActive { stop() }
        selection = Set(preset.deviceUIDs)
        if wasActive { Task { await start() } }
    }

    func saveCurrentAsPreset(named name: String) {
        let uids = selection.sorted()
        presets.save(name: name, uids: uids, settings: Dictionary(uniqueKeysWithValues: uids.map { ($0, deviceSettings[$0]) }))
    }

    func restart() {
        guard isActive else { return }
        stop()
        Task { await start() }
    }

    private func persistSelection() {
        UserDefaults.standard.set(Array(selection), forKey: Self.selectionKey)
    }

    // MARK: - Fallback: system Multi-Output aggregate

    private func startMultiOutput() throws {
        let present = selection.compactMap { devices.device(uid: $0) }
        guard present.count >= 1 else { throw CoreAudioError(status: kAudioHardwareBadDeviceError, operation: "find selected devices") }
        for uid in selection.subtracting(present.map(\.uid)) { markLost(uid, atStart: true) }
        try buildMultiOutput(present)
    }

    private func buildMultiOutput(_ present: [AudioDevice]) throws {
        // Master clock: prefer a wired/built-in device (steadier than BT).
        let ordered = present.sorted { a, b in a.isBluetooth != b.isBluetooth ? !a.isBluetooth : a.name < b.name }
        let rate = ordered.first?.nominalSampleRate ?? 48_000
        let inputs = ordered.map {
            SyncController.AlignmentInput(uid: $0.uid,
                                          halLatencyMs: settings.compensateReportedLatency ? $0.reportedLatencyMs : 0,
                                          trimMs: deviceSettings[$0.uid].trimMs)
        }
        let extra = SyncController.extraLatencyFrames(for: inputs, sampleRate: rate)
        let subs = ordered.map { AggregateDeviceFactory.SubDevice(uid: $0.uid, extraLatencyFrames: extra[$0.uid] ?? 0) }
        let created = try AggregateDeviceFactory.createMultiOutput(name: "MultiCast Output", subDevices: subs)
        let old = multiOutput
        multiOutput = created
        try CA.setDefaultOutputDevice(created.id)
        didChangeDefaultOutput = true
        restoreGuard.noteDefaultOutputChanged()
        if let old { AggregateDeviceFactory.destroy(old.id) }
        applyFallbackVolumes()
        post(.info, "Using the system Multi-Output fallback: macOS mixes and drift-corrects; per-device delay is applied as fixed sub-device latency.", key: "fallback")
    }

    private func applyFallbackVolumes() {
        for uid in selection {
            guard let id = devices.objectID(forUID: uid) else { continue }
            HardwareVolume.set(id, scalar: Float(deviceSettings[uid].volume * settings.masterVolume))
        }
    }

    private func scheduleMultiOutputRebuild() {
        multiOutputRebuild?.cancel()
        multiOutputRebuild = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)       // debounce slider drags
            guard !Task.isCancelled, let self, self.multiOutput != nil else { return }
            let present = self.selection.compactMap { self.devices.device(uid: $0) }
            guard !present.isEmpty else { return }
            do { try self.buildMultiOutput(present) } catch {
                self.post(.error, "Couldn't rebuild the Multi-Output device: \(error.localizedDescription)", key: "fallback")
            }
        }
    }

    // MARK: - Failure handling

    private func handle(_ event: AudioDeviceService.Event) {
        guard isActive else { return }
        switch event {
        case let .listChanged(added, removed):
            for uid in removed where selection.contains(uid) { deviceDropped(uid) }
            for uid in added where selection.contains(uid) { deviceReturned(uid) }
            if multiOutput != nil, !(added.union(removed)).isDisjoint(with: selection) { scheduleMultiOutputRebuild() }
        case let .died(uid):
            if selection.contains(uid) { deviceDropped(uid) }
        case let .formatChanged(uid):
            guard engine?.outputs[uid] != nil else { return }
            rebuildTasks[uid]?.cancel()
            rebuildTasks[uid] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled, let self, let device = self.devices.device(uid: uid) else { return }
                Log.engine.info("rebuilding output for \(device.name, privacy: .public) after format change")
                self.engine?.removeOutput(uid: uid)
                self.addOutput(device)
            }
        case let .defaultOutputChanged(uid):
            if multiOutput != nil, uid != multiOutput?.uid {
                // The user picked another output on purpose: step aside.
                post(.info, "Default output changed — MultiCast stopped.", key: "start")
                generation += 1
                teardown()
                restoreGuard.end(restoreDefaultOutput: false)
                didChangeDefaultOutput = false
                status = .idle
            } else if anchorUID != nil, uid != anchorUID {
                restart()   // SCK: re-pick the anchor so nothing plays twice
            }
        }
        refreshStatus()
    }

    private func handle(_ event: SyncController.HealthEvent) {
        switch event {
        case let .outputStalled(uid):
            let name = devices.device(uid: uid)?.name ?? "A device"
            engine?.removeOutput(uid: uid)
            scheduleRetry(uid, reason: "\(name) stopped accepting audio (macOS may have dropped its Bluetooth stream)")
        case .captureStalled:
            restartCapture()
        case let .captureSilent(seconds):
            guard !testToneEnabled, activeMethod != nil else { return }
            post(.info, "Nothing has been captured for \(seconds) s. If something is playing, check that MultiCast is allowed under Screen & System Audio Recording.",
                 action: .privacyAudioCapture, key: "silence")
        }
        refreshStatus()
    }

    private func deviceDropped(_ uid: String) {
        let name = devices.device(uid: uid)?.name ?? lastName(uid)
        engine?.removeOutput(uid: uid)
        retryTasks[uid]?.cancel()
        retryTasks[uid] = nil
        markLost(uid, name: name)
        if uid == anchorUID { restart() }
    }

    private func deviceReturned(_ uid: String) {
        guard multiOutput == nil, engine?.outputs[uid] == nil, uid != anchorUID else { return }
        retryAttempts[uid] = 0
        scheduleRetry(uid, reason: nil, immediate: true)
    }

    private func markLost(_ uid: String, name: String? = nil, atStart: Bool = false) {
        sync.setPhase(.lost, for: uid)
        let display = name ?? lastName(uid)
        let text = atStart
            ? "\(display) isn't connected — connect it in System Settings › Bluetooth and MultiCast will add it automatically."
            : "macOS disconnected \(display) — reconnect it in System Settings › Bluetooth. MultiCast will pick it up automatically."
        post(.warning, text, action: .bluetooth, key: "device.\(uid)")
        refreshStatus()
    }

    private func scheduleRetry(_ uid: String, reason: String?, immediate: Bool = false) {
        let attempt = (retryAttempts[uid] ?? 0) + 1
        retryAttempts[uid] = attempt
        let name = devices.device(uid: uid)?.name ?? lastName(uid)
        if attempt > Self.maxRetries {
            sync.setPhase(.failed(reason ?? "gave up"), for: uid)
            post(.error, "\(name): \(reason ?? "couldn't start") after \(Self.maxRetries) tries. macOS may not allow another Bluetooth audio stream right now — try disconnecting and reconnecting it, or untick and re-tick it.",
                 action: .bluetooth, key: "device.\(uid)")
            refreshStatus()
            return
        }
        sync.setPhase(.retrying(attempt: attempt), for: uid)
        if let reason {
            post(.warning, "\(reason). Retrying (\(attempt)/\(Self.maxRetries))…", action: .bluetooth, key: "device.\(uid)")
        }
        let delay = immediate ? 0.5 : min(30.0, 0.5 * pow(2.0, Double(attempt - 1)))
        retryTasks[uid]?.cancel()
        retryTasks[uid] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
            guard !Task.isCancelled, let self, self.isActive, self.selection.contains(uid) else { return }
            self.retryTasks[uid] = nil
            guard let device = self.devices.device(uid: uid), device.isAlive else {
                self.markLost(uid)     // wait for the device-list listener
                return
            }
            self.addOutput(device)
            self.refreshStatus()
        }
        refreshStatus()
    }

    private func captureFailed(_ error: Error) {
        post(.error, "Audio capture stopped: \(error.localizedDescription)", action: .privacyAudioCapture, key: "capture")
        restartCapture()
    }

    private func restartCapture() {
        guard let engine, let old = capture, activeMethod != nil || testToneEnabled else { return }
        captureRestarts += 1
        guard captureRestarts <= 5 else {
            post(.error, "Audio capture keeps failing. Stop and start MultiCast, or switch capture method in Settings.", key: "capture")
            status = .degraded
            return
        }
        Log.capture.notice("restarting capture (attempt \(self.captureRestarts))")
        old.stop()
        capture = nil
        let gen = generation
        let method = activeMethod ?? .automatic
        Task { [weak self] in
            guard let self else { return }
            do {
                let source = try self.makeSource(method: method.resolved)
                try await source.prepare()
                guard gen == self.generation else { source.stop(); return }
                if source.sampleRate != engine.sourceRate {
                    // New capture format: every resampler must be rebuilt.
                    engine.resetSourceRate(source.sampleRate)
                    for uid in self.selection where uid != self.anchorUID {
                        if let d = self.devices.device(uid: uid) { self.addOutput(d) }
                    }
                }
                source.onFailure = { [weak self] e in self?.captureFailed(e) }
                try await source.start(into: engine.fanout)
                guard gen == self.generation else { source.stop(); return }
                self.capture = source
                self.clearBanner(key: "capture")
                self.refreshStatus()
            } catch {
                self.post(.error, "Couldn't restart capture: \(error.localizedDescription)", key: "capture")
                self.status = .degraded
            }
        }
    }

    private func refreshStatus() {
        guard status != .idle, status != .starting || engine != nil || multiOutput != nil else { return }
        let bad = sync.runtime.values.contains { r in
            switch r.phase {
            case .lost, .retrying, .failed, .stalled: return true
            default: return false
            }
        }
        let captureBroken = engine != nil && capture == nil
        status = (bad || captureBroken || banners.contains { $0.kind == .error }) ? .degraded : .routing
    }

    private func lastName(_ uid: String) -> String {
        devices.device(uid: uid)?.name ?? lastKnownName[uid] ?? "A device"
    }

    // MARK: - Banners

    func post(_ kind: Banner.Kind, _ text: String, action: SystemLink? = nil, key: String) {
        banners.removeAll { $0.key == key }
        banners.append(Banner(kind: kind, text: text, action: action, key: key))
    }

    func dismiss(_ banner: Banner) { banners.removeAll { $0.id == banner.id }; refreshStatus() }

    private func clearBanner(key: String) { banners.removeAll { $0.key == key } }

    // MARK: - Permissions (onboarding)

    /// Triggers the system "System Audio Recording" prompt by briefly running a tap.
    func requestSystemAudioPermission() async {
        guard #available(macOS 14.2, *) else { return }
        do {
            let engine = try AudioEngine(sourceRate: 48_000)
            let tap = ProcessTapCapture(clockDeviceUID: captureClockUID())
            do { try await tap.prepare() } catch CaptureError.ownProcessNotRegistered {
                try await primeProcessObject()
                try await tap.prepare()
            }
            try await tap.start(into: engine.fanout)
            try await Task.sleep(nanoseconds: 1_000_000_000)
            tap.stop()
        } catch {
            Log.capture.error("permission probe: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Sleep / wake / quit

    private func willSleep() {
        guard isActive else { return }
        resumeAfterWake = true
        Log.engine.info("sleeping: pausing routing")
        generation += 1
        teardown()
        // Leave the restore flag set: if the Mac never wakes cleanly, next launch restores.
        status = .idle
    }

    private func didWake() {
        guard resumeAfterWake else { return }
        resumeAfterWake = false
        // Bluetooth devices reconnect a few seconds after wake; retries cover stragglers.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            Log.engine.info("woke: resuming routing")
            await self?.start()
        }
    }

    func shutdownForQuit() {
        generation += 1
        teardown()
        restoreGuard.end(restoreDefaultOutput: didChangeDefaultOutput && settings.restoreOutputOnQuit)
        devices.stopListening()
        battery.stop()
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            source.resume()
            signalSources.append(source)
        }
    }
}
