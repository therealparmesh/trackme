import CoreLocation
import XCTest

@testable import trackme

@MainActor
final class GPSPointFilterTests: XCTestCase {
    func testFirstAnchorRejectsCachedAndInaccurateFixes() {
        let start = Date(timeIntervalSince1970: 1_000)
        let tracker = LocationTracker(
            manager: SignalTestLocationManager(), activeDraftStore: InMemoryActiveWorkoutDraftStore()
        )
        tracker.state = .tracking
        tracker.startDate = start
        let fixes = [
            location(latitude: 41, horizontalAccuracy: 5, timestamp: start.addingTimeInterval(-1)),
            location(latitude: 41.1, horizontalAccuracy: 50.1, timestamp: start),
            location(latitude: 41.2, horizontalAccuracy: 50, speed: 0, timestamp: start.addingTimeInterval(1)),
            location(latitude: 41.3, horizontalAccuracy: 51, timestamp: start.addingTimeInterval(15))
        ]
        tracker.processLocationUpdates(fixes, receivedAt: start.addingTimeInterval(15))
        XCTAssertEqual(tracker.route.map(\.latitude), [41.2])
        XCTAssertEqual(tracker.distance, 0)
    }

    func testSamplingDoesNotDependOnReportedSpeed() {
        let start = Date(timeIntervalSince1970: 1_000)
        let previous = location(latitude: 41, horizontalAccuracy: 10, timestamp: start)
        // Slow, stationary, uncertain and missing speed must not override the recorded path.
        for (speed, accuracy) in [(0.2, 0.05), (0.0, 0.0), (1.2, 2.0), (-1.0, -1.0)] {
            let next = location(
                latitude: 41.000_1, horizontalAccuracy: 10,
                speed: speed, speedAccuracy: accuracy, timestamp: start.addingTimeInterval(10)
            )
            let tracker = LocationTracker(
                manager: SignalTestLocationManager(), activeDraftStore: InMemoryActiveWorkoutDraftStore()
            )
            tracker.state = .tracking
            tracker.startDate = start
            tracker.processLocationUpdates([previous, next], receivedAt: next.timestamp)
            XCTAssertEqual(tracker.distance, 11.1, accuracy: 0.1)
        }
    }

    private func location(
        latitude: Double,
        horizontalAccuracy: CLLocationAccuracy,
        speed: CLLocationSpeed = 1.2,
        speedAccuracy: CLLocationSpeedAccuracy = 0.2,
        timestamp: Date
    ) -> CLLocation {
        CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: -87),
            altitude: 0,
            horizontalAccuracy: horizontalAccuracy,
            verticalAccuracy: 5,
            course: -1,
            courseAccuracy: -1,
            speed: speed,
            speedAccuracy: speedAccuracy,
            timestamp: timestamp
        )
    }
}
