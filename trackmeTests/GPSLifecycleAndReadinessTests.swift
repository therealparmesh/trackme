import CoreLocation
import HealthKit
import XCTest

@testable import trackme

@MainActor
final class GPSLifecycleAndReadinessTests: XCTestCase {
  func testPermissionPromptAndAuthorizationTransitions() {
    let manager = SignalTestLocationManager()
    let tracker = LocationTracker(
      manager: manager, activeDraftStore: InMemoryActiveWorkoutDraftStore())
    tracker.prepareForWorkout()
    tracker.start()
    XCTAssertFalse(tracker.requiresLocationSettings)
    XCTAssertEqual(manager.authorizationRequests, 0)

    tracker.updateAuthorization(.notDetermined, precise: true)
    tracker.start()
    tracker.start()
    XCTAssertEqual(manager.authorizationRequests, 1)
    XCTAssertTrue(tracker.isRequestingAuthorization)

    tracker.updateAuthorization(.denied, precise: false)
    XCTAssertTrue(tracker.requiresLocationSettings)
    XCTAssertFalse(tracker.isRequestingAuthorization)
    XCTAssertFalse(manager.isUpdatingLocation)

    tracker.updateAuthorization(.authorizedWhenInUse, precise: true)
    XCTAssertTrue(manager.isUpdatingLocation)
    XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
    XCTAssertEqual(tracker.gpsStatus, .finding)
    XCTAssertNil(tracker.errorMessage)

    tracker.updateAuthorization(.authorizedWhenInUse, precise: false)
    tracker.prepareForWorkout()
    XCTAssertTrue(tracker.requiresLocationSettings)
    XCTAssertEqual(tracker.errorMessage, LocationTracker.preciseLocationMessage)
    XCTAssertFalse(manager.isUpdatingLocation)
  }

  func testReadinessFreshnessFutureToleranceAndTimeoutBoundaries() {
    let base = Date(timeIntervalSince1970: 1_000)
    let fix = makeTestLocation(timestamp: base)
    let deadline = base.addingTimeInterval(5)
    XCTAssertTrue(GPSPointFilter.isReadyFix(fix, now: deadline.addingTimeInterval(-0.001)))
    XCTAssertFalse(GPSPointFilter.isReadyFix(fix, now: deadline))

    let tooFarAhead = makeTestLocation(timestamp: base.addingTimeInterval(5.001))
    XCTAssertTrue(GPSPointFilter.isReadyFix(makeTestLocation(timestamp: deadline), now: base))
    XCTAssertFalse(GPSPointFilter.isReadyFix(tooFarAhead, now: base))

    let tracker = makeTracker(clock: TestClock(base))
    tracker.processLocationUpdates([fix])
    tracker.start()
    // A rejected timestamp must not extend the signal timeout.
    tracker.processLocationUpdates([tooFarAhead])
    tracker.refreshTracking(at: base.addingTimeInterval(20))
    XCTAssertEqual(tracker.gpsStatus, .ready)
    tracker.refreshTracking(at: base.addingTimeInterval(20.001))
    XCTAssertEqual(tracker.gpsStatus, .lost)
    tracker.discard()
  }

  func testIdleReadinessNewestFixStaleFixAndClockRollbackRecovery() {
    let clock = TestClock(Date(timeIntervalSince1970: 5_000))
    let tracker = makeTracker(clock: clock)

    // Stale 10 s fix cannot enable Start or overwrite .finding.
    tracker.processLocationUpdates(
      [makeTestLocation(timestamp: clock.current.addingTimeInterval(-10))])
    tracker.start()
    XCTAssertEqual(tracker.state, .idle)
    XCTAssertEqual(tracker.gpsStatus, .finding)

    // Newest fix in a batch wins; older fix cannot re-enable Start.
    let previous = makeTestLocation(timestamp: clock.current.addingTimeInterval(-1))
    tracker.processLocationUpdates([previous])
    XCTAssertTrue(tracker.isReadyToStart)
    tracker.processLocationUpdates([
      previous, makeTestLocation(accuracy: 100, timestamp: clock.current)
    ])
    XCTAssertNil(tracker.mapFocusLocation)
    XCTAssertEqual(tracker.gpsStatus, .weak)
    tracker.processLocationUpdates([previous])
    XCTAssertFalse(tracker.isReadyToStart)

    // Clock rollback while idle still allows readiness to recover.
    clock.advance(by: -3_600)
    tracker.processLocationUpdates([makeTestLocation(timestamp: clock.current)])
    XCTAssertTrue(tracker.isReadyToStart)
  }

  func testIdleTransientErrorsClearOnReadyFixButNotOnPoorStaleOrRevoked() {
    let clock = TestClock(Date(timeIntervalSince1970: 5_000))
    for code in [CLError.Code.network, .deferredFailed] {
      let tracker = makeTracker(clock: clock)
      tracker.locationManager(CLLocationManager(), didFailWithError: CLError(code))
      let error = tracker.errorMessage
      XCTAssertNotNil(error)

      for bad in [
        makeTestLocation(accuracy: 100, timestamp: clock.current),
        makeTestLocation(timestamp: clock.current.addingTimeInterval(-31))
      ] {
        tracker.processLocationUpdates([bad])
        XCTAssertEqual(tracker.errorMessage, error)
        XCTAssertFalse(tracker.isReadyToStart)
      }

      clock.advance(by: 1)
      tracker.processLocationUpdates([makeTestLocation(timestamp: clock.current)])
      XCTAssertNil(tracker.errorMessage)
      XCTAssertTrue(tracker.isReadyToStart)
    }

    let revoked = makeTracker(clock: clock)
    revoked.updateAuthorization(.denied, precise: false)
    revoked.processLocationUpdates([makeTestLocation(timestamp: clock.current)])
    XCTAssertEqual(revoked.errorMessage, LocationTracker.locationAccessMessage)
    XCTAssertFalse(revoked.isReadyToStart)
  }

  func testReadinessExpiryCancelsOnReplacementAndNeverOverwritesSignalLoss() async throws {
    let tracker = makeTracker()
    let now = Date.now
    tracker.processLocationUpdates(
      [makeTestLocation(timestamp: now.addingTimeInterval(-4))], receivedAt: now)
    let firstTask = try XCTUnwrap(tracker.readinessTask)
    let replacement = makeTestLocation(timestamp: now)
    tracker.processLocationUpdates([replacement], receivedAt: now)
    await firstTask.value
    XCTAssertTrue(firstTask.isCancelled)
    XCTAssertTrue(tracker.isReadyToStart)

    let lossTracker = makeTracker()
    lossTracker.processLocationUpdates(
      [makeTestLocation(timestamp: now.addingTimeInterval(-4))], receivedAt: now)
    let expiryTask = try XCTUnwrap(lossTracker.readinessTask)
    lossTracker.locationManager(CLLocationManager(), didFailWithError: CLError(.network))
    XCTAssertEqual(lossTracker.gpsStatus, .lost)
    await expiryTask.value
    XCTAssertEqual(lossTracker.gpsStatus, .lost)
  }

  func testMonitoringDoesNotRetainTracker() async {
    weak var releasedTracker: LocationTracker?
    do {
      let tracker = makeTracker()
      releasedTracker = tracker
      let now = Date.now
      tracker.processLocationUpdates([makeTestLocation(timestamp: now)], receivedAt: now)
      tracker.start()
      await Task.yield()
    }
    XCTAssertNil(releasedTracker)
  }

  func testStartPauseResumeFinishAndStalePostFinishCallback() throws {
    let clock = TestClock(Date(timeIntervalSince1970: 5_000))
    let store = InMemoryActiveWorkoutDraftStore()
    let tracker = makeTracker(store: store, clock: clock)

    // A second fix at the exact start time cannot add distance.
    tracker.processLocationUpdates([makeTestLocation(latitude: 41, timestamp: clock.current)])
    tracker.start()
    tracker.processLocationUpdates([
      makeTestLocation(latitude: 41.000_07, timestamp: clock.current)
    ])
    XCTAssertEqual(tracker.distance, 0)

    clock.advance(by: 10)
    tracker.processLocationUpdates([
      makeTestLocation(latitude: 41 + 15.0 / 111_111, timestamp: clock.current)
    ])
    XCTAssertNil(tracker.finish { _ in XCTFail("Short workout should not save") })
    XCTAssertEqual(tracker.state, .tracking)

    tracker.pause()
    tracker.resume()
    XCTAssertTrue(store.draft?.pauses.isEmpty == true)

    clock.advance(by: 5)
    tracker.pause()
    let pausedAt = clock.current
    clock.advance(by: 15)
    tracker.resume()
    XCTAssertEqual(store.draft?.pauses.count, 1)
    XCTAssertEqual(store.draft?.pauses.first?.startDate, pausedAt)

    // A delayed batch can include both paused and active measurements.
    let duringPause = makeTestLocation(
      latitude: 41.005, timestamp: clock.current.addingTimeInterval(-1))
    clock.advance(by: 1)
    let afterResume = makeTestLocation(latitude: 41.01, timestamp: clock.current)
    tracker.processLocationUpdates([duringPause, afterResume])
    XCTAssertEqual(tracker.route.routeSegments.count, 2)
    XCTAssertEqual(tracker.route.last?.latitude, 41.01)

    clock.advance(by: 10)
    tracker.processLocationUpdates([makeTestLocation(latitude: 41.010_2, timestamp: clock.current)])
    let snapshot = try XCTUnwrap(tracker.finish { _ in })
    XCTAssertEqual(snapshot.duration, 26, accuracy: 0.001)
    let segments = LiveHealthStoreClient.routeSegments(for: snapshot)
    let samples = LiveHealthStoreClient.distanceSamples(for: segments)
    let exported = samples.reduce(0) { $0 + $1.quantity.doubleValue(for: .meter()) }
    XCTAssertEqual(exported, snapshot.distance, accuracy: 0.001)
    XCTAssertEqual(tracker.state, .idle)
    XCTAssertTrue(tracker.isReadyToStart)

    // Older callback arriving after finish cannot downgrade readiness.
    tracker.processLocationUpdates([
      makeTestLocation(accuracy: 80, timestamp: clock.current.addingTimeInterval(-1))
    ])
    XCTAssertTrue(tracker.isReadyToStart)
    XCTAssertEqual(tracker.mapFocusLocation?.timestamp, clock.current)
  }
}

extension GPSLifecycleAndReadinessTests {
  func testResumeRequiresPermission() throws {
    let clock = TestClock(Date(timeIntervalSince1970: 5_000))
    for status in [CLAuthorizationStatus.denied, .restricted, .notDetermined] {
      let manager = SignalTestLocationManager()
      let store = InMemoryActiveWorkoutDraftStore()
      let tracker = LocationTracker(manager: manager, activeDraftStore: store, now: clock.now)
      tracker.updateAuthorization(.authorizedWhenInUse, precise: true)
      defer { tracker.discard() }

      tracker.processLocationUpdates([makeTestLocation(timestamp: clock.current)])
      tracker.start()
      clock.advance(by: 5)
      tracker.pause()
      let pausedDraft = try XCTUnwrap(store.draft)

      tracker.updateAuthorization(status, precise: false)
      clock.advance(by: 10)
      tracker.resume()
      XCTAssertEqual(manager.authorizationRequests, status == .notDetermined ? 1 : 0)
      XCTAssertEqual(tracker.state, .paused)
      XCTAssertEqual(store.draft?.pausedAt, pausedDraft.pausedAt)

      tracker.updateAuthorization(.authorizedWhenInUse, precise: true)
      tracker.resume()
      XCTAssertEqual(tracker.state, .tracking)
      XCTAssertEqual(store.draft?.pauses.count, 1)
    }
  }

  func testLeavingTrackStopsIdleUpdatesButKeepsRecording() {
    let clock = TestClock()
    let manager = SignalTestLocationManager()
    let tracker = LocationTracker(
      manager: manager, activeDraftStore: InMemoryActiveWorkoutDraftStore(), now: clock.now)
    tracker.setIdleUpdates(false)
    tracker.updateAuthorization(.authorizedWhenInUse, precise: true)
    tracker.prepareForWorkout()
    XCTAssertFalse(manager.isUpdatingLocation)
    tracker.setIdleUpdates(true)
    XCTAssertTrue(manager.isUpdatingLocation)
    tracker.setIdleUpdates(false)
    XCTAssertFalse(manager.isUpdatingLocation)
    tracker.setIdleUpdates(true)
    tracker.processLocationUpdates([makeTestLocation(timestamp: clock.current)])
    tracker.start()
    tracker.setIdleUpdates(false)
    tracker.prepareForWorkout()
    XCTAssertTrue(manager.isUpdatingLocation)
    XCTAssertTrue(manager.allowsBackgroundLocationUpdates)
    XCTAssertEqual(tracker.state, .tracking)
    tracker.discard()
    XCTAssertFalse(manager.isUpdatingLocation)
    XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
  }

  func testFinishAndDiscardReadinessResetBehavior() async throws {
    let now = Date.now
    let tracker = makeTracker()

    // Finishing with a 4 s-old ready fix schedules expiry without waiting for another callback.
    tracker.state = .tracking
    tracker.startDate = now.addingTimeInterval(-60)
    tracker.distance = 25
    tracker.gpsStatus = .ready
    tracker.lastReadyLocation = makeTestLocation(timestamp: now.addingTimeInterval(-4))
    XCTAssertNotNil(tracker.finish { _ in })
    XCTAssertTrue(tracker.isReadyToStart)
    let expiryTask = try XCTUnwrap(tracker.readinessTask)
    await expiryTask.value
    XCTAssertEqual(tracker.gpsStatus, .finding)

    // Discarding after network loss does not revive a recently lost signal.
    tracker.state = .tracking
    tracker.startDate = now.addingTimeInterval(-30)
    tracker.lastReadyLocation = makeTestLocation(timestamp: now)
    tracker.locationManager(CLLocationManager(), didFailWithError: CLError(.network))
    tracker.discard()
    XCTAssertFalse(tracker.isReadyToStart)
    XCTAssertEqual(tracker.gpsStatus, .finding)
  }

  func testReadinessExpiryReschedulesAcrossClockSlewAndStartExpiresStaleFix() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 5_000))
    let tracker = makeTracker(clock: clock)
    tracker.processLocationUpdates(
      [makeTestLocation(timestamp: clock.current.addingTimeInterval(-4.95))])
    let expiryTask = try XCTUnwrap(tracker.readinessTask)

    // Sleep past the initial 50 ms delay without advancing wall clock (simulating NTP slew).
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(tracker.gpsStatus, .ready)
    XCTAssertTrue(tracker.isReadyToStart)

    clock.advance(by: 0.1)
    await expiryTask.value
    XCTAssertEqual(tracker.gpsStatus, .finding)
    XCTAssertFalse(tracker.isReadyToStart)

    // Tapping Start after the fix expires clears stale .ready state immediately.
    tracker.processLocationUpdates([makeTestLocation(timestamp: clock.current)])
    let staleTask = try XCTUnwrap(tracker.readinessTask)
    clock.advance(by: 6)
    tracker.start()
    XCTAssertEqual(tracker.state, .idle)
    XCTAssertEqual(tracker.gpsStatus, .finding)
    XCTAssertNil(tracker.readinessTask)
    await staleTask.value
    XCTAssertTrue(staleTask.isCancelled)
  }
}
