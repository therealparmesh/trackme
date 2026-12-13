import CoreLocation
import XCTest

@testable import trackme

@MainActor
final class GPSLifecycleAndReadinessTests: XCTestCase {
  func testPermissionPromptAndAuthorizationTransitions() {
    let manager = SignalTestLocationManager()
    let tracker = LocationTracker(
      manager: manager, activeDraftStore: InMemoryActiveWorkoutDraftStore())
    tracker.prepareForWorkout()
    XCTAssertEqual(manager.authorizationRequests, 0)

    tracker.start()
    tracker.start()
    XCTAssertEqual(manager.authorizationRequests, 1)
    XCTAssertTrue(tracker.isRequestingAuthorization)

    tracker.updateAuthorization(.denied, precise: false)
    XCTAssertTrue(tracker.requiresLocationSettings)
    XCTAssertFalse(tracker.isRequestingAuthorization)
    XCTAssertEqual(manager.startUpdatingLocationCalls, 0)

    tracker.updateAuthorization(.authorizedWhenInUse, precise: true)
    XCTAssertEqual(manager.startUpdatingLocationCalls, 1)
    XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
    XCTAssertEqual(tracker.gpsStatus, .finding)
    XCTAssertNil(tracker.errorMessage)

    // Reduced accuracy requires settings and does not start updates.
    let approxManager = SignalTestLocationManager()
    approxManager.authorizationStatus = .authorizedWhenInUse
    approxManager.accuracyAuthorization = .reducedAccuracy
    let approx = LocationTracker(
      manager: approxManager, activeDraftStore: InMemoryActiveWorkoutDraftStore())
    approx.prepareForWorkout()
    XCTAssertTrue(approx.requiresLocationSettings)
    XCTAssertEqual(approx.errorMessage, LocationTracker.preciseLocationMessage)
    XCTAssertEqual(approxManager.startUpdatingLocationCalls, 0)
  }

  func testReadinessFreshnessFutureToleranceAndTimeoutBoundaries() {
    let base = Date(timeIntervalSince1970: 1_000)
    let fix = makeTestLocation(timestamp: base)
    let deadline = base.addingTimeInterval(5)
    XCTAssertEqual(GPSPointFilter.readyExpiration(for: fix), deadline)
    XCTAssertTrue(GPSPointFilter.isReadyFix(fix, now: deadline.addingTimeInterval(-0.001)))
    XCTAssertFalse(GPSPointFilter.isReadyFix(fix, now: deadline))

    for offset in [5.0, 5.001] {
      let future = makeTestLocation(timestamp: base.addingTimeInterval(offset))
      XCTAssertEqual(GPSPointFilter.isReadyFix(future, now: base), offset <= 5)
      XCTAssertEqual(GPSPointFilter.isValid(future, now: base), offset <= 5)
    }

    let clock = TestClock(base)
    let tracker = makeTracker(clock: clock)
    tracker.processLocationUpdates([makeTestLocation(timestamp: base)], receivedAt: base)
    tracker.start()
    tracker.refreshSignalTimeout(now: base.addingTimeInterval(20))
    XCTAssertEqual(tracker.gpsStatus, .ready)
    tracker.refreshSignalTimeout(now: base.addingTimeInterval(20.001))
    XCTAssertEqual(tracker.gpsStatus, .lost)
    tracker.discard()
  }

  func testIdleReadinessNewestFixStaleFixAndClockRollbackRecovery() {
    let clock = TestClock(Date(timeIntervalSince1970: 5_000))
    let tracker = makeTracker(clock: clock)
    defer { tracker.readinessTask?.cancel() }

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
      defer { tracker.readinessTask?.cancel() }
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
    defer { tracker.readinessTask?.cancel() }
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
    defer { lossTracker.readinessTask?.cancel() }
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
    defer { tracker.readinessTask?.cancel() }

    // Start with a fresh fix; duplicate timestamp at start adds no distance.
    tracker.processLocationUpdates([makeTestLocation(latitude: 41, timestamp: clock.current)])
    tracker.start()
    tracker.processLocationUpdates([makeTestLocation(latitude: 41.000_07, timestamp: clock.current)]
    )
    XCTAssertEqual(tracker.distance, 0)

    // Move 15 m (< 20 m threshold): finish refuses to save.
    clock.advance(by: 10)
    tracker.processLocationUpdates([
      makeTestLocation(latitude: 41 + 15.0 / 111_111, timestamp: clock.current)
    ])
    XCTAssertNil(tracker.finish { _ in XCTFail("Short workout should not save") })
    XCTAssertEqual(tracker.state, .tracking)

    // Pause, verify zero-duration resume appends no empty pause, then pause 15 s and resume.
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

    // Fixes captured during pause are ignored; first fix after resume starts a new segment.
    let duringPause = makeTestLocation(
      latitude: 41.005, timestamp: clock.current.addingTimeInterval(-1))
    clock.advance(by: 1)
    let afterResume = makeTestLocation(latitude: 41.01, timestamp: clock.current)
    tracker.processLocationUpdates([duringPause, afterResume])
    XCTAssertEqual(tracker.route.routeSegments.count, 2)
    XCTAssertEqual(tracker.route.last?.latitude, 41.01)

    // Cross 20 m and finish.
    clock.advance(by: 10)
    tracker.processLocationUpdates([makeTestLocation(latitude: 41.010_2, timestamp: clock.current)])
    let snapshot = try XCTUnwrap(tracker.finish { _ in })
    XCTAssertEqual(snapshot.duration, 26, accuracy: 0.001)
    XCTAssertEqual(tracker.state, .idle)
    XCTAssertTrue(tracker.isReadyToStart)

    // Older callback arriving after finish cannot downgrade readiness.
    tracker.processLocationUpdates([
      makeTestLocation(accuracy: 80, timestamp: clock.current.addingTimeInterval(-1))
    ])
    XCTAssertTrue(tracker.isReadyToStart)
    XCTAssertEqual(tracker.mapFocusLocation?.timestamp, clock.current)
  }

  private func makeTracker(
    store: InMemoryActiveWorkoutDraftStore = InMemoryActiveWorkoutDraftStore(),
    clock: TestClock? = nil
  ) -> LocationTracker {
    let manager = SignalTestLocationManager()
    manager.authorizationStatus = .authorizedWhenInUse
    return LocationTracker(
      manager: manager, activeDraftStore: store, now: clock?.now ?? { .now })
  }
}

extension GPSLifecycleAndReadinessTests {
  func testResumeWithoutPermissionAndOffscreenBackgroundRecording() throws {
    let clock = TestClock(Date(timeIntervalSince1970: 5_000))
    for status in [CLAuthorizationStatus.denied, .restricted, .notDetermined] {
      let manager = SignalTestLocationManager()
      manager.authorizationStatus = .authorizedWhenInUse
      let store = InMemoryActiveWorkoutDraftStore()
      let tracker = LocationTracker(manager: manager, activeDraftStore: store, now: clock.now)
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

    // Offscreen idle does not stop background recording, and prepareForWorkout preserves active state.
    let manager = SignalTestLocationManager()
    manager.authorizationStatus = .authorizedWhenInUse
    let tracker = LocationTracker(
      manager: manager, activeDraftStore: InMemoryActiveWorkoutDraftStore(), now: clock.now)
    tracker.setIdleUpdates(false)
    tracker.prepareForWorkout()
    XCTAssertEqual(manager.startUpdatingLocationCalls, 0)
    tracker.setIdleUpdates(true)
    tracker.processLocationUpdates([makeTestLocation(timestamp: clock.current)])
    tracker.start()
    tracker.setIdleUpdates(false)
    tracker.prepareForWorkout()
    XCTAssertTrue(manager.allowsBackgroundLocationUpdates)
    XCTAssertEqual(tracker.state, .tracking)
    tracker.discard()
    XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
  }

  func testFinishAndDiscardReadinessResetBehavior() async throws {
    let now = Date.now
    let manager = SignalTestLocationManager()
    manager.authorizationStatus = .authorizedWhenInUse
    let tracker = LocationTracker(
      manager: manager, activeDraftStore: InMemoryActiveWorkoutDraftStore())
    defer { tracker.readinessTask?.cancel() }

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
}
