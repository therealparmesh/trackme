#if DEBUG
  import CoreLocation

  extension AppEnvironment {
    @MainActor
    private static var remainingTestSaveFailures =
      Int(ProcessInfo.processInfo.environment["TRACKME_TEST_SAVE_FAILURES"] ?? "") ?? 0

    @MainActor
    static func consumeTestSaveFailure() -> Bool {
      guard isUITest, remainingTestSaveFailures > 0 else { return false }
      remainingTestSaveFailures -= 1
      return true
    }

    // Launch through the same recovery path as a real interrupted workout.
    static func testDraftStore() throws -> FileActiveWorkoutDraftStore {
      let url = FileManager.default.temporaryDirectory.appendingPathComponent("UITestWorkout.json")
      let store = FileActiveWorkoutDraftStore(fileURL: url)
      let now = Date.now
      let route = [41.0, 41.001].enumerated().map { index, latitude in
        RoutePoint(
          location: CLLocation(latitude: latitude, longitude: -87),
          startsNewSegment: index == 0, timestamp: now.addingTimeInterval(index == 0 ? -90 : 0))
      }
      try store.save(
        ActiveWorkoutDraft(
          state: .paused, activity: .run, startDate: route[0].timestamp, pausedAt: now,
          pausedDuration: 0, pauses: [], startsNewSegment: true, elapsed: 90, distance: 111,
          route: route, lastReadyLocation: nil, lastRawLocationUpdateAt: now
        ))
      return store
    }
  }
#endif
