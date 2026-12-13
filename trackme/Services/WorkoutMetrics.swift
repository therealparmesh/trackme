import CoreLocation

enum GPSPointFilter {
  static let maximumReadyAccuracy: CLLocationAccuracy = 25
  static let maximumTrackingAccuracy: CLLocationAccuracy = 50
  static let minimumSampleDistance: CLLocationDistance = 5
  static let maximumSampleDistance: CLLocationDistance = 10
  static let maximumSpeed: CLLocationSpeed = 10
  static let signalTimeout: TimeInterval = 20
  static let readyFixLifetime: TimeInterval = 5
  static let futureTimestampTolerance: TimeInterval = 5

  static func isValid(_ location: CLLocation, now: Date) -> Bool {
    CLLocationCoordinate2DIsValid(location.coordinate)
      && location.horizontalAccuracy >= 0
      && location.timestamp <= now.addingTimeInterval(futureTimestampTolerance)
  }

  static func hasReadyAccuracy(_ location: CLLocation) -> Bool {
    CLLocationCoordinate2DIsValid(location.coordinate)
      && location.horizontalAccuracy >= 0
      && location.horizontalAccuracy <= maximumReadyAccuracy
  }

  static func hasTrackingAccuracy(_ location: CLLocation) -> Bool {
    CLLocationCoordinate2DIsValid(location.coordinate)
      && location.horizontalAccuracy >= 0
      && location.horizontalAccuracy <= maximumTrackingAccuracy
  }

  static func readyExpiration(for location: CLLocation) -> Date {
    location.timestamp.addingTimeInterval(readyFixLifetime)
  }

  static func isReadyFix(_ location: CLLocation, now: Date = .now) -> Bool {
    isValid(location, now: now)
      && hasReadyAccuracy(location)
      && now < readyExpiration(for: location)
  }

  // Standard speed sanity check against the latest usable fix.
  // Floor dt at 1 s so sub-second fused Core Location updates aren't rejected by normal GPS wobble.
  static func isPlausible(_ location: CLLocation, from previous: CLLocation) -> Bool {
    let seconds = location.timestamp.timeIntervalSince(previous.timestamp)
    guard seconds > 0 else { return false }
    return location.distance(from: previous) <= maximumSpeed * max(seconds, 1)
  }

  static func samplingDistance(for location: CLLocation) -> CLLocationDistance {
    min(maximumSampleDistance, max(minimumSampleDistance, location.horizontalAccuracy))
  }

  static func signalTimedOut(since lastUpdate: Date?, now: Date = .now) -> Bool {
    guard let lastUpdate else { return true }
    return now.timeIntervalSince(lastUpdate) > signalTimeout
  }
}

enum ElevationGainCalculator {
  private static let maximumVerticalAccuracy: CLLocationAccuracy = 20
  private static let minimumClimb: CLLocationDistance = 3

  static func totalGain(from route: [RoutePoint]) -> CLLocationDistance {
    route.routeSegments.reduce(0) { total, segment in
      total + gain(from: smoothedAltitudes(from: segment))
    }
  }

  static func hasElevation(_ route: [RoutePoint]) -> Bool {
    route.routeSegments.contains { usableAltitudes(from: $0).count >= 3 }
  }

  private static func usableAltitudes(from segment: [RoutePoint]) -> [CLLocationDistance] {
    segment.compactMap { point in
      point.verticalAccuracy >= 0 && point.verticalAccuracy <= maximumVerticalAccuracy
        ? point.altitude : nil
    }
  }

  private static func smoothedAltitudes(from segment: [RoutePoint]) -> [CLLocationDistance] {
    let values = usableAltitudes(from: segment)
    guard values.count >= 3 else { return [] }
    return values.indices.map { index in
      guard index > 0, index + 1 < values.count else { return values[index] }
      return values[(index - 1)...(index + 1)].sorted()[1]
    }
  }

  // Standard hysteresis accumulator: ignore vertical noise smaller than minimumClimb.
  private static func gain(from altitudes: [CLLocationDistance]) -> CLLocationDistance {
    guard var reference = altitudes.first else { return 0 }
    var total = 0.0
    for altitude in altitudes.dropFirst() {
      let delta = altitude - reference
      if delta >= minimumClimb {
        total += delta
        reference = altitude
      } else if delta <= -minimumClimb {
        reference = altitude
      }
    }
    return total
  }
}
