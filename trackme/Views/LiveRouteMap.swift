import CoreLocation
import MapKit
import SwiftUI

struct LiveRouteMap: View {
  @Binding var camera: MapCameraPosition
  let tracker: LocationTracker
  let recenter: () -> Void

  var body: some View {
    ZStack {
      Map(position: $camera, interactionModes: [.pan, .zoom]) {
        RouteTrailStyle.trail(tracker.route)

        if let start = tracker.route.first?.coordinate {
          Annotation("", coordinate: start) {
            Circle()
              .fill(TokyoTheme.background)
              .stroke(TokyoTheme.cyan, lineWidth: 3)
              .frame(width: 14, height: 14)
              .accessibilityLabel("Workout start")
          }
        }

        if tracker.canRecordLocation && tracker.state != .paused && tracker.idleUpdatesEnabled {
          UserAnnotation(anchor: .center) { _ in
            ZStack {
              Circle()
                .fill(TokyoTheme.cyan.opacity(0.22))
                .frame(width: 30, height: 30)
              Circle()
                .fill(TokyoTheme.cyan)
                .frame(width: 16, height: 16)
                .overlay {
                  Circle()
                    .stroke(Color.white, lineWidth: 3)
                }
            }
            .accessibilityLabel("Current location")
          }
        }
      }
      .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
      .ignoresSafeArea(edges: .top)
      .overlay(alignment: .bottom) {
        LinearGradient(
          colors: [.clear, TokyoTheme.background],
          startPoint: .top,
          endPoint: .bottom
        )
        .frame(height: 40)
        .allowsHitTesting(false)
      }
    }
    .overlay(alignment: .topLeading) {
      if tracker.state != .idle {
        HStack(spacing: 8) {
          Circle()
            .fill(statusColor)
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
          Text(statusDescription)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(TokyoTheme.primaryText)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(TokyoTheme.background.opacity(0.92), in: Capsule())
        .overlay {
          Capsule().stroke(TokyoTheme.raised, lineWidth: 1)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
      }
    }
    .overlay(alignment: .bottomTrailing) {
      if tracker.canRecordLocation {
        Button(action: recenter) {
          Image(systemName: "location.fill")
            .foregroundStyle(TokyoTheme.cyan)
            .frame(width: 44, height: 44)
            .background(TokyoTheme.background.opacity(0.92), in: Circle())
            .overlay {
              Circle().stroke(TokyoTheme.raised, lineWidth: 1)
            }
        }
        .accessibilityLabel("Recenter map")
        .padding(16)
      }
    }
  }

  private var statusColor: Color {
    if tracker.state == .paused { return TokyoTheme.secondaryText }
    switch tracker.gpsStatus {
    case .ready: return TokyoTheme.cyan
    case .finding, .weak: return TokyoTheme.amber
    case .lost: return TokyoTheme.magenta
    }
  }

  private var statusDescription: String {
    if tracker.state == .paused { return "\(tracker.activity.title) paused" }
    switch tracker.gpsStatus {
    case .finding: return "Finding GPS signal"
    case .ready: return "Tracking your \(tracker.activity.title.lowercased())"
    case .weak: return "GPS signal is weak"
    case .lost: return "Waiting for GPS to return"
    }
  }
}
