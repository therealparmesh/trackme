import SwiftUI

struct WorkoutControlStyle: LabelStyle {
  let fill: Color
  var foreground: Color = TokyoTheme.background
  @Environment(\.dynamicTypeSize) private var size

  func makeBody(configuration: Configuration) -> some View {
    HStack {
      if !size.isAccessibilitySize { configuration.icon }
      configuration.title
    }
    .multilineTextAlignment(.center)
    .foregroundStyle(foreground)
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, minHeight: 56)
    .background(fill, in: RoundedRectangle(cornerRadius: 28))
  }
}

struct StartWorkoutButton: View {
  let tracker: LocationTracker
  let action: () -> Void
  let openSettings: () -> Void

  private var title: String {
    if tracker.authorizationStatus == nil { return "Checking location…" }
    if tracker.requiresLocationSettings { return "Open iPhone Settings" }
    if tracker.isRequestingAuthorization { return "Requesting permission…" }
    if !tracker.canRecordLocation { return "Enable location" }
    if tracker.isReadyToStart { return "Start \(tracker.activity.title.lowercased())" }
    switch tracker.gpsStatus {
    case .weak: return "Waiting for GPS…"
    case .lost: return "GPS signal lost"
    case .ready, .finding: return "Finding GPS…"
    }
  }

  var body: some View {
    let settings = tracker.requiresLocationSettings
    let enabled =
      tracker.authorizationStatus != nil && !tracker.isRequestingAuthorization
      && (!tracker.canRecordLocation || tracker.isReadyToStart)
    Button(action: settings ? openSettings : action) {
      Label(
        title, systemImage: tracker.isReadyToStart ? tracker.activity.systemImage : "location.fill"
      )
      .font(.headline)
      .labelStyle(
        WorkoutControlStyle(
          fill: enabled ? TokyoTheme.cyan : TokyoTheme.raised,
          foreground: enabled ? TokyoTheme.background : TokyoTheme.secondaryText))
    }
    .disabled(!enabled)
    .accessibilityIdentifier("start-workout")
  }
}
