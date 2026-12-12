import CoreLocation
import XCTest

@testable import trackme

final class WorkoutMetricsTests: XCTestCase {
    func testReadinessRequiresBetterAccuracyThanRecording() {
        let now = Date.now
        let borderline = location(latitude: 41, horizontalAccuracy: 25, timestamp: now)
        let moderate = location(latitude: 41, horizontalAccuracy: 25.1, timestamp: now)
        XCTAssertTrue(GPSPointFilter.isReadyFix(borderline, now: now))
        XCTAssertFalse(GPSPointFilter.isReadyFix(moderate, now: now))
        XCTAssertTrue(GPSPointFilter.hasTrackingAccuracy(moderate))
    }

    func testReadyFixRejectsInvalidCoordinate() {
        let now = Date(timeIntervalSince1970: 1_000)
        let invalid = location(
            coordinate: CLLocationCoordinate2D(latitude: 100, longitude: -87),
            altitude: 0,
            timestamp: now
        )

        XCTAssertFalse(GPSPointFilter.isReadyFix(invalid, now: now))
    }
}

extension WorkoutMetricsTests {
    func testElevationSumsTwoClimbsWithoutCountingTheDescent() {
        let route = [100, 102, 106, 111, 116, 116, 113, 108, 108, 112, 116].enumerated().map { index, altitude in
            routePoint(
                latitude: 41.0 + (Double(index) * 0.000_1),
                altitude: Double(altitude),
                timestamp: Date(timeIntervalSince1970: Double(index) * 2),
                startsNewSegment: index == 0
            )
        }

        XCTAssertEqual(ElevationGainCalculator.totalGain(from: route), 24, accuracy: 0.001)
    }

    func testElevationGainIgnoresSmallJitterAndPauseGap() {
        let route = [
            routePoint(
                latitude: 41,
                altitude: 100,
                timestamp: .init(timeIntervalSince1970: 0),
                startsNewSegment: true
            ),
            routePoint(
                latitude: 41.1,
                altitude: 101,
                timestamp: .init(timeIntervalSince1970: 2),
                startsNewSegment: false
            ),
            routePoint(
                latitude: 41.2,
                altitude: 99,
                timestamp: .init(timeIntervalSince1970: 4),
                startsNewSegment: false
            ),
            routePoint(
                latitude: 42,
                altitude: 140,
                timestamp: .init(timeIntervalSince1970: 30),
                startsNewSegment: true
            ),
            routePoint(
                latitude: 42.1,
                altitude: 142,
                timestamp: .init(timeIntervalSince1970: 32),
                startsNewSegment: false
            )
        ]

        XCTAssertEqual(ElevationGainCalculator.totalGain(from: route), 0, accuracy: 0.001)
    }

    private func routePoint(
        latitude: Double,
        altitude: Double = 180,
        timestamp: Date = .now,
        startsNewSegment: Bool
    ) -> RoutePoint {
        RoutePoint(
            location: location(latitude: latitude, altitude: altitude, timestamp: timestamp),
            startsNewSegment: startsNewSegment
        )
    }

    private func location(
        latitude: Double,
        altitude: Double = 0,
        horizontalAccuracy: Double = 5,
        timestamp: Date
    ) -> CLLocation {
        location(
            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: -87),
            altitude: altitude,
            horizontalAccuracy: horizontalAccuracy,
            timestamp: timestamp
        )
    }

    private func location(
        coordinate: CLLocationCoordinate2D,
        altitude: Double,
        horizontalAccuracy: Double = 5,
        timestamp: Date
    ) -> CLLocation {
        CLLocation(
            coordinate: coordinate,
            altitude: altitude,
            horizontalAccuracy: horizontalAccuracy,
            verticalAccuracy: 5,
            timestamp: timestamp
        )
    }
}

extension WorkoutMetricsTests {
    func testElevationRequiresEnoughUsableSamplesAndRejectsEndpointSpike() {
        func profile(_ values: [Double]) -> [RoutePoint] {
            values.enumerated().map { index, value in
                routePoint(
                    latitude: 41, altitude: value, timestamp: Date(timeIntervalSince1970: Double(index) * 4),
                    startsNewSegment: index == 0)
            }
        }
        XCTAssertFalse(ElevationGainCalculator.hasElevation(profile([100, 101])))
        XCTAssertEqual(ElevationGainCalculator.totalGain(from: profile([100, 100, 106])), 0)
        XCTAssertEqual(ElevationGainCalculator.totalGain(from: profile([100, 106, 100])), 6)
    }
}
