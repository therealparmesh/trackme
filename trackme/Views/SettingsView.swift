import SwiftUI

struct SettingsView: View {
  @Environment(HealthKitService.self) private var health
  @AppStorage(AppPreferenceKey.autoSyncHealth) private var autoSync = true
  @AppStorage(AppPreferenceKey.hapticControls) private var haptics = true

  var body: some View {
    Form {
      Section {
        if health.isConnected {
          Label {
            Text("Apple Health connected")
              .foregroundStyle(TokyoTheme.primaryText)
          } icon: {
            Image(systemName: "heart.fill")
              .foregroundStyle(TokyoTheme.cyan)
          }
          Toggle("Sync new workouts", isOn: $autoSync)
            .foregroundStyle(TokyoTheme.primaryText)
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
        Text(
          "When sync is on, completed workouts, distance and GPS routes are added to Apple Health."
        )
        .foregroundStyle(TokyoTheme.secondaryText)
      }
      .listRowBackground(TokyoTheme.surface)
      .listRowSeparatorTint(TokyoTheme.raised)

      Section {
        Toggle("Haptic feedback", isOn: $haptics)
          .foregroundStyle(TokyoTheme.primaryText)
      } footer: {
        Text("Feel a tap when using workout controls.")
          .foregroundStyle(TokyoTheme.secondaryText)
      }
      .listRowBackground(TokyoTheme.surface)
      .listRowSeparatorTint(TokyoTheme.raised)

      Section {
        Text("GPS warms up on Track and runs in the background only while recording.")
          .foregroundStyle(TokyoTheme.primaryText)
        Text("Manage location and Health permissions in iPhone Settings.")
          .foregroundStyle(TokyoTheme.primaryText)
      } header: {
        Text("Privacy")
          .foregroundStyle(TokyoTheme.secondaryText)
      }
      .listRowBackground(TokyoTheme.surface)
      .listRowSeparatorTint(TokyoTheme.raised)
    }
    .navigationTitle("Settings")
    .scrollContentBackground(.hidden)
    .background(TokyoTheme.background)
    .tint(TokyoTheme.cyan)
  }
}
