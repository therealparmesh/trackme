import CoreLocation
import XCTest

@testable import trackme

@MainActor
final class WorkoutRecoveryTests: XCTestCase {
  private let start = Date(timeIntervalSince1970: 1_000)

  private func startWorkout(store: ActiveWorkoutDraftStoring, clock: TestClock) -> LocationTracker {
    let tracker = makeTracker(store: store, clock: clock)
    tracker.processLocationUpdates([makeTestLocation(timestamp: clock.current)])
    tracker.start()
    return tracker
  }

  func testRestoringAfterStandingStillKeepsTheLatestSpeedReference() {
    let clock = TestClock(start)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = FileActiveWorkoutDraftStore(fileURL: url)
    defer { try? store.clear() }
    let tracker = startWorkout(store: store, clock: clock)
    for _ in 1...4 {
      clock.advance(by: 10)
      tracker.processLocationUpdates([makeTestLocation(accuracy: 35, timestamp: clock.current)])
    }

    let restored = makeTracker(store: store, clock: clock)
    XCTAssertTrue(restored.restoreActiveWorkoutIfAvailable())
    clock.advance(by: 0.2)
    restored.processLocationUpdates([
      makeTestLocation(latitude: 41.000_3, timestamp: clock.current)
    ])
    XCTAssertEqual(restored.distance, 0)
    clock.advance(by: 6)
    restored.processLocationUpdates([
      makeTestLocation(latitude: 41.000_08, timestamp: clock.current)
    ])
    XCTAssertEqual(restored.distance, 8.88, accuracy: 0.1)
    XCTAssertEqual(restored.route.routeSegments.count, 1)
  }

  func testClockRollbackWhileTrackingPausesInsteadOfSilentlyIgnoringNewFixes() throws {
    let clock = TestClock(start)
    let store = InMemoryActiveWorkoutDraftStore()
    let tracker = startWorkout(store: store, clock: clock)
    clock.advance(by: 15)
    tracker.processLocationUpdates([makeTestLocation(latitude: 41.000_3, timestamp: clock.current)])
    clock.advance(by: -5)
    tracker.refreshTracking(at: clock.current)
    XCTAssertEqual(tracker.state, .tracking)
    clock.advance(by: -1)
    tracker.processLocationUpdates([makeTestLocation(latitude: 41.000_4, timestamp: clock.current)])

    XCTAssertEqual(tracker.state, .paused)
    XCTAssertFalse(tracker.manager.allowsBackgroundLocationUpdates)
    XCTAssertEqual(store.draft?.pausedAt, start.addingTimeInterval(15))
    let snapshot = try XCTUnwrap(tracker.finish { _ in })
    XCTAssertEqual(snapshot.duration, 15)
    XCTAssertEqual(snapshot.distance, 33.3, accuracy: 0.1)
  }

  func testCheckpointRestoresBackgroundTrackingAndBreaksAfterSignalLoss() {
    let clock = TestClock(start)
    let store = InMemoryActiveWorkoutDraftStore()
    let tracker = startWorkout(store: store, clock: clock)
    clock.advance(by: 14)
    tracker.processLocationUpdates([makeTestLocation(latitude: 41.000_2, timestamp: clock.current)])

    clock.advance(by: 10)
    let restored = makeTracker(store: store, clock: clock)
    XCTAssertTrue(restored.restoreActiveWorkoutIfAvailable())
    XCTAssertEqual(restored.state, .tracking)
    XCTAssertEqual(restored.elapsed, 24, accuracy: 0.001)
    XCTAssertEqual(restored.route.count, 2)
    XCTAssertEqual(restored.distance, 22.21, accuracy: 0.1)
    XCTAssertEqual(restored.gpsStatus, .ready)
    XCTAssertTrue(restored.manager.allowsBackgroundLocationUpdates)

    clock.advance(by: 50)
    restored.processLocationUpdates([makeTestLocation(latitude: 41.01, timestamp: clock.current)])
    XCTAssertEqual(restored.distance, 22.21, accuracy: 0.1)
    XCTAssertEqual(restored.route.routeSegments.count, 2)
  }

  func testRecoveryRespectsExistingPauseAndLostPermission() {
    let cases: [(ActiveWorkoutDraft.State, CLAuthorizationStatus)] = [
      (.tracking, .denied), (.paused, .denied), (.paused, .authorizedWhenInUse)
    ]
    for (draftState, status) in cases {
      let clock = TestClock(start)
      let store = InMemoryActiveWorkoutDraftStore()
      let original = startWorkout(store: store, clock: clock)
      clock.advance(by: 15)
      original.processLocationUpdates([
        makeTestLocation(latitude: 41.000_3, timestamp: clock.current)
      ])
      if draftState == .paused { original.pause() }

      clock.advance(by: 10)
      let tracker = LocationTracker(
        manager: SignalTestLocationManager(), activeDraftStore: store, now: clock.now)
      tracker.updateAuthorization(status, precise: true)
      XCTAssertTrue(tracker.restoreActiveWorkoutIfAvailable())
      XCTAssertEqual(tracker.state, .paused)
      XCTAssertEqual(tracker.elapsed, 15)
      XCTAssertEqual(tracker.mapFocusLocation?.coordinate.latitude, 41.000_3)
      XCTAssertFalse(tracker.manager.allowsBackgroundLocationUpdates)
    }
  }

  func testStaleRecoveryStopsAtCheckpointAndSkipsAlreadySavedWorkout() throws {
    let clock = TestClock(start)
    let store = InMemoryActiveWorkoutDraftStore()
    let original = startWorkout(store: store, clock: clock)
    clock.advance(by: 15)
    original.processLocationUpdates([
      makeTestLocation(latitude: 41.000_3, timestamp: clock.current)
    ])

    clock.advance(by: 86_400)
    let tracker = makeTracker(store: store, clock: clock)
    XCTAssertTrue(tracker.restoreActiveWorkoutIfAvailable())
    XCTAssertEqual(tracker.state, .paused)
    XCTAssertEqual(tracker.elapsed, 15)
    store.failClear = true
    let snapshot = try XCTUnwrap(tracker.finish { _ in })
    XCTAssertEqual(snapshot.id, original.sessionID)
    XCTAssertEqual(tracker.state, .idle)
    XCTAssertNotNil(tracker.storageWarning)
    XCTAssertEqual(store.draft?.sessionID, snapshot.id)

    store.failClear = false
    XCTAssertFalse(tracker.restoreActiveWorkoutIfAvailable { $0 == snapshot.id })
    XCTAssertNil(store.draft)
    XCTAssertNil(tracker.storageWarning)
  }

  func testPoorFixBeforeRecoveryDoesNotExtendSignalTimeout() {
    let clock = TestClock(start)
    let store = InMemoryActiveWorkoutDraftStore()
    let tracker = startWorkout(store: store, clock: clock)
    clock.advance(by: 10)
    tracker.processLocationUpdates([makeTestLocation(accuracy: 100, timestamp: clock.current)])

    clock.advance(by: 1)
    let resumed = makeTracker(store: store, clock: clock)
    XCTAssertTrue(resumed.restoreActiveWorkoutIfAvailable())
    XCTAssertEqual(resumed.gpsStatus, .weak)
    resumed.refreshTracking(at: start.addingTimeInterval(21))
    XCTAssertEqual(resumed.gpsStatus, .lost)
  }

  func testLegacyDraftWithoutUsableFixTimeDoesNotBridgeStaleSegment() {
    let legacyStore = InMemoryActiveWorkoutDraftStore()
    let point = RoutePoint(
      location: makeTestLocation(latitude: 41, timestamp: start.addingTimeInterval(1)),
      startsNewSegment: true)
    legacyStore.draft = ActiveWorkoutDraft(
      state: .tracking, activity: .walk, startDate: start, pausedAt: nil, pausedDuration: 0,
      pauses: [], startsNewSegment: false, elapsed: 60, distance: 20, route: [point],
      lastReadyLocation: point, lastRawLocationUpdateAt: start.addingTimeInterval(60))
    let legacyTracker = makeTracker(
      store: legacyStore, clock: TestClock(start.addingTimeInterval(65)))
    XCTAssertTrue(legacyTracker.restoreActiveWorkoutIfAvailable())
    legacyTracker.processLocationUpdates(
      [makeTestLocation(latitude: 41.002, timestamp: start.addingTimeInterval(66))],
      receivedAt: start.addingTimeInterval(66))
    XCTAssertEqual(legacyTracker.distance, 20)
    XCTAssertEqual(legacyTracker.route.routeSegments.count, 2)
  }

  func testClockRollbackPreservesRecordedIntervalAndPreventsBackwardResume() throws {
    let clock = TestClock(start)
    let store = InMemoryActiveWorkoutDraftStore()
    let tracker = startWorkout(store: store, clock: clock)
    for step in 1...3 {
      clock.advance(by: 15)
      tracker.processLocationUpdates([
        makeTestLocation(latitude: 41 + Double(step) * 0.000_3, timestamp: clock.current)
      ])
    }
    clock.advance(by: 5)
    tracker.refreshTracking(at: clock.current)

    clock.advance(by: -3_600)
    tracker.saveActiveDraft()

    let restored = makeTracker(store: store, clock: clock)
    XCTAssertTrue(restored.restoreActiveWorkoutIfAvailable())
    XCTAssertEqual(restored.state, .paused)
    XCTAssertEqual(restored.elapsed, 50)
    restored.resume()
    XCTAssertEqual(restored.state, .paused)
    let workout = try XCTUnwrap(restored.finish { _ in })
    XCTAssertEqual(workout.duration, 50)
    XCTAssertEqual(workout.endDate, start.addingTimeInterval(50))
    tracker.discard()
  }

  func testCorruptOrInvalidDraftBlocksStartWithoutOverwritingFile() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let fileStore = FileActiveWorkoutDraftStore(fileURL: url)
    let corrupt = Data("broken".utf8)
    try corrupt.write(to: url)
    defer { try? fileStore.clear() }

    let tracker = makeTracker(store: fileStore)
    XCTAssertFalse(tracker.restoreActiveWorkoutIfAvailable())
    XCTAssertTrue(tracker.recoveryBlocked)
    tracker.processLocationUpdates([makeTestLocation(timestamp: .now)], receivedAt: .now)
    tracker.start()
    XCTAssertEqual(tracker.state, .idle)
    XCTAssertEqual(try Data(contentsOf: url), corrupt)

    // Paused draft missing pausedAt is rejected as invalid.
    let memoryStore = InMemoryActiveWorkoutDraftStore()
    memoryStore.draft = ActiveWorkoutDraft(
      state: .paused, activity: .walk, startDate: start, pausedAt: nil, pausedDuration: 0,
      pauses: [], startsNewSegment: true, elapsed: 60, distance: 50, route: [],
      lastReadyLocation: nil, lastRawLocationUpdateAt: nil)
    let invalid = makeTracker(store: memoryStore)
    XCTAssertFalse(invalid.restoreActiveWorkoutIfAvailable())
    XCTAssertTrue(invalid.recoveryBlocked)
  }

  func testSaveFailureKeepsWorkoutPausedForRetry() {
    let clock = TestClock(start)
    let store = InMemoryActiveWorkoutDraftStore()
    let tracker = startWorkout(store: store, clock: clock)
    clock.advance(by: 20)
    tracker.processLocationUpdates([makeTestLocation(latitude: 41.001, timestamp: clock.current)])
    tracker.pause()
    XCTAssertThrowsError(try tracker.finish { _ in throw CocoaError(.fileWriteOutOfSpace) })
    XCTAssertEqual(tracker.state, .paused)
    XCTAssertNotNil(store.draft)
    XCTAssertNotNil(tracker.finish { _ in })
    XCTAssertNil(store.draft)
  }

  func testDiscardFailurePreservesDraftAndStopsBackgroundUpdates() {
    let store = InMemoryActiveWorkoutDraftStore()
    let tracker = startWorkout(store: store, clock: TestClock())
    store.failClear = true
    tracker.discard()
    XCTAssertEqual(tracker.state, .paused)
    XCTAssertNotNil(tracker.storageWarning)
    XCTAssertFalse(tracker.manager.allowsBackgroundLocationUpdates)
    store.failClear = false
    tracker.discard()
    XCTAssertEqual(tracker.state, .idle)
    XCTAssertNil(store.draft)
    XCTAssertNil(tracker.storageWarning)
  }

  func testPermissionLossPausesEvenWhenDraftWriteFails() {
    let store = InMemoryActiveWorkoutDraftStore()
    let tracker = startWorkout(store: store, clock: TestClock())
    store.failSave = true
    tracker.updateAuthorization(.authorizedWhenInUse, precise: false)
    XCTAssertEqual(tracker.state, .paused)
    XCTAssertFalse(tracker.manager.allowsBackgroundLocationUpdates)
    XCTAssertNotNil(tracker.storageWarning)
    store.failSave = false
    tracker.saveActiveDraft()
    XCTAssertNil(tracker.storageWarning)
  }

  func testQueuedCheckpointCannotResurrectClearedFile() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let fileStore = FileActiveWorkoutDraftStore(fileURL: url)
    let draft = ActiveWorkoutDraft(
      state: .tracking, activity: .walk, startDate: start, pausedAt: nil, pausedDuration: 0,
      pauses: [], startsNewSegment: true, elapsed: 10, distance: 20, route: [],
      lastReadyLocation: nil, lastRawLocationUpdateAt: start)
    fileStore.checkpoint(draft) { _ in }
    try fileStore.clear()
    XCTAssertNil(try fileStore.load())
  }
}
