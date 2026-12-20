import MapKit
import SwiftUI

struct SectionTitle: View {
  let title: String

  var body: some View {
    Text(title)
      .font(.subheadline.weight(.semibold))
      .foregroundStyle(TokyoTheme.primaryText)
  }
}

struct DistanceReadout: View {
  let meters: Double
  var font: Font = .system(.largeTitle, design: .rounded, weight: .bold)

  var body: some View {
    let value = MetricFormatter.distance(meters)
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(value)
        .font(font)
        .monospacedDigit()
        .foregroundStyle(TokyoTheme.primaryText)
      Text(MetricFormatter.unit.uppercased())
        .font(.caption.weight(.bold))
        .tracking(1.4)
        .foregroundStyle(TokyoTheme.secondaryText)
    }
    .lineLimit(1)
    .minimumScaleFactor(0.5)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Distance")
    .accessibilityValue("\(value) \(MetricFormatter.spokenUnit)")
  }
}

struct MetricCell: View {
  let label: String
  let value: String
  var spoken: String?

  static func time(_ seconds: TimeInterval) -> Self {
    Self(
      label: "Active time", value: MetricFormatter.duration(seconds),
      spoken: MetricFormatter.spokenTime(seconds))
  }

  static func pace(_ seconds: TimeInterval) -> Self {
    let unit = MetricFormatter.metric ? "kilometer" : "mile"
    return Self(
      label: "Average pace", value: "\(MetricFormatter.pace(seconds)) /\(MetricFormatter.unit)",
      spoken: seconds > 0 ? "\(MetricFormatter.spokenTime(seconds)) per \(unit)" : "Unavailable")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(label)
        .font(.caption)
        .foregroundStyle(TokyoTheme.secondaryText)
      Text(value)
        .font(.title3.weight(.semibold))
        .monospacedDigit()
        .foregroundStyle(TokyoTheme.primaryText)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
    .accessibilityValue(spoken ?? value)
  }
}

struct WorkoutRouteMap: View {
  let route: [RoutePoint]
  let height: CGFloat
  private let camera: MapCameraPosition

  init(route: [RoutePoint], height: CGFloat) {
    self.route = route
    self.height = height
    camera = RouteMapCamera.position(fitting: route)
  }

  var body: some View {
    if route.hasRouteLeg {
      Map(position: .constant(camera), interactionModes: []) {
        RouteTrailStyle.trail(route)

        if let start = route.first?.coordinate {
          Annotation("", coordinate: start) {
            routeMarker(color: TokyoTheme.cyan)
              .accessibilityLabel("Workout start")
          }
        }
        if let finish = route.last?.coordinate {
          Annotation("", coordinate: finish) {
            routeMarker(color: TokyoTheme.magenta)
              .accessibilityLabel("Workout finish")
          }
        }
      }
      .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
      .frame(height: height)
      .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
          .stroke(TokyoTheme.raised.opacity(0.85), lineWidth: 1)
      }
      .accessibilityLabel("Workout route")
    } else {
      VStack(spacing: 10) {
        Image(systemName: "map")
          .font(.title2)
          .foregroundStyle(TokyoTheme.secondaryText)
        Text("Route unavailable")
          .font(.headline)
          .foregroundStyle(TokyoTheme.primaryText)
        Text("This route is missing or could not be read.")
          .font(.caption)
          .multilineTextAlignment(.center)
          .foregroundStyle(TokyoTheme.secondaryText)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, 24)
      }
      .frame(maxWidth: .infinity)
      .frame(height: height)
      .tokyoCard()
    }
  }

  private func routeMarker(color: Color) -> some View {
    Circle()
      .fill(TokyoTheme.background)
      .stroke(color, lineWidth: 3)
      .frame(width: 14, height: 14)
  }
}

struct WorkoutMetricsCard: View {
  let distance: Double
  let duration: TimeInterval
  let averagePace: TimeInterval
  let elevationGain: Double?
  @Environment(\.dynamicTypeSize) private var size

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      SectionTitle(title: "Summary")
      DistanceReadout(meters: distance)

      Rectangle()
        .fill(TokyoTheme.raised)
        .frame(height: 1)

      LazyVGrid(
        columns: Array(
          repeating: GridItem(.flexible(), spacing: 16), count: size.isAccessibilitySize ? 1 : 2),
        alignment: .leading,
        spacing: 18
      ) {
        MetricCell.time(duration)
        MetricCell.pace(averagePace)
        MetricCell(
          label: "Elevation gain",
          value: elevationGain.map(MetricFormatter.elevation) ?? "Unavailable")
      }
    }
    .padding(20)
    .tokyoCard()
  }
}
