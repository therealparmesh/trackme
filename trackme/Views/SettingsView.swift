import SwiftUI

struct SettingsView: View {
    @Environment(HealthKitService.self) private var health
    @AppStorage(AppPreferenceKey.autoSyncHealth) private var autoSync = true
    @AppStorage(AppPreferenceKey.hapticControls) private var haptics = true

    var body: some View {
        Form {
            Section {
                if health.isConnected {
                    Label("Apple Health connected", systemImage: "heart.fill")
                    Toggle("Sync new workouts", isOn: $autoSync)
                } else {
                    Button {
                        Task { await health.requestAccess() }
                    } label: {
                        Label(
                            health.isAvailable ? "Connect Apple Health" : "Apple Health unavailable",
                            systemImage: "heart")
                    }
                    .disabled(!health.isAvailable || health.isWorking)
                }
                if let message = health.authorizationMessage {
                    Text(message).foregroundStyle(TokyoTheme.amber)
                }
            } footer: {
                Text("When sync is on, completed workouts, distance and GPS routes are added to Apple Health.")
            }

            Section {
                Toggle("Haptic feedback", isOn: $haptics)
            } footer: {
                Text("Feel a tap when using workout controls.")
            }

            Section("Privacy") {
                Text("GPS warms up on Track and runs in the background only while recording.")
                Text("Manage location and Health permissions in iPhone Settings.")
            }
        }
        .navigationTitle("Settings")
        .scrollContentBackground(.hidden)
        .background(TokyoTheme.background)
        .tint(TokyoTheme.cyan)
    }
}
