import CoreLocation
import XCTest

@testable import trackme

@MainActor
final class GPSReadinessTimingTests: XCTestCase {
  func testReadinessExpiresAtMeasurementDeadline() {
    let timestamp = Date(timeIntervalSince1970: 1_000)
    let fix = location(at: timestamp)
    let deadline = timestamp.addingTimeInterval(5)

    XCTAssertEqual(GPSPointFilter.readyFixExpiration(for: fix), deadline)
    XCTAssertTrue(GPSPointFilter.isReadyFix(fix, now: deadline.addingTimeInterval(-0.001)))
    XCTAssertFalse(GPSPointFilter.isReadyFix(fix, now: deadline))
    XCTAssertFalse(GPSPointFilter.isReadyFix(fix, now: deadline.addingTimeInterval(0.001)))
  }

  func testFutureTimestampToleranceMatchesForReadinessAndTracking() {
    let now = Date(timeIntervalSince1970: 1_000)
    for offset in [5.0, 5.001] {
      let fix = location(at: now.addingTimeInterval(offset))
      let expected = offset <= 5
      XCTAssertEqual(GPSPointFilter.isReadyFix(fix, now: now), expected)
      XCTAssertEqual(GPSPointFilter.isValidSample(fix, since: now, now: now), expected)
    }
    let futureFix = location(at: now.addingTimeInterval(5))
    XCTAssertEqual(GPSPointFilter.readyFixExpiration(for: futureFix), now.addingTimeInterval(10))
  }

  func testSignalStaysLiveThroughTwentySeconds() {
    let tracker = makeTracker()
    let start = Date(timeIntervalSince1970: 1_000)
    tracker.state = .tracking
    tracker.startDate = start
    tracker.processLocationUpdates([location(at: start)], receivedAt: start.addingTimeInterval(20))
    XCTAssertEqual(tracker.gpsStatus, .ready)
    tracker.refreshSignalTimeout(now: start.addingTimeInterval(20.001))
    XCTAssertEqual(tracker.gpsStatus, .lost)
  }

  func testReplacementFixCancelsOldExpiry() async throws {
    let tracker = makeTracker()
    defer { tracker.readinessTask?.cancel() }
    let now = Date.now
    tracker.processLocationUpdates([location(at: now.addingTimeInterval(-4))], receivedAt: now)
    let oldTask = try XCTUnwrap(tracker.readinessTask)
    let replacement = location(at: now)
    tracker.processLocationUpdates([replacement], receivedAt: now)
    await oldTask.value

    XCTAssertTrue(oldTask.isCancelled)
    XCTAssertEqual(tracker.lastReadyLocation?.timestamp, replacement.timestamp)
    XCTAssertEqual(tracker.gpsStatus, .ready)
    XCTAssertTrue(tracker.isReadyToStart)
  }

  func testExpiryDoesNotOverwriteSignalLoss() async throws {
    let tracker = makeTracker()
    defer { tracker.readinessTask?.cancel() }
    let now = Date.now
    tracker.processLocationUpdates([location(at: now.addingTimeInterval(-4))], receivedAt: now)
    let expiryTask = try XCTUnwrap(tracker.readinessTask)
    tracker.locationManager(CLLocationManager(), didFailWithError: CLError(.network))
    XCTAssertEqual(tracker.gpsStatus, .lost)
    await expiryTask.value
    XCTAssertEqual(tracker.gpsStatus, .lost)
    XCTAssertFalse(tracker.isReadyToStart)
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

extension GPSReadinessTimingTests {
  func testNewestIdleFixWinsAcrossBatches() {
    let tracker = makeTracker()
    let now = Date.now
    let previous = location(at: now.addingTimeInterval(-1))
    tracker.processLocationUpdates([location(at: now.addingTimeInterval(-2))], receivedAt: now)
    XCTAssertTrue(tracker.isReadyToStart)
    tracker.processLocationUpdates([previous, location(at: now, accuracy: 100)], receivedAt: now)
    XCTAssertNil(tracker.mapFocusLocation)
    XCTAssertEqual(tracker.gpsStatus, .weak)
    tracker.processLocationUpdates([previous], receivedAt: now)
    XCTAssertFalse(tracker.isReadyToStart)
  }

  func testFinishingDoesNotLetAnOlderCallbackReplaceTheCurrentFix() {
    let tracker = makeTracker()
    let now = Date.now
    tracker.processLocationUpdates([location(at: now)], receivedAt: now)
    tracker.start()
    tracker.distance = 30
    tracker.pause()
    XCTAssertNotNil(tracker.finish { _ in })
    tracker.processLocationUpdates(
      [location(at: now.addingTimeInterval(-1), accuracy: 80)], receivedAt: now)
    XCTAssertTrue(tracker.isReadyToStart)
    XCTAssertEqual(tracker.mapFocusLocation?.timestamp, now)
  }

  func testTenSecondOldFixCannotEnableStart() {
    let tracker = makeTracker()
    let now = Date.now
    tracker.processLocationUpdates([location(at: now.addingTimeInterval(-10))], receivedAt: now)
    tracker.start()
    XCTAssertEqual(tracker.state, .idle)
  }

  func testOffscreenIdleDoesNotStopBackgroundRecording() throws {
    let tracker = makeTracker()
    let manager = try XCTUnwrap(tracker.manager as? SignalTestLocationManager)
    tracker.setIdleUpdates(false)
    tracker.prepareForWorkout()
    XCTAssertEqual(manager.startUpdatingLocationCalls, 0)
    tracker.setIdleUpdates(true)
    tracker.processLocationUpdates([location(at: .now)], receivedAt: .now)
    tracker.start()
    tracker.setIdleUpdates(false)
    XCTAssertTrue(manager.allowsBackgroundLocationUpdates)
    tracker.pause()
    tracker.resume()
    XCTAssertEqual(tracker.gpsStatus, .finding)
    tracker.discard()
    XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
    XCTAssertEqual(manager.startUpdatingLocationCalls, 3)
  }
}
