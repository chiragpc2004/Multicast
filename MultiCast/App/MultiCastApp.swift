import AppKit
import SwiftUI

@main
struct MultiCastApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
                .environmentObject(model)
        } label: {
            StatusItemLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(model)
        }
    }
}

/// Menu-bar icon: idle / routing / error, with the device count while routing.
struct StatusItemLabel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: model.statusSymbol)
            if model.isActive, model.activeDeviceCount > 0 {
                Text("\(model.activeDeviceCount)")
                    .monospacedDigit()
            }
        }
        .accessibilityLabel("MultiCast: \(model.statusText)")
    }
}
