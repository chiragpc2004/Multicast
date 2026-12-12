import Foundation
import os

/// Best-effort Bluetooth battery levels.
///
/// There is no public API that returns battery for arbitrary Bluetooth audio
/// devices (IOBluetooth only exposes it through private selectors). The most
/// reliable public source is `system_profiler SPBluetoothDataType -json`,
/// which reports AirPods / Beats / many third-party headsets. It's slow
/// (~0.5–1 s), so it runs off the main thread and only every few minutes.
@MainActor
final class BatteryMonitor: ObservableObject {
    /// Lower-cased device name → display string such as "80%" or "L 70% · R 75%".
    @Published private(set) var levels: [String: String] = [:]
    private var timer: Timer?
    private var inFlight = false

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 180, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func level(forDeviceNamed name: String) -> String? { levels[name.lowercased()] }

    func refresh() {
        guard !inFlight else { return }
        inFlight = true
        Task.detached(priority: .utility) {
            let parsed = Self.query()
            await MainActor.run { [weak self] in
                self?.levels = parsed
                self?.inFlight = false
            }
        }
    }

    nonisolated private static func query() -> [String: String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPBluetoothDataType", "-json", "-detailLevel", "basic"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [:] }
        return parse(data)
    }

    /// Exposed for tests. Walks the JSON looking for device dictionaries with
    /// `device_batteryLevel*` keys under any "connected" list.
    nonisolated static func parse(_ data: Data) -> [String: String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [:] }
        var result: [String: String] = [:]

        func visit(_ node: Any) {
            if let array = node as? [Any] { array.forEach(visit); return }
            guard let dict = node as? [String: Any] else { return }
            for (key, value) in dict {
                if let props = value as? [String: Any], let text = describe(props) {
                    result[key.lowercased()] = text
                }
                visit(value)
            }
        }

        func describe(_ p: [String: Any]) -> String? {
            let main = p["device_batteryLevelMain"] as? String ?? p["device_batteryLevel"] as? String
            let left = p["device_batteryLevelLeft"] as? String
            let right = p["device_batteryLevelRight"] as? String
            if let left, let right { return "L \(left) · R \(right)" }
            return main ?? left ?? right
        }

        visit(root)
        return result
    }
}
