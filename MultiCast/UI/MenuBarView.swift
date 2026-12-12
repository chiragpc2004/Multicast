import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showingSavePreset = false
    @State private var presetName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if !model.settings.hasCompletedOnboarding {
                OnboardingView()
            }
            ForEach(model.banners) { BannerView(banner: $0) }
            deviceList
            Divider()
            controls
            Divider()
            footer
        }
        .padding(12)
        .frame(width: 380)
        .onAppear { model.battery.refresh() }
        .alert("Save preset", isPresented: $showingSavePreset) {
            TextField("Living room + Kitchen", text: $presetName)
            Button("Save") {
                model.saveCurrentAsPreset(named: presetName)
                presetName = ""
            }
            Button("Cancel", role: .cancel) { presetName = "" }
        } message: {
            Text("Saves the selected devices with their current volume and delay.")
        }
    }

    // MARK: Sections

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("MultiCast").font(.headline)
                Text(model.statusText)
                    .font(.caption)
                    .foregroundStyle(model.status == .degraded ? Color.orange : Color.secondary)
            }
            Spacer()
            Button {
                model.toggle()
            } label: {
                Label(model.isActive ? "Stop" : "Play", systemImage: model.isActive ? "stop.fill" : "play.fill")
                    .frame(minWidth: 64)
            }
            .buttonStyle(.borderedProminent)
            .tint(model.isActive ? .red : .accentColor)
            .disabled(model.status == .starting || (!model.isActive && model.selection.isEmpty))
            .help(model.isActive ? "Stop and restore normal output" : "Play system audio on the selected devices")
        }
    }

    private var deviceList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Outputs").font(.subheadline.weight(.semibold))
                Spacer()
                Button("Bluetooth…") { SystemLink.bluetooth.open() }
                    .buttonStyle(.link)
                    .font(.caption)
                    .help("Pair or connect headphones and speakers in System Settings. MultiCast can't pair devices itself.")
            }
            if model.outputDevices.isEmpty {
                Text("No output devices found.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(model.outputDevices) { device in
                        DeviceRowView(device: device)
                    }
                    ForEach(missingSelected, id: \.self) { uid in
                        MissingDeviceRow(uid: uid)
                    }
                }
            }
            .frame(maxHeight: 360)
        }
    }

    /// Selected devices that aren't connected right now (so they can be unticked).
    private var missingSelected: [String] {
        let present = Set(model.outputDevices.map(\.uid))
        return model.selection.subtracting(present).sorted()
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                Slider(value: Binding(get: { model.settings.masterVolume },
                                      set: { model.settings.masterVolume = $0 }), in: 0...1)
                Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
            }
            .help("Master volume for all MultiCast outputs")
            HStack {
                Toggle("Test tone", isOn: Binding(get: { model.testToneEnabled },
                                                  set: { model.testToneEnabled = $0; model.restart() }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("Plays alternating left/right beeps instead of system audio — useful for setting delays by ear.")
                Spacer()
                presetMenu
            }
        }
    }

    private var presetMenu: some View {
        Menu {
            if model.presets.presets.isEmpty {
                Text("No presets yet")
            }
            ForEach(model.presets.presets) { preset in
                Button(preset.name) { model.apply(preset) }
            }
            Divider()
            Button("Save Current Selection…") { showingSavePreset = true }
                .disabled(model.selection.isEmpty)
            if !model.presets.presets.isEmpty {
                Menu("Delete") {
                    ForEach(model.presets.presets) { preset in
                        Button(preset.name, role: .destructive) { model.presets.delete(preset) }
                    }
                }
            }
        } label: {
            Label("Presets", systemImage: "rectangle.stack")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var footer: some View {
        HStack {
            Button("Audio MIDI Setup") { SystemLink.audioMIDISetup.open() }
                .buttonStyle(.link)
            Spacer()
            SettingsLink { Text("Settings…") }
                .buttonStyle(.link)
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.link)
                .keyboardShortcut("q")
        }
        .font(.caption)
    }
}

struct BannerView: View {
    @EnvironmentObject private var model: AppModel
    let banner: AppModel.Banner

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 4) {
                Text(banner.text).font(.caption).fixedSize(horizontal: false, vertical: true)
                if let action = banner.action {
                    Button(action.title) { action.open() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
            Spacer(minLength: 0)
            Button {
                model.dismiss(banner)
            } label: {
                Image(systemName: "xmark").font(.caption2)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(8)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private var icon: String {
        switch banner.kind {
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private var color: Color {
        switch banner.kind {
        case .info: return .blue
        case .warning: return .orange
        case .error: return .red
        }
    }
}

struct MissingDeviceRow: View {
    @EnvironmentObject private var model: AppModel
    let uid: String

    var body: some View {
        HStack {
            Toggle(isOn: Binding(get: { true }, set: { model.setSelected($0, uid: uid) })) {
                Text(model.displayName(for: uid))
                    .foregroundStyle(.secondary)
            }
            .toggleStyle(.checkbox)
            Spacer()
            Text("not connected").font(.caption2).foregroundStyle(.orange)
        }
        .padding(.horizontal, 6)
    }
}
