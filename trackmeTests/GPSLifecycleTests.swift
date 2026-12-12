import CoreLocation
import XCTest

@testable import trackme

@MainActor
final class GPSLifecycleTests: XCTestCase {
    func testRestoringPausedOrUnauthorizedWorkoutPreservesProgressWithoutTracking() {
        let now = Date.now
        let point = RoutePoint(location: location(at: now.addingTimeInterval(-10)), startsNewSegment: true)
        let cases: [(ActiveWorkoutDraft.State, CLAuthorizationStatus)] = [
            (.tracking, .denied), (.paused, .denied), (.paused, .authorizedWhenInUse)
        ]
        for (draftState, status) in cases {
            let manager = SignalTestLocationManager()
            manager.authorizationStatus = status
            let store = InMemoryActiveWorkoutDraftStore()
            let pausedAt = draftState == .paused ? now.addingTimeInterval(-20) : nil
            store.draft = ActiveWorkoutDraft(
                state: draftState, activity: .walk, startDate: now.addingTimeInterval(-60),
                pausedAt: pausedAt, pausedDuration: 0, pauses: [], startsNewSegment: false,
                elapsed: 40, distance: 25, route: [point],
                lastReadyLocation: point, lastRawLocationUpdateAt: point.timestamp
            )
            let tracker = LocationTracker(manager: manager, activeDraftStore: store)
            defer { tracker.discard() }
            tracker.prepareForWorkout()
            let updatesBeforeRestore = manager.startUpdatingLocationCalls

            XCTAssertTrue(tracker.restoreActiveWorkoutIfAvailable(now: now))

            XCTAssertEqual(tracker.state, .paused)
            XCTAssertEqual(tracker.elapsed, draftState == .paused ? 40 : 50, accuracy: 0.001)
            XCTAssertEqual(tracker.distance, 25)
            XCTAssertEqual(tracker.route.count, 1)
            XCTAssertEqual(tracker.errorMessage, tracker.isAuthorized ? nil : LocationTracker.locationAccessMessage)
            XCTAssertEqual(manager.startUpdatingLocationCalls, updatesBeforeRestore)
            XCTAssertEqual(manager.stopUpdatingLocationCalls, 1)
            XCTAssertEqual(store.draft?.state, .paused)
            XCTAssertEqual(store.draft?.pausedAt, pausedAt ?? point.timestamp)
        }
    }

    func testMonitoringDoesNotRetainTracker() async {
        weak var releasedTracker: LocationTracker?
        do {
            let tracker = makeTracker()
            releasedTracker = tracker
            let now = Date.now
            tracker.processLocationUpdates([location(at: now)], receivedAt: now)
            tracker.start()
            await Task.yield()
        }

        XCTAssertNil(releasedTracker)
    }

    func testResumeWithoutPermissionPreservesPauseUntilPermissionReturns() throws {
        for status in [CLAuthorizationStatus.denied, .restricted, .notDetermined] {
            let manager = SignalTestLocationManager()
            manager.authorizationStatus = .authorizedWhenInUse
            let store = InMemoryActiveWorkoutDraftStore()
            let tracker = LocationTracker(manager: manager, activeDraftStore: store)
            defer {
                tracker.discard()
                tracker.readinessTask?.cancel()
            }
            let now = Date.now
            tracker.processLocationUpdates([location(at: now)], receivedAt: now)
            tracker.start()
            tracker.pause()
            XCTAssertEqual(manager.stopUpdatingLocationCalls, 1)
            let paused = try XCTUnwrap(store.draft)
            let elapsed = tracker.elapsed

            tracker.updateAuthorization(status, precise: false)
            tracker.resume()
            XCTAssertEqual(manager.authorizationRequests, status == .notDetermined ? 1 : 0)

            XCTAssertEqual(tracker.state, .paused)
            XCTAssertEqual(tracker.elapsed, elapsed)
            XCTAssertEqual(tracker.errorMessage, LocationTracker.locationAccessMessage)
            XCTAssertEqual(manager.startUpdatingLocationCalls, 1)
            XCTAssertEqual(store.draft?.state, .paused)
            XCTAssertEqual(store.draft?.pausedAt, paused.pausedAt)
            XCTAssertEqual(store.draft?.pauses.count, 0)

            tracker.updateAuthorization(.authorizedWhenInUse, precise: true)
            XCTAssertEqual(tracker.state, .paused)
            tracker.resume()

            XCTAssertEqual(tracker.state, .tracking)
            XCTAssertNil(tracker.errorMessage)
            XCTAssertEqual(manager.startUpdatingLocationCalls, 2)
            XCTAssertNil(store.draft?.pausedAt)
            XCTAssertEqual(store.draft?.pauses.count, 1)
            XCTAssertEqual(store.draft?.pauses.first?.startDate, paused.pausedAt)

            tracker.discard()
            XCTAssertEqual(manager.stopUpdatingLocationCalls, 2)
        }
    }

    func testFinishRestoresReadinessExpiryWithoutAnotherFix() async throws {
        let tracker = trackingTracker(fixAge: 4)
        defer { tracker.readinessTask?.cancel() }
        XCTAssertNotNil(tracker.finish { _ in })
        XCTAssertTrue(tracker.isReadyToStart)
        let expiryTask = try XCTUnwrap(tracker.readinessTask)
        await expiryTask.value
        XCTAssertEqual(tracker.gpsStatus, .finding)
        XCTAssertFalse(tracker.isReadyToStart)
    }

    func testFinishRestartsForegroundUpdatesEvenWithoutAFreshFix() {
        let tracker = trackingTracker(fixAge: 6)
        let manager = tracker.manager as? SignalTestLocationManager
        defer { tracker.readinessTask?.cancel() }
        XCTAssertNotNil(tracker.finish { _ in })
        XCTAssertEqual(tracker.state, .idle)
        XCTAssertEqual(tracker.gpsStatus, .finding)
        XCTAssertEqual(manager?.startUpdatingLocationCalls, 1)
        XCTAssertEqual(manager?.allowsBackgroundLocationUpdates, false)
        XCTAssertEqual(manager?.distanceFilter, kCLDistanceFilterNone)

        let now = Date.now
        tracker.processLocationUpdates([location(at: now)], receivedAt: now)
        XCTAssertTrue(tracker.isReadyToStart)
    }

    func testFailedLocalSaveKeepsPausedWorkoutAndDraftForRetry() throws {
        let now = Date.now
        let store = InMemoryActiveWorkoutDraftStore()
        let tracker = LocationTracker(
            manager: SignalTestLocationManager(), activeDraftStore: store
        )
        tracker.state = .tracking
        tracker.startDate = now.addingTimeInterval(-60)
        tracker.distance = 100
        tracker.pause(now: now.addingTimeInterval(-10))

        XCTAssertThrowsError(try tracker.finish { _ in throw CocoaError(.fileWriteOutOfSpace) })
        XCTAssertEqual(tracker.state, .paused)
        XCTAssertEqual(tracker.distance, 100)
        XCTAssertEqual(store.draft?.pausedAt, now.addingTimeInterval(-10))

        let snapshot = try XCTUnwrap(tracker.finish { _ in })
        XCTAssertEqual(snapshot.duration, 50, accuracy: 0.001)
        XCTAssertTrue(snapshot.pauses.isEmpty)
        XCTAssertEqual(snapshot.endDate, now.addingTimeInterval(-10))
        XCTAssertEqual(tracker.state, .idle)
        XCTAssertNil(store.draft)
    }

    func testApproximateLocationShowsSettingsInsteadOfWaitingForGPS() {
        let manager = SignalTestLocationManager()
        manager.authorizationStatus = .authorizedWhenInUse
        manager.accuracyAuthorization = .reducedAccuracy
        let tracker = LocationTracker(manager: manager, activeDraftStore: InMemoryActiveWorkoutDraftStore())

        tracker.prepareForWorkout()
        XCTAssertTrue(tracker.requiresLocationSettings)
        XCTAssertFalse(tracker.isReadyToStart)
        XCTAssertEqual(tracker.errorMessage, LocationTracker.preciseLocationMessage)
        XCTAssertEqual(manager.startUpdatingLocationCalls, 0)
    }

    func testDiscardDoesNotReviveARecentlyLostSignal() {
        let tracker = trackingTracker(fixAge: 1)
        tracker.locationManager(CLLocationManager(), didFailWithError: CLError(.network))
        tracker.discard()
        XCTAssertFalse(tracker.isReadyToStart)
        XCTAssertEqual(tracker.gpsStatus, .finding)
    }

    func testIdleRecoveryClearsTransientLocationError() {
        for code in [CLError.Code.network, .deferredFailed] {
            let tracker = makeTracker()
            defer { tracker.readinessTask?.cancel() }
            tracker.locationManager(CLLocationManager(), didFailWithError: CLError(code))
            XCTAssertNotNil(tracker.errorMessage)
            let now = Date.now
            tracker.processLocationUpdates([location(at: now)], receivedAt: now)

            XCTAssertEqual(tracker.gpsStatus, .ready)
            XCTAssertTrue(tracker.isReadyToStart)
            XCTAssertNil(tracker.errorMessage)
        }
    }

    func testIdlePoorOrStaleFixDoesNotClearLocationError() {
        let tracker = makeTracker()
        let now = Date.now
        tracker.locationManager(CLLocationManager(), didFailWithError: CLError(.network))
        let error = tracker.errorMessage
        for fix in [location(at: now, accuracy: 100), location(at: now.addingTimeInterval(-31))] {
            tracker.processLocationUpdates([fix], receivedAt: now)

            XCTAssertEqual(tracker.errorMessage, error)
            XCTAssertFalse(tracker.isReadyToStart)
        }
    }

    func testIdleLateFixDoesNotClearRevokedPermissionError() {
        let tracker = makeTracker()
        defer { tracker.readinessTask?.cancel() }
        tracker.updateAuthorization(.denied, precise: false)
        let now = Date.now
        tracker.processLocationUpdates([location(at: now)], receivedAt: now)

        XCTAssertEqual(tracker.errorMessage, LocationTracker.locationAccessMessage)
        XCTAssertTrue(tracker.requiresLocationSettings)
        XCTAssertFalse(tracker.isReadyToStart)
    }

    private func trackingTracker(fixAge: TimeInterval) -> LocationTracker {
        let tracker = makeTracker()
        tracker.state = .tracking
        tracker.startDate = .now.addingTimeInterval(-60)
        tracker.distance = 25
        tracker.gpsStatus = .ready
        tracker.lastReadyLocation = location(at: .now.addingTimeInterval(-fixAge))
        return tracker
    }

    private func makeTracker() -> LocationTracker {
        let manager = SignalTestLocationManager()
        manager.authorizationStatus = .authorizedWhenInUse
        return LocationTracker(
            manager: manager,
            activeDraftStore: InMemoryActiveWorkoutDraftStore()
        )
    }

    private func location(at timestamp: Date, accuracy: CLLocationAccuracy = 5) -> CLLocation {
        CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 41, longitude: -87),
            altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: 5, timestamp: timestamp
        )
    }
}

extension GPSLifecycleTests {
    func testStaleSessionRecoversPausedAtCheckpointAndKeepsIdentity() throws {
        let manager = SignalTestLocationManager()
        manager.authorizationStatus = .authorizedWhenInUse
        let store = InMemoryActiveWorkoutDraftStore()
        let original = LocationTracker(manager: manager, activeDraftStore: store)
        original.startDate = .now.addingTimeInterval(-60)
        original.state = .tracking
        original.distance = 35
        original.saveActiveDraft()
        let draft = try XCTUnwrap(store.draft)
        let tracker = LocationTracker(manager: manager, activeDraftStore: store)
        XCTAssertTrue(tracker.restoreActiveWorkoutIfAvailable(now: .now.addingTimeInterval(86_400)))
        XCTAssertEqual(tracker.elapsed, 60, accuracy: 1)
        XCTAssertEqual(tracker.state, .paused)
        XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
        let snapshot = try XCTUnwrap(tracker.finish { _ in })
        XCTAssertEqual(snapshot.id, draft.sessionID)
        store.draft = draft
        XCTAssertFalse(tracker.restoreActiveWorkoutIfAvailable { $0 == snapshot.id })
        XCTAssertNil(store.draft)
    }

    func testRecoveryAfterClockRollbackKeepsTheRecordedInterval() throws {
        let manager = SignalTestLocationManager()
        manager.authorizationStatus = .authorizedWhenInUse
        let store = InMemoryActiveWorkoutDraftStore()
        let start = Date.now.addingTimeInterval(3_600)
        let checkpoint = start.addingTimeInterval(60)
        store.draft = ActiveWorkoutDraft(
            state: .tracking, activity: .run, startDate: start, pausedAt: nil,
            pausedDuration: 0, pauses: [], startsNewSegment: true, elapsed: 60, distance: 120,
            route: [], lastReadyLocation: nil, lastRawLocationUpdateAt: nil, checkpointDate: checkpoint
        )
        let tracker = LocationTracker(manager: manager, activeDraftStore: store)
        XCTAssertTrue(tracker.restoreActiveWorkoutIfAvailable())
        XCTAssertEqual(tracker.elapsed, 60)
        tracker.resume()
        XCTAssertEqual(tracker.state, .paused)
        XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
        let workout = try XCTUnwrap(tracker.finish { _ in })
        XCTAssertEqual(workout.endDate, checkpoint)
        XCTAssertEqual(workout.duration, 60)
        XCTAssertTrue(workout.pauses.isEmpty)
    }

    func testUnreadableDraftCannotBeOverwritten() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = FileActiveWorkoutDraftStore(fileURL: url)
        XCTAssertNil(try store.load())
        let data = Data("broken".utf8)
        try data.write(to: url)
        defer { try? store.clear() }
        let manager = SignalTestLocationManager()
        manager.authorizationStatus = .authorizedWhenInUse
        let tracker = LocationTracker(manager: manager, activeDraftStore: store)
        XCTAssertFalse(tracker.restoreActiveWorkoutIfAvailable())
        tracker.processLocationUpdates([location(at: .now)], receivedAt: .now)
        tracker.start()
        XCTAssertTrue(tracker.recoveryBlocked)
        XCTAssertEqual(tracker.state, .idle)
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    func testPausedDraftWithoutPauseTimeCannotResumeOrAccrueTime() {
        let store = InMemoryActiveWorkoutDraftStore()
        store.draft = ActiveWorkoutDraft(
            state: .paused, activity: .walk, startDate: .now.addingTimeInterval(-600), pausedAt: nil,
            pausedDuration: 0, pauses: [], startsNewSegment: true, elapsed: 60, distance: 50,
            route: [], lastReadyLocation: nil, lastRawLocationUpdateAt: nil
        )
        let tracker = LocationTracker(manager: SignalTestLocationManager(), activeDraftStore: store)
        XCTAssertFalse(tracker.restoreActiveWorkoutIfAvailable())
        XCTAssertTrue(tracker.recoveryBlocked)
        XCTAssertEqual(store.draft?.elapsed, 60)
    }

    func testQueuedWriteCannotResurrectClearedFile() throws {
        let store = InMemoryActiveWorkoutDraftStore()
        let tracker = LocationTracker(manager: SignalTestLocationManager(), activeDraftStore: store)
        tracker.startDate = .now
        tracker.state = .tracking
        tracker.saveActiveDraft()
        let file = FileActiveWorkoutDraftStore(
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        )
        file.checkpoint(try XCTUnwrap(store.draft)) { _ in }
        try file.clear()
        XCTAssertNil(try file.load())
    }
}

extension GPSLifecycleTests {
    func testFailedDiscardKeepsPausedWorkoutUntilRetry() throws {
        let store = InMemoryActiveWorkoutDraftStore()
        let manager = SignalTestLocationManager()
        manager.authorizationStatus = .authorizedWhenInUse
        let tracker = LocationTracker(manager: manager, activeDraftStore: store)
        tracker.processLocationUpdates([location(at: .now)], receivedAt: .now)
        tracker.start()
        let id = try XCTUnwrap(store.draft?.sessionID)
        store.failClear = true
        tracker.discard()
        XCTAssertEqual(tracker.state, .paused)
        XCTAssertEqual(store.draft?.sessionID, id)
        XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
        XCTAssertNotNil(tracker.storageWarning)

        store.failClear = false
        tracker.discard()
        XCTAssertNil(store.draft)
        XCTAssertNil(tracker.storageWarning)
        XCTAssertEqual(tracker.state, .idle)
    }

    func testPermissionLossFlushesRecentMovementAndStopsBackgroundUpdates() throws {
        let manager = SignalTestLocationManager()
        manager.authorizationStatus = .authorizedWhenInUse
        let store = InMemoryActiveWorkoutDraftStore()
        let tracker = LocationTracker(manager: manager, activeDraftStore: store)
        let start = Date.now.addingTimeInterval(-10)
        tracker.state = .tracking
        tracker.startDate = start
        manager.allowsBackgroundLocationUpdates = true
        tracker.processLocationUpdates([location(at: start)], receivedAt: start)
        let next = CLLocation(
            coordinate: .init(latitude: 41.000_1, longitude: -87), altitude: 0,
            horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: .now
        )
        tracker.processLocationUpdates([next], receivedAt: .now)
        XCTAssertEqual(store.draft?.route.count, 1)
        store.failSave = true
        tracker.updateAuthorization(.authorizedWhenInUse, precise: false)
        XCTAssertEqual(tracker.state, .paused)
        XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
        XCTAssertNotNil(tracker.storageWarning)
        store.failSave = false
        tracker.saveActiveDraft()
        let draft = try XCTUnwrap(store.draft)
        XCTAssertEqual(draft.state, .paused)
        XCTAssertEqual(draft.route.count, 2)
        XCTAssertNil(draft.lastReadyLocation)
        XCTAssertNil(tracker.storageWarning)
    }
}
