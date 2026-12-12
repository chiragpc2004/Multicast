import SwiftUI

struct DeviceRowView: View {
    @EnvironmentObject private var model: AppModel
    let device: AudioDevice

    private var selected: Bool { model.selection.contains(device.uid) }
    private var isAnchor: Bool { model.anchorUID == device.uid }
    private var runtime: DeviceRuntime? { model.runtime(for: device.uid) }
    private var ds: DeviceSettings { model.deviceSettings[device.uid] }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle(isOn: Binding(get: { selected }, set: { model.setSelected($0, uid: device.uid) })) {
                    EmptyView()
                }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .accessibilityLabel("Play on \(device.name)")

                Image(systemName: device.symbolName)
                    .frame(width: 18)
                    .foregroundStyle(device.isBluetooth ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(device.name).lineLimit(1)
                    HStack(spacing: 6) {
                        if device.isBluetooth { Text(device.kind == .bluetoothLE ? "Bluetooth LE" : "Bluetooth") }
                        Text("\(Int(device.nominalSampleRate / 1000)) kHz")
                        if let battery = model.battery.level(forDeviceNamed: device.name) {
                            Label(battery, systemImage: "battery.75").labelStyle(.titleAndIcon)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if model.isActive, selected { phaseBadge }
            }

            if selected {
                controls
                    .padding(.leading, 26)
            }
        }
        .padding(6)
        .background(selected ? Color.accentColor.opacity(0.07) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "speaker.wave.2").font(.caption).frame(width: 16)
                Slider(value: Binding(get: { ds.volume }, set: { model.setVolume($0, for: device.uid) }), in: 0...1)
                    .controlSize(.small)
                Text("\(Int((ds.volume * 100).rounded()))%")
                    .font(.caption.monospacedDigit()).frame(width: 38, alignment: .trailing)
            }
            HStack {
                Image(systemName: "timer").font(.caption).frame(width: 16)
                Slider(value: Binding(get: { ds.trimMs }, set: { model.setTrim($0, for: device.uid) }),
                       in: -200...200, step: 1)
                    .controlSize(.small)
                    .disabled(isAnchor)
                Text(trimText)
                    .font(.caption.monospacedDigit()).frame(width: 52, alignment: .trailing)
                    .onTapGesture(count: 2) { model.setTrim(0, for: device.uid) }
                    .help("Delay for this device. Positive = plays later. Double-click to reset.")
            }
            Text(detailText)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .help("Reported = latency macOS reports for the device (compensated automatically if enabled in Settings). Buffer and drift are live engine values.")
        }
    }

    private var trimText: String {
        let v = Int(ds.trimMs.rounded())
        return v == 0 ? "0 ms" : String(format: "%+d ms", v)
    }

    private var detailText: String {
        var parts = ["reported \(Int(device.reportedLatencyMs.rounded())) ms"]
        if isAnchor { parts.append("played by macOS") }
        if let r = runtime, model.isActive, !isAnchor {
            parts.append(String(format: "buffer %.1f ms", r.bufferMs))
            parts.append(String(format: "drift %+.0f ppm", r.driftPPM))
            if r.underruns > 0 { parts.append("\(r.underruns) dropouts") }
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var phaseBadge: some View {
        let (text, color): (String, Color) = {
            if isAnchor { return ("system", .blue) }
            switch runtime?.phase {
            case .playing?: return ("playing", .green)
            case .priming?, nil: return ("starting", .secondary)
            case .stalled?: return ("stalled", .orange)
            case .lost?: return ("disconnected", .orange)
            case let .retrying(n)?: return ("retry \(n)", .orange)
            case .failed?: return ("failed", .red)
            }
        }()
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.caption2)
        }
        .overlay(alignment: .bottom) {
            if case .playing? = runtime?.phase {
                LevelBar(level: runtime?.level ?? 0).offset(y: 6)
            }
        }
    }
}

private struct LevelBar: View {
    let level: Double
    var body: some View {
        GeometryReader { geo in
            Capsule().fill(Color.green.opacity(0.6))
                .frame(width: geo.size.width * min(1, max(0, level)))
        }
        .frame(height: 2)
    }
}
