import CoreLocation
import XCTest

@testable import trackme

@MainActor
final class GPSContinuityTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000)

    func testSilentSignalLossBreaksRouteAndPreventsDistanceJump() {
        let tracker = tracker()
        send(tracker, latitude: 41, seconds: 1)
        send(tracker, latitude: 41.000_1, seconds: 11)
        let distanceBeforeGap = tracker.distance

        tracker.refreshSignalTimeout(now: start.addingTimeInterval(35))
        XCTAssertEqual(tracker.gpsStatus, .lost)
        send(tracker, latitude: 41.01, seconds: 40)

        XCTAssertEqual(tracker.distance, distanceBeforeGap, accuracy: 0.001)
        XCTAssertEqual(tracker.route.routeSegments.count, 2)
        XCTAssertEqual(tracker.gpsStatus, .ready)
    }

    func testProlongedInaccurateFixesDoNotBridgeRecovery() {
        let tracker = tracker()
        send(tracker, latitude: 41, seconds: 1)
        let distanceBeforeGap = tracker.distance
        for seconds in stride(from: 6, through: 136, by: 5) {
            send(tracker, latitude: 41.001, seconds: Double(seconds), accuracy: 100)
            tracker.refreshSignalTimeout(now: start.addingTimeInterval(Double(seconds)))
        }
        XCTAssertEqual(tracker.gpsStatus, .lost)
        send(tracker, latitude: 41.002, seconds: 141)

        XCTAssertEqual(tracker.distance, distanceBeforeGap, accuracy: 0.001)
        XCTAssertEqual(tracker.route.routeSegments.count, 2)
        XCTAssertEqual(tracker.gpsStatus, .ready)
    }

    func testRecoveryBeforeNextMonitorTickStillBreaksGap() {
        let tracker = tracker()
        send(tracker, latitude: 41, seconds: 1)
        send(tracker, latitude: 41.000_1, seconds: 11)
        let distanceBeforeGap = tracker.distance
        for seconds in stride(from: 16, through: 31, by: 5) {
            tracker.refreshSignalTimeout(now: start.addingTimeInterval(Double(seconds)))
        }
        // Recovery arrives after the timeout but before the next timer tick at 36.
        send(tracker, latitude: 41.000_5, seconds: 35)

        XCTAssertEqual(tracker.distance, distanceBeforeGap, accuracy: 0.001)
        XCTAssertEqual(tracker.route.routeSegments.count, 2)
    }

    func testContinuousBackgroundBatchPreservesRoute() {
        let tracker = tracker()
        send(tracker, latitude: 41, seconds: 1)
        let batch = (1...6).map { index in
            location(latitude: 41 + Double(index) * 0.000_1, seconds: Double(index * 10 + 1))
        }
        tracker.refreshSignalTimeout(now: start.addingTimeInterval(61))
        XCTAssertEqual(tracker.gpsStatus, .lost)
        tracker.processLocationUpdates(batch, receivedAt: start.addingTimeInterval(61))

        XCTAssertEqual(tracker.route.count, 7)
        XCTAssertEqual(tracker.route.routeSegments.count, 1)
        XCTAssertGreaterThan(tracker.distance, 60)
        XCTAssertEqual(tracker.gpsStatus, .ready)
    }

    func testGapInsideBackgroundBatchStartsNewSegment() {
        let tracker = tracker()
        let batch = [
            location(latitude: 41, seconds: 1),
            location(latitude: 41.000_1, seconds: 11),
            location(latitude: 41.002, seconds: 61),
            location(latitude: 41.002_1, seconds: 71)
        ]
        tracker.processLocationUpdates(batch, receivedAt: start.addingTimeInterval(71))

        XCTAssertEqual(tracker.route.count, 4)
        XCTAssertEqual(tracker.route.routeSegments.count, 2)
        XCTAssertEqual(tracker.distance, 22.21, accuracy: 0.1)
    }

    func testStationaryAccurateUpdatesKeepSignalAliveWithoutAddingDistance() {
        let tracker = tracker()
        send(tracker, latitude: 41, seconds: 1)
        for seconds in stride(from: 6, through: 61, by: 5) {
            send(tracker, latitude: 41.000_01, seconds: Double(seconds), accuracy: 45)
        }
        tracker.refreshSignalTimeout(now: start.addingTimeInterval(65))

        XCTAssertNotEqual(tracker.gpsStatus, .lost)
        XCTAssertEqual(tracker.distance, 0)
        XCTAssertEqual(tracker.route.count, 1)
    }

    func testDuplicateAndOutOfOrderSamplesCannotRenewSignal() {
        let tracker = tracker()
        send(tracker, latitude: 41, seconds: 1)
        send(tracker, latitude: 41.000_1, seconds: 11)
        tracker.processLocationUpdates(
            [
                location(latitude: 41.000_1, seconds: 11),
                location(latitude: 41.001, seconds: 5)
            ], receivedAt: start.addingTimeInterval(30))

        XCTAssertEqual(tracker.lastRawLocationUpdateAt, start.addingTimeInterval(11))
        XCTAssertEqual(tracker.route.count, 2)
        tracker.refreshSignalTimeout(now: start.addingTimeInterval(32))
        XCTAssertEqual(tracker.gpsStatus, .lost)
    }

    func testStaleContinuousBatchRecordsHistoryWithoutClaimingCurrentSignal() {
        let tracker = tracker()
        send(tracker, latitude: 41, seconds: 1)
        tracker.processLocationUpdates(
            [
                location(latitude: 41.000_1, seconds: 11),
                location(latitude: 41.000_2, seconds: 21)
            ], receivedAt: start.addingTimeInterval(100))

        XCTAssertEqual(tracker.route.count, 3)
        XCTAssertGreaterThan(tracker.distance, 20)
        XCTAssertEqual(tracker.gpsStatus, .lost)
    }

    func testWeakFixesCannotKeepInitialAcquisitionAliveForever() {
        let tracker = tracker()
        for seconds in stride(from: 5, through: 30, by: 5) {
            send(tracker, latitude: 41, seconds: Double(seconds), accuracy: 100)
        }
        XCTAssertEqual(tracker.gpsStatus, .lost)
        XCTAssertTrue(tracker.route.isEmpty)
        send(tracker, latitude: 41, seconds: 31, accuracy: 45)
        XCTAssertEqual(tracker.route.count, 1)
        send(tracker, latitude: 41, seconds: 35)
        XCTAssertEqual(tracker.route.count, 1)
        XCTAssertEqual(tracker.distance, 0)
    }

    func testUsableSignalTimestampSurvivesDraftRoundTrip() throws {
        let store = InMemoryActiveWorkoutDraftStore()
        let tracker = LocationTracker(manager: SignalTestLocationManager(), activeDraftStore: store)
        tracker.state = .tracking
        tracker.startDate = start
        send(tracker, latitude: 41, seconds: 1)
        send(tracker, latitude: 41, seconds: 10, accuracy: 100)
        tracker.saveActiveDraft()
        let draft = try XCTUnwrap(store.draft)
        let restored = try JSONDecoder().decode(ActiveWorkoutDraft.self, from: JSONEncoder().encode(draft))

        XCTAssertEqual(restored.lastRawLocationUpdateAt, start.addingTimeInterval(10))
        XCTAssertEqual(restored.lastUsableLocationUpdateAt, start.addingTimeInterval(1))

        store.draft = restored
        store.draft?.checkpointDate = start.addingTimeInterval(10)
        let manager = SignalTestLocationManager()
        manager.authorizationStatus = .authorizedWhenInUse
        let resumed = LocationTracker(manager: manager, activeDraftStore: store)
        defer { resumed.discard() }
        XCTAssertTrue(resumed.restoreActiveWorkoutIfAvailable(now: start.addingTimeInterval(11)))
        XCTAssertEqual(resumed.gpsStatus, .weak)
        resumed.refreshSignalTimeout(now: start.addingTimeInterval(22))
        XCTAssertEqual(resumed.gpsStatus, .lost)
    }

    func testLegacyDraftWithOnlyPoorRecentFixesRestoresWithNewAnchor() throws {
        let store = InMemoryActiveWorkoutDraftStore()
        let point = RoutePoint(location: location(latitude: 41, seconds: 1), startsNewSegment: true)
        let legacy = ActiveWorkoutDraft(
            state: .tracking, activity: .walk, startDate: start, pausedAt: nil,
            pausedDuration: 0, pauses: [], startsNewSegment: false, elapsed: 60,
            distance: 20, route: [point], lastReadyLocation: point,
            lastRawLocationUpdateAt: start.addingTimeInterval(60)
        )
        let encoded = try JSONEncoder().encode(legacy)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(json["lastUsableLocationUpdateAt"])
        store.draft = try JSONDecoder().decode(ActiveWorkoutDraft.self, from: encoded)
        let manager = SignalTestLocationManager()
        manager.authorizationStatus = .authorizedWhenInUse
        let tracker = LocationTracker(
            manager: manager, activeDraftStore: store
        )
        defer { tracker.discard() }
        XCTAssertTrue(tracker.restoreActiveWorkoutIfAvailable(now: start.addingTimeInterval(65)))
        send(tracker, latitude: 41.002, seconds: 66)

        XCTAssertEqual(tracker.distance, 20)
        XCTAssertEqual(tracker.route.routeSegments.count, 2)
    }

    func testSlowWalkingRecordsDistanceWithContinuousFixes() {
        let tracker = tracker()
        for index in 0...30 {
            let fix = CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: 41 + Double(index) / 111_053, longitude: -87),
                altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
                course: -1, courseAccuracy: -1, speed: 0.2, speedAccuracy: 0.05,
                timestamp: start.addingTimeInterval(Double(index * 5))
            )
            tracker.processLocationUpdates([fix], receivedAt: fix.timestamp)
        }
        // The unsampled tail can be shorter than the 5 m recording interval.
        XCTAssertEqual(tracker.distance, 30, accuracy: 5)
        XCTAssertEqual(tracker.route.routeSegments.count, 1)
        XCTAssertEqual(tracker.gpsStatus, .ready)
    }

    func testRecoveryRecordsWithModerateAccuracy() {
        let tracker = tracker()
        tracker.routeAnchorNotBefore = start.addingTimeInterval(10)
        send(tracker, latitude: 41, seconds: 11, accuracy: 40)
        send(tracker, latitude: 41.000_3, seconds: 26, accuracy: 40)
        XCTAssertEqual(tracker.route.count, 2)
        XCTAssertGreaterThan(tracker.distance, 30)
        XCTAssertEqual(tracker.gpsStatus, .weak)
    }

    private func tracker() -> LocationTracker {
        let tracker = LocationTracker(
            manager: SignalTestLocationManager(),
            activeDraftStore: InMemoryActiveWorkoutDraftStore()
        )
        tracker.state = .tracking
        tracker.startDate = start
        return tracker
    }

    private func send(_ tracker: LocationTracker, latitude: Double, seconds: Double, accuracy: Double = 5) {
        let fix = location(latitude: latitude, seconds: seconds, accuracy: accuracy)
        tracker.processLocationUpdates([fix], receivedAt: fix.timestamp)
    }

    private func location(latitude: Double, seconds: Double, accuracy: Double = 5) -> CLLocation {
        CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: -87),
            altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: 5,
            course: -1, courseAccuracy: -1, speed: 1.2, speedAccuracy: 0.2,
            timestamp: start.addingTimeInterval(seconds)
        )
    }
}

extension GPSContinuityTests {
    func testIsolatedJumpAndRepeatedJitterCannotCreateWorkout() {
        for meters in [6.0, 60.0] {
            let recorder = tracker()
            for index in 0...8 {
                let offset = index.isMultiple(of: 2) ? 0 : meters / 111_111
                send(recorder, latitude: 41 + offset, seconds: Double(index), accuracy: 10)
            }
            XCTAssertEqual(recorder.distance, 0)
            XCTAssertFalse(recorder.hasMeaningfulWorkout)
        }
    }

    func testRepeatedBadFixesAfterStandingStillDoNotMoveTheRoute() {
        let recorder = tracker()
        for second in 0...60 {
            send(recorder, latitude: 41, seconds: Double(second))
        }
        for second in 61...70 {
            send(recorder, latitude: 41.000_6, seconds: Double(second))
        }
        XCTAssertEqual(recorder.gpsStatus, .weak)
        send(recorder, latitude: 41.000_1, seconds: 71)
        XCTAssertEqual(recorder.route.count, 2)
        XCTAssertEqual(recorder.distance, 11.1, accuracy: 0.1)
        XCTAssertEqual(recorder.gpsStatus, .ready)
    }

    func testInaccurateReadingCannotShortenTheIntervalOfARun() {
        let recorder = tracker()
        send(recorder, latitude: 41, seconds: 0)
        send(recorder, latitude: 41.01, seconds: 9, accuracy: 100)
        for second in 10...15 {
            send(recorder, latitude: 41 + Double(second) * 0.000_03, seconds: Double(second))
        }
        XCTAssertEqual(recorder.distance, 50, accuracy: 5)
        XCTAssertEqual(recorder.route.routeSegments.count, 1)
        XCTAssertEqual(recorder.gpsStatus, .ready)
    }

    func testSustainedFastRunRecordsFullDistance() {
        let recorder = tracker()
        recorder.activity = .run
        for index in 0...6 {
            send(recorder, latitude: 41 + Double(index) * 0.000_18, seconds: Double(index * 3))
        }
        XCTAssertEqual(recorder.distance, 120, accuracy: 1)
        XCTAssertEqual(recorder.route.routeSegments.count, 1)
    }

    func testFastTurnKeepsBothLegs() {
        let recorder = tracker()
        send(recorder, latitude: 41, seconds: 0)
        send(recorder, latitude: 41.000_18, seconds: 3)
        let turn = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 41.000_18, longitude: -86.999_76),
            altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: start.addingTimeInterval(6)
        )
        recorder.processLocationUpdates([turn], receivedAt: turn.timestamp)
        XCTAssertEqual(recorder.distance, 40, accuracy: 0.5)
        XCTAssertEqual(recorder.route.count, 3)
    }

    func testLessAccurateWalkAccumulatesSmallStepsAndCrossesSaveThreshold() {
        let recorder = tracker()
        for index in 0...5 {
            send(recorder, latitude: 41 + Double(index) * 0.000_04, seconds: Double(index * 3), accuracy: 10)
        }
        XCTAssertEqual(recorder.distance, 13.3, accuracy: 0.1)
        XCTAssertFalse(recorder.hasMeaningfulWorkout)
        send(recorder, latitude: 41.000_24, seconds: 18, accuracy: 10)
        XCTAssertEqual(recorder.distance, 26.65, accuracy: 0.1)
        XCTAssertTrue(recorder.hasMeaningfulWorkout)
    }

    func testAltitudeChangeAloneCannotAddDistance() {
        let recorder = tracker()
        send(recorder, latitude: 41, seconds: 0)
        let fix = CLLocation(
            coordinate: .init(latitude: 41, longitude: -87), altitude: 100,
            horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: start.addingTimeInterval(15)
        )
        recorder.processLocationUpdates([fix], receivedAt: fix.timestamp)
        XCTAssertEqual(recorder.distance, 0)
        XCTAssertEqual(recorder.gpsStatus, .ready)
    }

    func testModerateFixClearsTransportError() {
        let recorder = tracker()
        recorder.errorMessage = "Network failure"
        send(recorder, latitude: 41, seconds: 1, accuracy: 35)
        XCTAssertNil(recorder.errorMessage)
        XCTAssertEqual(recorder.gpsStatus, .weak)
    }
}
