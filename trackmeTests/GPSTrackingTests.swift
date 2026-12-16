import CoreLocation
import XCTest

@testable import trackme

@MainActor
final class GPSTrackingTests: XCTestCase {
  private let start = Date(timeIntervalSince1970: 1_000)

  func testAccuracyGatesSeparateReadinessFromRecording() {
    let invalid = CLLocation(
      coordinate: CLLocationCoordinate2D(latitude: 100, longitude: -87),
      altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: start)
    XCTAssertFalse(GPSPointFilter.isReadyFix(invalid, now: start))
    XCTAssertFalse(GPSPointFilter.hasTrackingAccuracy(invalid))

    let readyBorder = makeTestLocation(accuracy: 25, timestamp: start)
    let moderate = makeTestLocation(accuracy: 25.1, timestamp: start)
    let trackingBorder = makeTestLocation(accuracy: 50, timestamp: start)
    let poor = makeTestLocation(accuracy: 50.1, timestamp: start)
    XCTAssertTrue(GPSPointFilter.isReadyFix(readyBorder, now: start))
    XCTAssertFalse(GPSPointFilter.isReadyFix(moderate, now: start))
    XCTAssertTrue(GPSPointFilter.hasTrackingAccuracy(moderate))
    XCTAssertTrue(GPSPointFilter.hasTrackingAccuracy(trackingBorder))
    XCTAssertFalse(GPSPointFilter.hasTrackingAccuracy(poor))
  }

  func testFirstAnchorRejectsCachedAndInaccurateFixes() {
    let tracker = trackingTracker()
    let fixes = [
      makeTestLocation(latitude: 41, accuracy: 5, timestamp: start.addingTimeInterval(-1)),
      makeTestLocation(latitude: 41.1, accuracy: 50.1, timestamp: start),
      makeTestLocation(latitude: 41.2, accuracy: 50, timestamp: start.addingTimeInterval(1)),
      makeTestLocation(latitude: 41.3, accuracy: 51, timestamp: start.addingTimeInterval(15))
    ]
    tracker.processLocationUpdates(fixes, receivedAt: start.addingTimeInterval(15))
    XCTAssertEqual(tracker.route.map(\.latitude), [41.2])
    XCTAssertEqual(tracker.distance, 0)
  }

  func testSamplingIgnoresReportedSpeed() {
    let previous = makeTestLocation(latitude: 41, accuracy: 10, timestamp: start)
    for (speed, speedAccuracy) in [(0.2, 0.05), (0.0, 0.0), (1.2, 2.0), (-1.0, -1.0)] {
      let next = CLLocation(
        coordinate: CLLocationCoordinate2D(latitude: 41.000_1, longitude: -87),
        altitude: 0, horizontalAccuracy: 10, verticalAccuracy: 5,
        course: -1, courseAccuracy: -1, speed: speed, speedAccuracy: speedAccuracy,
        timestamp: start.addingTimeInterval(10))
      let tracker = trackingTracker()
      tracker.processLocationUpdates([previous, next], receivedAt: next.timestamp)
      XCTAssertEqual(tracker.distance, 11.1, accuracy: 0.1)
    }
  }

  func testSlowWalkingAndModerateAccuracyWalkRecordFullDistance() {
    let slow = trackingTracker()
    for index in 0...30 {
      send(slow, latitude: 41 + Double(index) / 111_053, seconds: Double(index * 5))
    }
    XCTAssertEqual(slow.distance, 30, accuracy: 5)
    XCTAssertEqual(slow.route.routeSegments.count, 1)
    XCTAssertEqual(slow.gpsStatus, .ready)

    let moderate = trackingTracker()
    for index in 0...6 {
      send(
        moderate, latitude: 41 + Double(index) * 0.000_04, seconds: Double(index * 3), accuracy: 10)
    }
    XCTAssertEqual(moderate.distance, 26.65, accuracy: 0.1)
    XCTAssertTrue(moderate.hasMeaningfulWorkout)
  }

  func testSustainedFastRunAndSharpTurnPreserveBothLegs() {
    let runner = trackingTracker()
    runner.activity = .run
    for index in 0...6 {
      send(runner, latitude: 41 + Double(index) * 0.000_18, seconds: Double(index * 3))
    }
    XCTAssertEqual(runner.distance, 120, accuracy: 1)
    XCTAssertEqual(runner.route.routeSegments.count, 1)

    let turner = trackingTracker()
    send(turner, latitude: 41, seconds: 0)
    send(turner, latitude: 41.000_18, seconds: 3)
    let turn = makeTestLocation(
      latitude: 41.000_18, longitude: -86.999_76, timestamp: start.addingTimeInterval(6))
    turner.processLocationUpdates([turn], receivedAt: turn.timestamp)
    XCTAssertEqual(turner.distance, 40, accuracy: 0.5)
    XCTAssertEqual(turner.route.count, 3)
  }

  func testSubSecondFusedUpdatesDoNotFalselyRejectNormalJitter() {
    let tracker = trackingTracker()
    send(tracker, latitude: 41, seconds: 0)
    // 0.2 s later with a 3 m wobble, then continuing forward to 10 m.
    send(tracker, latitude: 41 + 3.0 / 111_111, seconds: 0.2)
    XCTAssertEqual(tracker.gpsStatus, .ready)
    send(tracker, latitude: 41 + 10.0 / 111_111, seconds: 2.0)
    XCTAssertEqual(tracker.distance, 10, accuracy: 0.2)
    XCTAssertEqual(tracker.route.count, 2)
  }

  func testSubSecondImplausibleJumpsCannotAccumulateDistance() {
    // Oscillating 8 m every 200 ms at 5 m accuracy (40 m/s).
    let oscillating = trackingTracker()
    for index in 0...10 {
      let offset = index.isMultiple(of: 2) ? 0 : 8.0 / 111_111
      send(oscillating, latitude: 41 + offset, seconds: Double(index) * 0.2, accuracy: 5)
    }
    XCTAssertEqual(oscillating.distance, 0)
    XCTAssertEqual(oscillating.route.count, 1)
    XCTAssertFalse(oscillating.hasMeaningfulWorkout)

    // Linear 8 m steps every 200 ms (40 m/s burst).
    let linear = trackingTracker()
    for index in 0...10 {
      send(linear, latitude: 41 + Double(index) * 8.0 / 111_111, seconds: Double(index) * 0.2)
    }
    XCTAssertEqual(linear.distance, 0)
    XCTAssertEqual(linear.route.count, 1)

    // Sub-second mini-step creep (0 m -> 4 m -> 8 m over 400 ms).
    let creep = trackingTracker()
    send(creep, latitude: 41, seconds: 0)
    send(creep, latitude: 41 + 4.0 / 111_111, seconds: 0.2)
    send(creep, latitude: 41 + 8.0 / 111_111, seconds: 0.4)
    XCTAssertEqual(creep.distance, 0)
    XCTAssertEqual(creep.route.count, 1)

    // Stationary for 60 s followed by an 8 m jump 200 ms later.
    let stationary = trackingTracker()
    for second in 0...60 { send(stationary, latitude: 41, seconds: Double(second)) }
    send(stationary, latitude: 41 + 8.0 / 111_111, seconds: 60.2)
    XCTAssertEqual(stationary.distance, 0)
    XCTAssertEqual(stationary.route.count, 1)
  }

  func testInitialAccuracyRefinementRecoversWithoutLockout() {
    let tracker = trackingTracker()
    // Initial 40 m anchor is 25 m off true position; GPS refines to true 5 m position at 1 Hz.
    send(tracker, latitude: 41, seconds: 0, accuracy: 40)
    for second in 1...4 {
      send(tracker, latitude: 41 + 25.0 / 111_111, seconds: Double(second), accuracy: 5)
    }
    // Must recover within 3 seconds instead of locking out for the full 20-second timeout.
    XCTAssertEqual(tracker.route.routeSegments.count, 1)
    XCTAssertEqual(tracker.route.count, 2)
    XCTAssertEqual(tracker.gpsStatus, .ready)
    XCTAssertEqual(tracker.distance, 25, accuracy: 0.3)
  }

  func testStartingWhileAlreadyMovingAcceptsFirstLeg() {
    let clock = TestClock(start)
    let manager = SignalTestLocationManager()
    manager.authorizationStatus = .authorizedWhenInUse
    let tracker = LocationTracker(
      manager: manager, activeDraftStore: InMemoryActiveWorkoutDraftStore(), now: clock.now)
    defer { tracker.discard() }

    // Idle fix measured 4 s before tapping Start; user moved 15 m over those 5 s total.
    let idleFix = makeTestLocation(latitude: 41, timestamp: start.addingTimeInterval(-4))
    tracker.processLocationUpdates([idleFix], receivedAt: start)
    tracker.start()

    let next = makeTestLocation(
      latitude: 41 + 15.0 / 111_111, timestamp: start.addingTimeInterval(1))
    tracker.processLocationUpdates([next], receivedAt: next.timestamp)
    XCTAssertEqual(tracker.route.count, 2)
    XCTAssertEqual(tracker.distance, 15, accuracy: 0.2)
  }

  func testStationaryJitterAndBriefTeleportSpikesAddNoDistance() {
    for meters in [6.0, 15.0, 60.0] {
      let tracker = trackingTracker()
      for index in 0...8 {
        let offset = index.isMultiple(of: 2) ? 0 : meters / 111_111
        send(tracker, latitude: 41 + offset, seconds: Double(index), accuracy: 10)
      }
      XCTAssertEqual(tracker.distance, 0)
      XCTAssertFalse(tracker.hasMeaningfulWorkout)
    }

    // Standing still for 60 s followed by a 3 s 60 m teleport spike and return.
    let stationary = trackingTracker()
    for second in 0...60 { send(stationary, latitude: 41, seconds: Double(second)) }
    for second in 61...63 { send(stationary, latitude: 41.000_6, seconds: Double(second)) }
    XCTAssertEqual(stationary.gpsStatus, .weak)
    send(stationary, latitude: 41, seconds: 64)
    XCTAssertEqual(stationary.distance, 0)
    XCTAssertEqual(stationary.route.count, 1)
    XCTAssertEqual(stationary.gpsStatus, .ready)
  }

  func testStationaryFixesKeepSignalAliveAndPoorReadingsPreserveRunInterval() {
    let stationary = trackingTracker()
    send(stationary, latitude: 41, seconds: 1)
    for seconds in stride(from: 6, through: 61, by: 5) {
      send(stationary, latitude: 41.000_01, seconds: Double(seconds), accuracy: 45)
    }
    stationary.refreshSignalTimeout(now: start.addingTimeInterval(65))
    XCTAssertNotEqual(stationary.gpsStatus, .lost)
    XCTAssertEqual(stationary.distance, 0)
    XCTAssertEqual(stationary.route.count, 1)

    let runner = trackingTracker()
    send(runner, latitude: 41, seconds: 0)
    send(runner, latitude: 41.01, seconds: 9, accuracy: 100)
    for second in 10...15 {
      send(runner, latitude: 41 + Double(second) * 0.000_03, seconds: Double(second))
    }
    XCTAssertEqual(runner.distance, 50, accuracy: 5)
    XCTAssertEqual(runner.route.routeSegments.count, 1)
    XCTAssertEqual(runner.gpsStatus, .ready)
  }

  private func trackingTracker() -> LocationTracker {
    let tracker = LocationTracker(
      manager: SignalTestLocationManager(),
      activeDraftStore: InMemoryActiveWorkoutDraftStore(),
      now: { self.start }
    )
    tracker.state = .tracking
    tracker.startDate = start
    return tracker
  }

  private func send(
    _ tracker: LocationTracker, latitude: Double, seconds: Double, accuracy: Double = 5
  ) {
    let fix = makeTestLocation(
      latitude: latitude, accuracy: accuracy, timestamp: start.addingTimeInterval(seconds))
    tracker.processLocationUpdates([fix], receivedAt: fix.timestamp)
  }
}

extension GPSTrackingTests {
  func testSignalGapsBreakRouteWithoutBridgingDistance() {
    let silent = trackingTracker()
    send(silent, latitude: 41, seconds: 1)
    send(silent, latitude: 41.000_1, seconds: 11)
    let before = silent.distance
    silent.refreshSignalTimeout(now: start.addingTimeInterval(35))
    XCTAssertEqual(silent.gpsStatus, .lost)
    send(silent, latitude: 41.01, seconds: 40)
    XCTAssertEqual(silent.distance, before, accuracy: 0.001)
    XCTAssertEqual(silent.route.routeSegments.count, 2)
    XCTAssertEqual(silent.gpsStatus, .ready)

    // Recovery arriving after 20 s timeout breaks gap even without a prior timer tick.
    let noTick = trackingTracker()
    send(noTick, latitude: 41, seconds: 1)
    send(noTick, latitude: 41.000_1, seconds: 11)
    send(noTick, latitude: 41.000_5, seconds: 35)
    XCTAssertEqual(noTick.distance, before, accuracy: 0.001)
    XCTAssertEqual(noTick.route.routeSegments.count, 2)
  }

  func testProlongedInaccurateFixesCannotBridgeGapOrKeepAcquisitionAlive() {
    let tracker = trackingTracker()
    for seconds in stride(from: 5, through: 30, by: 5) {
      send(tracker, latitude: 41, seconds: Double(seconds), accuracy: 100)
    }
    XCTAssertEqual(tracker.gpsStatus, .lost)
    XCTAssertTrue(tracker.route.isEmpty)

    send(tracker, latitude: 41, seconds: 31, accuracy: 45)
    for seconds in stride(from: 36, through: 86, by: 5) {
      send(tracker, latitude: 41.001, seconds: Double(seconds), accuracy: 100)
    }
    XCTAssertEqual(tracker.gpsStatus, .lost)
    send(tracker, latitude: 41.002, seconds: 91)
    XCTAssertEqual(tracker.distance, 0)
    XCTAssertEqual(tracker.route.routeSegments.count, 2)
    XCTAssertEqual(tracker.gpsStatus, .ready)
  }

  func testDelayedBatchesRespectMeasurementTimestamps() {
    // Continuous delayed batch keeps one segment.
    let continuous = trackingTracker()
    send(continuous, latitude: 41, seconds: 1)
    let batch = (1...6).map { index in
      makeTestLocation(
        latitude: 41 + Double(index) * 0.000_1,
        timestamp: start.addingTimeInterval(Double(index * 10 + 1)))
    }
    continuous.refreshSignalTimeout(now: start.addingTimeInterval(61))
    XCTAssertEqual(continuous.gpsStatus, .lost)
    continuous.processLocationUpdates(batch, receivedAt: start.addingTimeInterval(61))
    XCTAssertEqual(continuous.route.count, 7)
    XCTAssertEqual(continuous.route.routeSegments.count, 1)
    XCTAssertGreaterThan(continuous.distance, 60)
    XCTAssertEqual(continuous.gpsStatus, .ready)

    // Gap inside a batch splits into two segments.
    let split = trackingTracker()
    split.processLocationUpdates(
      [
        makeTestLocation(latitude: 41, timestamp: start.addingTimeInterval(1)),
        makeTestLocation(latitude: 41.000_1, timestamp: start.addingTimeInterval(11)),
        makeTestLocation(latitude: 41.002, timestamp: start.addingTimeInterval(61)),
        makeTestLocation(latitude: 41.002_1, timestamp: start.addingTimeInterval(71))
      ], receivedAt: start.addingTimeInterval(71))
    XCTAssertEqual(split.route.routeSegments.count, 2)
    XCTAssertEqual(split.distance, 22.21, accuracy: 0.1)

    // Stale continuous batch records history without claiming live signal.
    let stale = trackingTracker()
    send(stale, latitude: 41, seconds: 1)
    stale.processLocationUpdates(
      [
        makeTestLocation(latitude: 41.000_1, timestamp: start.addingTimeInterval(11)),
        makeTestLocation(latitude: 41.000_2, timestamp: start.addingTimeInterval(21))
      ], receivedAt: start.addingTimeInterval(100))
    XCTAssertEqual(stale.route.count, 3)
    XCTAssertEqual(stale.gpsStatus, .lost)
  }

  func testDuplicateOutOfOrderAndModerateSignalRules() {
    let tracker = trackingTracker()
    tracker.errorMessage = "Network failure"
    send(tracker, latitude: 41, seconds: 1, accuracy: 5)
    XCTAssertNil(tracker.errorMessage)
    send(tracker, latitude: 41.000_25, seconds: 13, accuracy: 45)
    XCTAssertEqual(tracker.route.count, 2)
    XCTAssertEqual(tracker.lastReadyLocation?.timestamp, start.addingTimeInterval(1))
    XCTAssertEqual(tracker.gpsStatus, .weak)

    // Duplicate and out-of-order callbacks cannot renew signal.
    tracker.processLocationUpdates(
      [
        makeTestLocation(latitude: 41.000_25, timestamp: start.addingTimeInterval(13)),
        makeTestLocation(latitude: 41.001, timestamp: start.addingTimeInterval(5))
      ], receivedAt: start.addingTimeInterval(35))
    XCTAssertEqual(tracker.lastLocationUpdateAt, start.addingTimeInterval(13))
    XCTAssertEqual(tracker.gpsStatus, .lost)
  }

  func testElevationGainFiltersSpikesNoiseInaccurateReadingsAndSegmentGaps() {
    func points(_ altitudes: [Double], vertical: Double = 5, splitAt: Int? = nil) -> [RoutePoint] {
      altitudes.enumerated().map { index, altitude in
        let location = CLLocation(
          coordinate: CLLocationCoordinate2D(latitude: 41, longitude: -87),
          altitude: altitude, horizontalAccuracy: 5, verticalAccuracy: vertical,
          timestamp: start.addingTimeInterval(Double(index * 4)))
        return RoutePoint(
          location: location, startsNewSegment: index == 0 || index == splitAt)
      }
    }

    // Two real climbs without counting the descent (16 + 8 = 24 m).
    let climbs = points([100, 102, 106, 111, 116, 116, 113, 108, 108, 112, 116])
    XCTAssertEqual(ElevationGainCalculator.totalGain(from: climbs), 24, accuracy: 0.001)

    // Single interior altitude spike is removed by the 3-point median filter.
    XCTAssertEqual(ElevationGainCalculator.totalGain(from: points([100, 120, 100])), 0)

    // Real 2-point crest is preserved.
    XCTAssertEqual(ElevationGainCalculator.totalGain(from: points([100, 106, 106, 100])), 6)

    // Small noise (< 3 m) and altitude jump across a pause/segment gap add 0 m.
    let jitterAndGap = points([100, 101, 99, 140, 142], splitAt: 3)
    XCTAssertEqual(ElevationGainCalculator.totalGain(from: jitterAndGap), 0)

    // Requires at least 3 usable vertical readings (0 <= verticalAccuracy <= 20).
    XCTAssertFalse(ElevationGainCalculator.hasElevation(points([100, 110])))
    XCTAssertFalse(
      ElevationGainCalculator.hasElevation(points([100, 110, 120], vertical: 25)))
    XCTAssertFalse(
      ElevationGainCalculator.hasElevation(points([100, 110, 120], vertical: -1)))
    XCTAssertTrue(ElevationGainCalculator.hasElevation(points([100, 110, 120])))
  }
}
