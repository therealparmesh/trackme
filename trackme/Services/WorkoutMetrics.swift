import CoreLocation

enum GPSPointFilter {
    private static let maximumReadyHorizontalAccuracy: CLLocationAccuracy = 25
    private static let maximumTrackingHorizontalAccuracy: CLLocationAccuracy = 50
    private static let signalTimeout: TimeInterval = 20
    private static let readyFixLifetime: TimeInterval = 5
    static let futureTimestampTolerance: TimeInterval = 5

    private static let maximumSampleSpacing: CLLocationDistance = 10
    private static let maximumRunningSpeed: CLLocationSpeed = 10

    // The last recorded point can be up to one sampling interval behind the previous fix.
    static func maximumDisplacement(after seconds: TimeInterval) -> CLLocationDistance {
        maximumSampleSpacing + maximumRunningSpeed * seconds
    }

    static func samplingDistance(for fix: CLLocation) -> CLLocationDistance {
        min(maximumSampleSpacing, max(5, fix.horizontalAccuracy))
    }

    static func isReadyFix(_ location: CLLocation, now: Date = .now) -> Bool {
        hasReadyAccuracy(location)
            && now < readyFixExpiration(for: location)
            && location.timestamp <= now.addingTimeInterval(futureTimestampTolerance)
    }

    static func readyFixExpiration(for location: CLLocation) -> Date {
        location.timestamp.addingTimeInterval(readyFixLifetime)
    }

    static func hasReadyAccuracy(_ location: CLLocation) -> Bool {
        CLLocationCoordinate2DIsValid(location.coordinate)
            && location.horizontalAccuracy >= 0
            && location.horizontalAccuracy <= maximumReadyHorizontalAccuracy
    }

    static func hasTrackingAccuracy(_ location: CLLocation) -> Bool {
        CLLocationCoordinate2DIsValid(location.coordinate)
            && location.horizontalAccuracy >= 0
            && location.horizontalAccuracy <= maximumTrackingHorizontalAccuracy
    }

    static func isValidSample(_ location: CLLocation, since date: Date, now: Date) -> Bool {
        CLLocationCoordinate2DIsValid(location.coordinate)
            && location.horizontalAccuracy >= 0
            && location.timestamp >= date
            && location.timestamp <= now.addingTimeInterval(futureTimestampTolerance)
    }

    static func signalTimedOut(since lastUpdateAt: Date?, now: Date = .now) -> Bool {
        guard let lastUpdateAt else { return true }
        return now.timeIntervalSince(lastUpdateAt) > signalTimeout
    }
}

enum ElevationGainCalculator {
    private static let maximumVerticalAccuracy: CLLocationAccuracy = 20
    private static let minimumClimb: CLLocationDistance = 3

    static func totalGain(from route: [RoutePoint]) -> CLLocationDistance {
        route.routeSegments.reduce(0) { gain, segment in
            gain + gainForSegment(segment)
        }
    }

    private static func gainForSegment(_ segment: [RoutePoint]) -> CLLocationDistance {
        let samples = usableAltitudes(segment)
        let altitudes = medianFilteredAltitudes(from: samples)
        return gain(from: altitudes)
    }

    private static func usableAltitudes(_ segment: [RoutePoint]) -> [RoutePoint] {
        let accurateSamples = segment.filter {
            $0.verticalAccuracy >= 0 && $0.verticalAccuracy <= maximumVerticalAccuracy
        }
        return removingAltitudeSpikes(from: accurateSamples)
    }

    private static func removingAltitudeSpikes(from samples: [RoutePoint]) -> [RoutePoint] {
        guard let first = samples.first else { return [] }
        return samples.dropFirst().reduce(into: [first]) { accepted, sample in
            guard let previous = accepted.last else { return }
            let seconds = sample.timestamp.timeIntervalSince(previous.timestamp)
            guard seconds > 0 else { return }
            let maximumChange = max(8, seconds * 4)
            if abs(sample.altitude - previous.altitude) <= maximumChange {
                accepted.append(sample)
            }
        }
    }

    static func hasElevation(_ route: [RoutePoint]) -> Bool {
        route.routeSegments.contains { segment in
            usableAltitudes(segment).count >= 3
        }
    }

    private static func medianFilteredAltitudes(from samples: [RoutePoint]) -> [CLLocationDistance] {
        guard samples.count >= 3 else { return [] }
        var values = samples.map(\.altitude)
        // Ignore an isolated endpoint jump when its two neighbors agree.
        for (end, next, third) in [(0, 1, 2), (values.count - 1, values.count - 2, values.count - 3)] {
            let neighborsAgree = abs(values[next] - values[third]) < minimumClimb
            if neighborsAgree && abs(values[end] - values[next]) >= minimumClimb {
                values[end] = values[next]
            }
        }
        return values.indices.map { index in
            guard index > 0, index + 1 < values.count else { return values[index] }
            let median = values[(index - 1)...(index + 1)].sorted()[1]
            // Preserve a short peak when its prominence exceeds the reported uncertainty.
            return abs(values[index] - median) > samples[index].verticalAccuracy ? values[index] : median
        }
    }

    private static func gain(from altitudes: [CLLocationDistance]) -> CLLocationDistance {
        guard let first = altitudes.first else { return 0 }
        var valley = first
        var peak = first
        var total = 0.0
        for altitude in altitudes.dropFirst() {
            if peak - altitude >= minimumClimb {
                if peak - valley >= minimumClimb { total += peak - valley }
                valley = altitude
                peak = altitude
            } else {
                valley = min(valley, altitude)
                peak = max(peak, altitude)
            }
        }
        if peak - valley >= minimumClimb { total += peak - valley }
        return total
    }
}
