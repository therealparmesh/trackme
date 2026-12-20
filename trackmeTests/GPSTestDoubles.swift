import CoreLocation

@testable import trackme

@MainActor
final class TestClock {
  var current: Date

  init(_ start: Date = Date(timeIntervalSince1970: 1_000)) {
    current = start
  }

  func advance(by seconds: TimeInterval) {
    current = current.addingTimeInterval(seconds)
  }

  func now() -> Date { current }
}

@MainActor
final class SignalTestLocationManager: LocationManagerClient {
  weak var delegate: CLLocationManagerDelegate?
  var activityType: CLActivityType = .other
  var desiredAccuracy: CLLocationAccuracy = kCLLocationAccuracyThreeKilometers
  var distanceFilter: CLLocationDistance = kCLDistanceFilterNone
  var pausesLocationUpdatesAutomatically = true
  var allowsBackgroundLocationUpdates = false
  var showsBackgroundLocationIndicator = false
  var authorizationRequests = 0
  private(set) var isUpdatingLocation = false

  func requestWhenInUseAuthorization() {
    authorizationRequests += 1
  }

  func startUpdatingLocation() {
    isUpdatingLocation = true
  }

  func stopUpdatingLocation() {
    isUpdatingLocation = false
  }
}

final class InMemoryActiveWorkoutDraftStore: ActiveWorkoutDraftStoring {
  var draft: ActiveWorkoutDraft?
  var failClear = false
  var failSave = false

  func load() -> ActiveWorkoutDraft? {
    draft
  }

  func save(_ draft: ActiveWorkoutDraft) throws {
    if failSave { throw CocoaError(.fileWriteOutOfSpace) }
    self.draft = draft
  }

  func checkpoint(
    _ draft: ActiveWorkoutDraft, completion: @escaping @MainActor @Sendable (Bool) -> Void
  ) {
    let saved = (try? save(draft)) != nil
    Task { @MainActor in completion(saved) }
  }

  func clear() throws {
    if failClear { throw CocoaError(.fileWriteNoPermission) }
    draft = nil
  }
}

@MainActor
func makeTracker(
  store: ActiveWorkoutDraftStoring = InMemoryActiveWorkoutDraftStore(),
  clock: TestClock? = nil
) -> LocationTracker {
  let tracker = LocationTracker(
    manager: SignalTestLocationManager(), activeDraftStore: store, now: clock?.now ?? { .now })
  tracker.updateAuthorization(.authorizedWhenInUse, precise: true)
  return tracker
}

func makeTestLocation(
  latitude: Double = 41,
  longitude: Double = -87,
  altitude: Double = 0,
  accuracy: CLLocationAccuracy = 5,
  timestamp: Date
) -> CLLocation {
  CLLocation(
    coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
    altitude: altitude,
    horizontalAccuracy: accuracy,
    verticalAccuracy: 5,
    course: -1,
    courseAccuracy: -1,
    speed: 1.2,
    speedAccuracy: 0.2,
    timestamp: timestamp
  )
}
