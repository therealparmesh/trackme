import CoreLocation
import MapKit
import SwiftUI

struct LiveRouteMap: View {
    @Binding var camera: MapCameraPosition
    let tracker: LocationTracker
    let recenter: () -> Void

    var body: some View {
        Map(position: $camera, interactionModes: [.pan, .zoom]) {
            RouteTrailStyle.trail(tracker.route)

            if let start = tracker.route.first?.coordinate {
                Annotation("Start", coordinate: start) {
                    Circle()
                        .fill(TokyoTheme.background)
                        .stroke(TokyoTheme.cyan, lineWidth: 3)
                        .frame(width: 14, height: 14)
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
        .overlay(alignment: .topLeading) {
            if tracker.state != .idle {
                Text(statusDescription)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(TokyoTheme.background.opacity(0.92), in: Capsule())
                    .padding(16)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if tracker.canRecordLocation {
                Button(action: recenter) {
                    Image(systemName: "location.fill")
                        .frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel("Recenter map")
                .padding(16)
            }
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
