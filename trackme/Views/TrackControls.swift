import SwiftUI

struct StartWorkoutButton: View {
    let tracker: LocationTracker
    let action: () -> Void
    let openSettings: () -> Void

    private var title: String {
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
        let enabled = !tracker.isRequestingAuthorization && (!tracker.canRecordLocation || tracker.isReadyToStart)
        Button(action: settings ? openSettings : action) {
            Label(title, systemImage: tracker.isReadyToStart ? tracker.activity.systemImage : "location.fill")
                .font(.headline)
                .foregroundStyle(enabled ? TokyoTheme.background : TokyoTheme.secondaryText)
                .frame(maxWidth: .infinity, minHeight: 56)
                .padding(.vertical, 2)
                .background(enabled ? TokyoTheme.cyan : TokyoTheme.raised, in: Capsule())
        }
        .disabled(!enabled)
        .accessibilityIdentifier("start-workout")
    }
}
