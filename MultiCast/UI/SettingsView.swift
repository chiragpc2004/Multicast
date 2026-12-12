import AppKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TabView {
            audioTab.tabItem { Label("Audio", systemImage: "waveform") }
            generalTab.tabItem { Label("General", systemImage: "gearshape") }
        }
        .frame(width: 480)
        .padding(20)
        // The app is LSUIElement: show a Dock icon only while a window is open.
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }

    private var settings: AppSettings { model.settings }

    private var audioTab: some View {
        Form {
            Picker("Capture method", selection: Binding(get: { settings.captureMethod },
                                                        set: { settings.captureMethod = $0; model.restart() })) {
                ForEach(CaptureMethod.allCases) { Text($0.title).tag($0) }
            }
            Text(captureHelp).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("Sample rate", selection: Binding(get: { settings.sampleRate },
                                                     set: { settings.sampleRate = $0; model.restart() })) {
                Text("44.1 kHz").tag(44_100.0)
                Text("48 kHz").tag(48_000.0)
            }
            .help("Used by ScreenCaptureKit and the test tone. The Core Audio tap follows the system mix rate; each device is resampled to its own rate either way.")

            Picker("Device buffer size", selection: Binding(get: { settings.bufferFrames },
                                                            set: { settings.bufferFrames = $0; model.restart() })) {
                ForEach([128, 256, 512, 1024, 2048], id: \.self) { Text("\($0) frames").tag($0) }
            }
            .help("Requested IO buffer for each output. Bluetooth devices often pick their own.")

            LabeledContent("Base latency") {
                HStack {
                    Slider(value: Binding(get: { settings.baseLatencyMs }, set: { settings.baseLatencyMs = $0.rounded() }),
                           in: 20...200)
                    Text("\(Int(settings.baseLatencyMs)) ms").monospacedDigit().frame(width: 56, alignment: .trailing)
                }
            }
            .help("Safety buffer before alignment offsets. Raise it if you hear dropouts.")

            Toggle("Clock drift correction", isOn: Binding(get: { settings.driftCorrection },
                                                           set: { settings.driftCorrection = $0 }))
            .help("Keeps devices with independent clocks in sync by resampling each one very slightly (a few hundred ppm at most). Turn off only for testing.")

            Toggle("Compensate latency reported by macOS", isOn: Binding(get: { settings.compensateReportedLatency },
                                                                        set: { settings.compensateReportedLatency = $0 }))
            .help("Delays low-latency devices to match high-latency ones using the latency each device reports. Fine-tune with the per-device delay sliders.")

            Button("Reset all per-device delays") { model.deviceSettings.resetTrims(); model.applyTargetsAndGains() }
        }
        .formStyle(.grouped)
    }

    private var generalTab: some View {
        Form {
            Toggle("Launch at login", isOn: Binding(get: { settings.launchAtLogin },
                                                    set: { settings.setLaunchAtLogin($0) }))
            Toggle("Restore previous output on quit", isOn: Binding(get: { settings.restoreOutputOnQuit },
                                                                   set: { settings.restoreOutputOnQuit = $0 }))
            .help("If MultiCast changed the system output (ScreenCaptureKit anchor or Multi-Output fallback), put the previous one back when it quits. After a crash this happens on next launch.")
            Button("Show setup checklist again") { settings.hasCompletedOnboarding = false }
            HStack {
                Button("Bluetooth Settings…") { SystemLink.bluetooth.open() }
                Button("Privacy Settings…") { SystemLink.privacyAudioCapture.open() }
                Button("Audio MIDI Setup") { SystemLink.audioMIDISetup.open() }
            }
        }
        .formStyle(.grouped)
    }

    private var captureHelp: String {
        switch settings.captureMethod.resolved {
        case .processTap:
            return "Taps all system audio and silences it at the source, so it only comes out of the devices you pick. Needs macOS 14.2 and the System Audio Recording permission."
        case .screenCaptureKit:
            return "Captures system audio via ScreenCaptureKit. It can't silence macOS's own output, so one device is played by macOS and the others follow it slightly later."
        case .systemMultiOutput:
            return "Builds a Multi-Output device and makes it the system output. Simplest and most compatible, but uses macOS's drift correction and fixed per-device delays."
        case .automatic:
            return ""
        }
    }
}
