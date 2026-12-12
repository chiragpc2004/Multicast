import SwiftUI

/// First-run checklist. MultiCast needs one permission for normal use
/// (System Audio Recording) and a second only for the ScreenCaptureKit path
/// (Screen Recording). Pairing happens in System Settings, not here.
struct OnboardingView: View {
    @EnvironmentObject private var model: AppModel
    @State private var requestingAudio = false
    @State private var audioAsked = false
    @State private var screenGranted = ScreenCaptureKitCapture.hasPermission

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Set up MultiCast").font(.subheadline.weight(.semibold))

            step(number: 1, done: audioAsked,
                 title: "Allow system audio capture",
                 detail: "macOS will ask whether MultiCast may record system audio. That is how it gets the sound it sends to your devices.") {
                Button(requestingAudio ? "Asking…" : "Allow…") {
                    requestingAudio = true
                    Task {
                        await model.requestSystemAudioPermission()
                        requestingAudio = false
                        audioAsked = true
                    }
                }
                .disabled(requestingAudio)
            }

            step(number: 2, done: screenGranted,
                 title: "Screen Recording (optional)",
                 detail: "Only needed for the ScreenCaptureKit capture method (macOS before 14.2, or if the tap misbehaves). Nothing is recorded from your screen.") {
                Button("Allow…") {
                    screenGranted = ScreenCaptureKitCapture.requestPermission()
                    if !screenGranted { SystemLink.privacyAudioCapture.open() }
                }
            }

            step(number: 3, done: model.outputDevices.filter(\.isBluetooth).count >= 2,
                 title: "Connect your Bluetooth devices",
                 detail: "Pair and connect headphones or speakers in System Settings, then tick them below.") {
                Button("Open…") { SystemLink.bluetooth.open() }
            }

            HStack {
                Button("Privacy Settings…") { SystemLink.privacyAudioCapture.open() }
                    .buttonStyle(.link).font(.caption)
                Spacer()
                Button("Done") { model.settings.hasCompletedOnboarding = true }
                    .controlSize(.small)
            }
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private func step<Accessory: View>(number: Int, done: Bool, title: String, detail: String,
                                       @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle")
                .foregroundStyle(done ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout)
                Text(detail).font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            accessory().controlSize(.small)
        }
    }
}
