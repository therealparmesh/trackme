import CoreLocation
import XCTest

@testable import trackme

@MainActor
final class WorkoutRecoveryTests: XCTestCase {
  private let start = Date(timeIntervalSince1970: 1_000)

  func testActiveDraftPersistsProgressAndRestoresBackgroundTracking() throws {
    let clock = TestClock(start)
    let store = InMemoryActiveWorkoutDraftStore()
    let manager = SignalTestLocationManager()
    manager.authorizationStatus = .authorizedWhenInUse
    let tracker = LocationTracker(manager: manager, activeDraftStore: store, now: clock.now)
    tracker.processLocationUpdates([makeTestLocation(latitude: 41, timestamp: clock.current)])
    tracker.start()
    clock.advance(by: 14)
    tracker.processLocationUpdates([makeTestLocation(latitude: 41.000_2, timestamp: clock.current)])
    tracker.saveActiveDraft()

    let saved = try XCTUnwrap(store.draft)
    XCTAssertEqual(saved.route.count, 2)
    XCTAssertEqual(saved.distance, 22.21, accuracy: 0.1)

    // Restore 10 s later: resumes tracking automatically and preserves signal gap rules.
    clock.advance(by: 10)
    let restoredManager = SignalTestLocationManager()
    restoredManager.authorizationStatus = .authorizedWhenInUse
    let restored = LocationTracker(
      manager: restoredManager, activeDraftStore: store, now: clock.now)
    defer { restored.discard() }

    XCTAssertTrue(restored.restoreActiveWorkoutIfAvailable())
    XCTAssertEqual(restored.state, .tracking)
    XCTAssertEqual(restored.elapsed, 24, accuracy: 0.001)
    XCTAssertEqual(restored.distance, 22.21, accuracy: 0.1)
    XCTAssertEqual(restored.gpsStatus, .ready)
    XCTAssertTrue(restoredManager.allowsBackgroundLocationUpdates)

    // Fix arriving 50 s later breaks into a new segment without adding gap distance.
    clock.advance(by: 50)
    restored.processLocationUpdates([makeTestLocation(latitude: 41.01, timestamp: clock.current)])
    XCTAssertEqual(restored.distance, 22.21, accuracy: 0.1)
    XCTAssertEqual(restored.route.routeSegments.count, 2)
  }

  func testRestoringPausedUnauthorizedOrStaleDraftPausesAtCheckpointAndDeduplicates() throws {
    let now = start.addingTimeInterval(60)
    let point = RoutePoint(
      location: makeTestLocation(timestamp: now.addingTimeInterval(-10)), startsNewSegment: true)
    let cases: [(ActiveWorkoutDraft.State, CLAuthorizationStatus)] = [
      (.tracking, .denied), (.paused, .denied), (.paused, .authorizedWhenInUse)
    ]
    for (draftState, status) in cases {
      let manager = SignalTestLocationManager()
      manager.authorizationStatus = status
      let store = InMemoryActiveWorkoutDraftStore()
      let pausedAt = draftState == .paused ? now.addingTimeInterval(-20) : nil
      store.draft = ActiveWorkoutDraft(
        state: draftState, activity: .walk, startDate: start, pausedAt: pausedAt,
        pausedDuration: 0, pauses: [], startsNewSegment: false, elapsed: 40, distance: 25,
        route: [point], lastReadyLocation: point, lastRawLocationUpdateAt: point.timestamp)
      let tracker = LocationTracker(manager: manager, activeDraftStore: store, now: { now })
      defer { tracker.discard() }
      XCTAssertTrue(tracker.restoreActiveWorkoutIfAvailable())
      XCTAssertEqual(tracker.state, .paused)
      XCTAssertEqual(tracker.elapsed, draftState == .paused ? 40 : 50, accuracy: 0.001)
      XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
    }

    // Stale tracking draft (next day) recovers paused at checkpoint and deduplicates if already saved.
    let store = InMemoryActiveWorkoutDraftStore()
    let manager = SignalTestLocationManager()
    manager.authorizationStatus = .authorizedWhenInUse
    let sessionID = UUID()
    let checkpoint = start.addingTimeInterval(60)
    let draft = ActiveWorkoutDraft(
      state: .tracking, activity: .run, startDate: start, pausedAt: nil, pausedDuration: 0,
      pauses: [], startsNewSegment: true, elapsed: 60, distance: 35, route: [],
      lastReadyLocation: nil, lastRawLocationUpdateAt: nil,
      sessionID: sessionID, checkpointDate: checkpoint)
    store.draft = draft
    let tracker = LocationTracker(
      manager: manager, activeDraftStore: store, now: { checkpoint.addingTimeInterval(86_400) })
    XCTAssertTrue(tracker.restoreActiveWorkoutIfAvailable())
    XCTAssertEqual(tracker.state, .paused)
    XCTAssertEqual(tracker.elapsed, 60, accuracy: 0.001)
    let snapshot = try XCTUnwrap(tracker.finish { _ in })
    XCTAssertEqual(snapshot.id, sessionID)

    store.draft = draft
    XCTAssertFalse(tracker.restoreActiveWorkoutIfAvailable { $0 == sessionID })
    XCTAssertNil(store.draft)
  }

  func testUsableSignalTimestampAndLegacyDraftCompatibility() throws {
    let store = InMemoryActiveWorkoutDraftStore()
    let tracker = LocationTracker(
      manager: SignalTestLocationManager(), activeDraftStore: store, now: { self.start })
    tracker.state = .tracking
    tracker.startDate = start
    tracker.processLocationUpdates(
      [
        makeTestLocation(latitude: 41, timestamp: start.addingTimeInterval(1)),
        makeTestLocation(latitude: 41, accuracy: 100, timestamp: start.addingTimeInterval(10))
      ], receivedAt: start.addingTimeInterval(10))
    tracker.saveActiveDraft()

    let encoded = try JSONEncoder().encode(try XCTUnwrap(store.draft))
    var decoded = try JSONDecoder().decode(ActiveWorkoutDraft.self, from: encoded)
    decoded.checkpointDate = start.addingTimeInterval(10)
    store.draft = decoded

    let manager = SignalTestLocationManager()
    manager.authorizationStatus = .authorizedWhenInUse
    let resumed = LocationTracker(
      manager: manager, activeDraftStore: store, now: { self.start.addingTimeInterval(11) })
    defer { resumed.discard() }
    XCTAssertTrue(resumed.restoreActiveWorkoutIfAvailable())
    XCTAssertEqual(resumed.gpsStatus, .weak)
    resumed.refreshSignalTimeout(now: start.addingTimeInterval(22))
    XCTAssertEqual(resumed.gpsStatus, .lost)

    // Legacy draft without lastUsableLocationUpdateAt starts a new segment when stale.
    let legacyStore = InMemoryActiveWorkoutDraftStore()
    let point = RoutePoint(
      location: makeTestLocation(latitude: 41, timestamp: start.addingTimeInterval(1)),
      startsNewSegment: true)
    legacyStore.draft = ActiveWorkoutDraft(
      state: .tracking, activity: .walk, startDate: start, pausedAt: nil, pausedDuration: 0,
      pauses: [], startsNewSegment: false, elapsed: 60, distance: 20, route: [point],
      lastReadyLocation: point, lastRawLocationUpdateAt: start.addingTimeInterval(60))
    let legacyTracker = LocationTracker(
      manager: manager, activeDraftStore: legacyStore, now: { self.start.addingTimeInterval(65) })
    defer { legacyTracker.discard() }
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
    let manager = SignalTestLocationManager()
    manager.authorizationStatus = .authorizedWhenInUse
    let tracker = LocationTracker(manager: manager, activeDraftStore: store, now: clock.now)

    tracker.processLocationUpdates([makeTestLocation(latitude: 41, timestamp: clock.current)])
    tracker.start()
    for step in 1...3 {
      clock.advance(by: 15)
      tracker.processLocationUpdates([
        makeTestLocation(latitude: 41 + Double(step) * 0.000_3, timestamp: clock.current)
      ])
    }
    tracker.updateElapsed(at: clock.current)

    // Wall clock rolls back 1 hour while recording.
    clock.advance(by: -3_600)
    tracker.saveActiveDraft()
    try XCTUnwrap(store.draft).validate()

    let restored = LocationTracker(manager: manager, activeDraftStore: store, now: clock.now)
    XCTAssertTrue(restored.restoreActiveWorkoutIfAvailable())
    XCTAssertEqual(restored.state, .paused)
    XCTAssertEqual(restored.elapsed, 45)
    restored.resume()
    XCTAssertEqual(restored.state, .paused)
    let workout = try XCTUnwrap(restored.finish { _ in })
    XCTAssertEqual(workout.duration, 45)
    XCTAssertEqual(workout.endDate, start.addingTimeInterval(45))
    tracker.discard()
  }

  func testCorruptOrInvalidDraftBlocksStartWithoutOverwritingFile() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let fileStore = FileActiveWorkoutDraftStore(fileURL: url)
    let corrupt = Data("broken".utf8)
    try corrupt.write(to: url)
    defer { try? fileStore.clear() }

    let manager = SignalTestLocationManager()
    manager.authorizationStatus = .authorizedWhenInUse
    let tracker = LocationTracker(manager: manager, activeDraftStore: fileStore)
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
    let invalid = LocationTracker(manager: manager, activeDraftStore: memoryStore)
    XCTAssertFalse(invalid.restoreActiveWorkoutIfAvailable())
    XCTAssertTrue(invalid.recoveryBlocked)
  }

  func testFailedSaveFailedDiscardPermissionLossAndFileClearOrdering() throws {
    let clock = TestClock(start)
    let store = InMemoryActiveWorkoutDraftStore()
    let manager = SignalTestLocationManager()
    manager.authorizationStatus = .authorizedWhenInUse
    let tracker = LocationTracker(manager: manager, activeDraftStore: store, now: clock.now)

    // Failed save keeps paused workout and draft for retry.
    tracker.processLocationUpdates([makeTestLocation(latitude: 41, timestamp: clock.current)])
    tracker.start()
    clock.advance(by: 20)
    tracker.processLocationUpdates([makeTestLocation(latitude: 41.001, timestamp: clock.current)])
    tracker.pause()
    XCTAssertThrowsError(try tracker.finish { _ in throw CocoaError(.fileWriteOutOfSpace) })
    XCTAssertEqual(tracker.state, .paused)
    XCTAssertNotNil(store.draft)
    XCTAssertNotNil(tracker.finish { _ in })
    XCTAssertNil(store.draft)

    // Failed discard pauses workout and preserves draft until retry succeeds.
    clock.advance(by: 1)
    tracker.processLocationUpdates([makeTestLocation(latitude: 41, timestamp: clock.current)])
    tracker.start()
    store.failClear = true
    tracker.discard()
    XCTAssertEqual(tracker.state, .paused)
    XCTAssertNotNil(tracker.storageWarning)
    XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
    store.failClear = false
    tracker.discard()
    XCTAssertEqual(tracker.state, .idle)
    XCTAssertNil(store.draft)
    XCTAssertNil(tracker.storageWarning)

    // Permission loss pauses, stops background updates, and survives transient save failure.
    clock.advance(by: 1)
    tracker.processLocationUpdates([makeTestLocation(latitude: 41, timestamp: clock.current)])
    tracker.start()
    store.failSave = true
    tracker.updateAuthorization(.authorizedWhenInUse, precise: false)
    XCTAssertEqual(tracker.state, .paused)
    XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
    XCTAssertNotNil(tracker.storageWarning)
    store.failSave = false
    tracker.saveActiveDraft()
    XCTAssertNil(tracker.storageWarning)
    tracker.discard()

    // Queued async checkpoint cannot resurrect a cleared file store.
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
