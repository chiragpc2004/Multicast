import Foundation

/// A named set of devices (e.g. "Living room + Kitchen") with the volume and
/// delay each had when it was saved.
struct Preset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var deviceUIDs: [String]
    var deviceSettings: [String: DeviceSettings]
}

@MainActor
final class PresetStore: ObservableObject {
    @Published private(set) var presets: [Preset] = []
    private let defaults: UserDefaults
    private static let key = "presets.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode([Preset].self, from: data) {
            presets = decoded
        }
    }

    /// Saving under an existing name replaces that preset.
    func save(name: String, uids: [String], settings: [String: DeviceSettings]) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !uids.isEmpty else { return }
        let preset = Preset(name: trimmed, deviceUIDs: uids, deviceSettings: settings)
        if let i = presets.firstIndex(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            presets[i] = Preset(id: presets[i].id, name: trimmed, deviceUIDs: uids, deviceSettings: settings)
        } else {
            presets.append(preset)
        }
        persist()
    }

    func delete(_ preset: Preset) {
        presets.removeAll { $0.id == preset.id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(presets) { defaults.set(data, forKey: Self.key) }
    }
}
