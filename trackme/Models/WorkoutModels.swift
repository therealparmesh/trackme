import CoreLocation
import Foundation
import SwiftData

enum ActivityKind: String, CaseIterable, Codable, Identifiable {
  case walk
  case run

  var id: String { rawValue }

  var title: String {
    switch self {
    case .walk: "Walk"
    case .run: "Run"
    }
  }

  var systemImage: String {
    switch self {
    case .walk: "figure.walk"
    case .run: "figure.run"
    }
  }
}

struct RoutePoint: Codable {
  let latitude: Double
  let longitude: Double
  let altitude: Double
  let timestamp: Date
  let horizontalAccuracy: Double
  let verticalAccuracy: Double
  let course: Double
  let courseAccuracy: Double
  let speed: Double
  let speedAccuracy: Double
  let startsNewSegment: Bool

  init(location: CLLocation, startsNewSegment: Bool, timestamp: Date? = nil) {
    latitude = location.coordinate.latitude
    longitude = location.coordinate.longitude
    altitude = location.altitude.isFinite ? location.altitude : 0
    self.timestamp = timestamp ?? location.timestamp
    horizontalAccuracy = location.horizontalAccuracy
    verticalAccuracy =
      location.altitude.isFinite && location.verticalAccuracy.isFinite
      ? location.verticalAccuracy : -1
    course = location.course.isFinite ? location.course : -1
    courseAccuracy =
      location.course.isFinite && location.courseAccuracy.isFinite ? location.courseAccuracy : -1
    speed = location.speed.isFinite ? location.speed : -1
    speedAccuracy =
      location.speed.isFinite && location.speedAccuracy.isFinite ? location.speedAccuracy : -1
    self.startsNewSegment = startsNewSegment
  }

  var coordinate: CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
  }

  var location: CLLocation { location(at: timestamp) }

  func location(at date: Date) -> CLLocation {
    CLLocation(
      coordinate: coordinate,
      altitude: altitude,
      horizontalAccuracy: horizontalAccuracy,
      verticalAccuracy: verticalAccuracy,
      course: course,
      courseAccuracy: courseAccuracy,
      speed: speed,
      speedAccuracy: speedAccuracy,
      timestamp: date
    )
  }
}

extension Array where Element == RoutePoint {
  var hasRouteLeg: Bool {
    dropFirst().contains { !$0.startsNewSegment }
  }

  func validateCoordinates() throws {
    guard allSatisfy({ CLLocationCoordinate2DIsValid($0.coordinate) }) else {
      throw CocoaError(.fileReadCorruptFile)
    }
  }

  var routeSegments: [[RoutePoint]] {
    reduce(into: []) { segments, point in
      if segments.isEmpty || point.startsNewSegment {
        segments.append([point])
      } else {
        segments[segments.count - 1].append(point)
      }
    }
  }
}

struct WorkoutPause: Codable {
  let startDate: Date
  let endDate: Date
}

struct ActiveWorkoutDraft: Codable {
  enum State: String, Codable {
    case tracking
    case paused
  }

  let state: State
  let activity: ActivityKind
  let startDate: Date
  let pausedAt: Date?
  let pausedDuration: TimeInterval
  let pauses: [WorkoutPause]
  let startsNewSegment: Bool
  let elapsed: TimeInterval
  let distance: Double
  let route: [RoutePoint]
  let lastReadyLocation: RoutePoint?
  let lastRawLocationUpdateAt: Date?
  var lastUsableLocationUpdateAt: Date?
  var speedReference: RoutePoint?
  var sessionID: UUID?
  var checkpointDate: Date?

  var checkpoint: Date {
    // Older drafts stored elapsed time and the most recent measurement separately.
    checkpointDate
      ?? max(
        startDate.addingTimeInterval(elapsed + pausedDuration),
        lastRawLocationUpdateAt ?? startDate)
  }

  func validate() throws {
    try route.validateCoordinates()
    try [lastReadyLocation, speedReference].compactMap { $0 }.validateCoordinates()
    guard (state == .paused) == (pausedAt != nil),
      distance >= 0, elapsed >= 0, pausedDuration >= 0
    else {
      throw CocoaError(.fileReadCorruptFile)
    }
    var previous = startDate
    for pause in pauses {
      guard pause.startDate >= previous, pause.endDate >= pause.startDate else {
        throw CocoaError(.fileReadCorruptFile)
      }
      previous = pause.endDate
    }
    guard (pausedAt ?? checkpointDate ?? previous) >= previous else {
      throw CocoaError(.fileReadCorruptFile)
    }
  }
}

struct WorkoutSnapshot: Identifiable {
  var id = UUID()
  let activity: ActivityKind
  let startDate: Date
  let endDate: Date
  let duration: TimeInterval
  let distance: Double
  let elevationGain: Double
  let route: [RoutePoint]
  let pauses: [WorkoutPause]
}

@Model
final class WorkoutRecord {
  var id: UUID
  var activityRawValue: String
  var startDate: Date
  var duration: TimeInterval
  var distance: Double
  var elevationGain: Double
  private var healthKitWorkoutUUIDString: String?
  var endDate: Date?
  var pauseData: Data?
  var needsHealthSync: Bool?
  @Attribute(.externalStorage) var routeData: Data

  init(snapshot: WorkoutSnapshot) throws {
    id = snapshot.id
    endDate = snapshot.endDate
    pauseData = try JSONEncoder().encode(snapshot.pauses)
    activityRawValue = snapshot.activity.rawValue
    startDate = snapshot.startDate
    duration = snapshot.duration
    distance = snapshot.distance
    elevationGain = snapshot.elevationGain
    routeData = try JSONEncoder().encode(snapshot.route)
  }

  @MainActor
  @discardableResult
  func save(in context: ModelContext, health: HealthKitService?) throws -> Task<Void, Never>? {
    let hasCurrentAuth = health?.hasCurrentAuthorization ?? false
    needsHealthSync = hasCurrentAuth && (health?.isConnected ?? false)
    context.insert(self)
    try context.save()
    guard let health else { return nil }
    if hasCurrentAuth { return health.sync(self, in: context) }

    // Wait for an initial or in-flight HealthKit check before deciding whether to sync.
    return Task {
      await health.refreshAuthorizationStatus()
      guard health.isConnected, modelContext === context else { return }
      needsHealthSync = true
      guard (try? context.save()) != nil else {
        needsHealthSync = false
        return
      }
      await health.sync(self, in: context)?.value
    }
  }

  var activity: ActivityKind {
    ActivityKind(rawValue: activityRawValue) ?? .walk
  }

  var route: [RoutePoint] {
    (try? decodedRoute()) ?? []
  }

  private func decodedRoute() throws -> [RoutePoint] {
    let points = try JSONDecoder().decode([RoutePoint].self, from: routeData)
    try points.validateCoordinates()
    return points
  }

  func snapshot() throws -> WorkoutSnapshot {
    let points = try decodedRoute()
    guard let endDate, endDate >= startDate, let pauseData, points.hasRouteLeg else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return WorkoutSnapshot(
      id: id, activity: activity, startDate: startDate, endDate: endDate,
      duration: duration, distance: distance, elevationGain: elevationGain,
      route: points,
      pauses: try JSONDecoder().decode([WorkoutPause].self, from: pauseData)
    )
  }

  var averagePace: TimeInterval {
    MetricFormatter.averagePace(duration, distance: distance)
  }

  var healthKitWorkoutID: UUID? {
    get {
      healthKitWorkoutUUIDString.flatMap(UUID.init(uuidString:))
    }
    set {
      healthKitWorkoutUUIDString = newValue?.uuidString
    }
  }
}
