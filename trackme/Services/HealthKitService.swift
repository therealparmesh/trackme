import CoreLocation
import HealthKit
import Observation
import SwiftData

enum HealthWorkoutReference: Equatable {
  case linked(UUID)
  case external(UUID)
}

extension WorkoutRecord {
  var healthReference: HealthWorkoutReference? {
    if let healthKitWorkoutID { return .linked(healthKitWorkoutID) }
    return needsHealthSync == true ? .external(id) : nil
  }

  func clearHealthLink() {
    healthKitWorkoutID = nil
    needsHealthSync = false
  }
}

@MainActor
protocol HealthStoreClient: AnyObject {
  var isHealthDataAvailable: Bool { get }

  func authorizationStatus(for type: HKSampleType) async -> HKAuthorizationStatus
  func requestAuthorization(toShare types: Set<HKSampleType>) async throws
  func save(_ snapshot: WorkoutSnapshot) async throws -> UUID
  func deleteWorkout(_ reference: HealthWorkoutReference) async throws
}

@MainActor
final class LiveHealthStoreClient: HealthStoreClient {
  private static let routeBatchSize = 500
  private static let segmentMetadataKey = "com.parmscript.trackme.segment"

  private let store = HKHealthStore()

  var isHealthDataAvailable: Bool {
    HKHealthStore.isHealthDataAvailable()
  }

  // HealthKit can wait for a reply from the Health daemon, even at app launch.
  @concurrent
  func authorizationStatus(for type: HKSampleType) async -> HKAuthorizationStatus {
    store.authorizationStatus(for: type)
  }

  func requestAuthorization(toShare types: Set<HKSampleType>) async throws {
    try await store.requestAuthorization(toShare: types, read: [])
  }

  func save(_ snapshot: WorkoutSnapshot) async throws -> UUID {
    let identifier = snapshot.id.uuidString
    let segments = Self.routeSegments(for: snapshot)
    let workout: HKWorkout
    if let match = try await workouts(for: .external(snapshot.id)).first {
      workout = match
    } else {
      workout = try await createWorkout(snapshot, segments: segments)
    }

    // Resume an interrupted export without creating another workout or duplicating completed segments.
    let routes = try await samples(
      of: HKSeriesType.workoutRoute(),
      predicate: HKQuery.predicateForObjects(from: workout))
    let completed = Set(routes.compactMap { $0.metadata?[Self.segmentMetadataKey] as? String })
    for (index, locations) in segments.enumerated() {
      let key = "\(identifier)-\(index)"
      guard !completed.contains(key) else { continue }
      let builder = HKWorkoutRouteBuilder(healthStore: store, device: .local())
      for start in stride(from: 0, to: locations.count, by: Self.routeBatchSize) {
        let end = min(start + Self.routeBatchSize, locations.count)
        try await builder.insertRouteData(Array(locations[start..<end]))
      }
      try await builder.finishRoute(with: workout, metadata: [Self.segmentMetadataKey: key])
    }
    return workout.uuid
  }

  static func validPauses(for snapshot: WorkoutSnapshot) -> [WorkoutPause] {
    snapshot.pauses
      .filter {
        $0.startDate >= snapshot.startDate
          && $0.endDate <= snapshot.endDate
          && $0.endDate > $0.startDate
      }
      .sorted { $0.startDate < $1.startDate }
  }

  static func routeSegments(for snapshot: WorkoutSnapshot) -> [[CLLocation]] {
    let pauses = validPauses(for: snapshot)
    return snapshot.route.routeSegments.compactMap { segment in
      guard let first = segment.first, segment.count > 1 else { return nil }
      let lower = max(
        snapshot.startDate,
        pauses.last { $0.endDate <= first.timestamp }?.endDate ?? snapshot.startDate)
      let upper = min(
        snapshot.endDate,
        pauses.first { $0.endDate > first.timestamp }?.startDate ?? snapshot.endDate)
      guard upper >= lower else { return nil }
      var previous = lower
      return segment.map { point in
        let clamped = min(max(point.timestamp, previous), upper)
        previous = clamped
        return point.location(at: clamped)
      }
    }
  }

  static func distanceSamples(for segments: [[CLLocation]]) -> [HKQuantitySample] {
    let type = HKQuantityType(.distanceWalkingRunning)
    // HealthKit prorates cumulative samples across pauses. Emit one sample per active segment.
    return segments.compactMap { segment in
      guard segment.count > 1, let first = segment.first, let last = segment.last,
        last.timestamp >= first.timestamp
      else {
        return nil
      }
      let distance = zip(segment, segment.dropFirst()).reduce(0.0) { total, pair in
        total + pair.1.distance(from: pair.0)
      }
      guard distance > 0 else { return nil }
      return HKQuantitySample(
        type: type,
        quantity: HKQuantity(unit: .meter(), doubleValue: distance),
        start: first.timestamp,
        end: last.timestamp
      )
    }
  }

  static func workoutMetadata(for snapshot: WorkoutSnapshot) -> [String: Any] {
    var metadata: [String: Any] = [
      HKMetadataKeyIndoorWorkout: false,
      HKMetadataKeyExternalUUID: snapshot.id.uuidString
    ]
    if ElevationGainCalculator.hasElevation(snapshot.route) {
      metadata[HKMetadataKeyElevationAscended] = HKQuantity(
        unit: .meter(), doubleValue: max(0, snapshot.elevationGain))
    }
    return metadata
  }

  private func createWorkout(
    _ snapshot: WorkoutSnapshot,
    segments: [[CLLocation]]
  ) async throws -> HKWorkout {
    let configuration = HKWorkoutConfiguration()
    configuration.activityType = snapshot.activity == .run ? .running : .walking
    configuration.locationType = .outdoor
    let builder = HKWorkoutBuilder(
      healthStore: store, configuration: configuration, device: .local())

    try await builder.beginCollection(at: snapshot.startDate)
    let distanceSamples = Self.distanceSamples(for: segments)
    if !distanceSamples.isEmpty {
      try await builder.addSamples(distanceSamples)
    }
    let pauseEvents = Self.validPauses(for: snapshot).flatMap { pause in
      [
        HKWorkoutEvent(
          type: .pause,
          dateInterval: DateInterval(start: pause.startDate, duration: 0),
          metadata: nil
        ),
        HKWorkoutEvent(
          type: .resume,
          dateInterval: DateInterval(start: pause.endDate, duration: 0),
          metadata: nil
        )
      ]
    }
    if !pauseEvents.isEmpty {
      try await builder.addWorkoutEvents(pauseEvents)
    }
    try await builder.addMetadata(Self.workoutMetadata(for: snapshot))
    try await builder.endCollection(at: snapshot.endDate)
    guard let workout = try await builder.finishWorkout() else {
      throw HealthSyncError.workoutCreationFailed
    }
    return workout
  }

  func deleteWorkout(_ reference: HealthWorkoutReference) async throws {
    let matches = try await workouts(for: reference)
    guard !matches.isEmpty else { return }
    var objects: [HKObject] = []
    for workout in matches {
      let workoutPredicate = HKQuery.predicateForObjects(from: workout)
      let distanceSamples = try await samples(
        of: HKQuantityType(.distanceWalkingRunning),
        predicate: workoutPredicate
      )
      let routes = try await samples(
        of: HKSeriesType.workoutRoute(),
        predicate: workoutPredicate
      )
      objects.append(contentsOf: distanceSamples)
      objects.append(contentsOf: routes)
      objects.append(workout)
    }
    try await delete(objects)
  }

  private func workouts(for reference: HealthWorkoutReference) async throws -> [HKWorkout] {
    let predicate: NSPredicate
    switch reference {
    case .linked(let id):
      predicate = HKQuery.predicateForObject(with: id)
    case .external(let id):
      predicate = HKQuery.predicateForObjects(
        withMetadataKey: HKMetadataKeyExternalUUID, allowedValues: [id.uuidString]
      )
    }
    let matches = try await samples(of: HKObjectType.workoutType(), predicate: predicate)
    return matches.compactMap {
      $0.sourceRevision.source == .default() ? $0 as? HKWorkout : nil
    }
  }

  private func samples(
    of type: HKSampleType,
    predicate: NSPredicate
  ) async throws -> [HKSample] {
    try await withCheckedThrowingContinuation { continuation in
      let query = HKSampleQuery(
        sampleType: type,
        predicate: predicate,
        limit: HKObjectQueryNoLimit,
        sortDescriptors: nil
      ) { _, samples, error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume(returning: samples ?? [])
        }
      }
      store.execute(query)
    }
  }

  private func delete(_ objects: [HKObject]) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      store.delete(objects) { success, error in
        if let error {
          continuation.resume(throwing: error)
        } else if success {
          continuation.resume()
        } else {
          continuation.resume(throwing: HealthSyncError.deleteFailed)
        }
      }
    }
  }
}

enum HealthSyncError: Error {
  case workoutCreationFailed
  case deleteFailed
}

@MainActor
@Observable
final class HealthKitService {
  @ObservationIgnored private let client: HealthStoreClient

  private(set) var writeAccess: Bool?
  var isConnected: Bool { writeAccess == true }
  private(set) var isWorking = false
  private(set) var authorizationMessage: String?
  private(set) var busyWorkoutIDs: Set<UUID> = []

  var isAvailable: Bool {
    client.isHealthDataAvailable
  }

  convenience init() {
    self.init(client: LiveHealthStoreClient())
  }

  init(client: HealthStoreClient) {
    self.client = client
  }

  func refreshAuthorizationStatus() async {
    let connected = await hasWriteAccess()
    guard !Task.isCancelled, connected != writeAccess else { return }
    writeAccess = connected
    authorizationMessage = nil
  }

  private func hasWriteAccess() async -> Bool {
    guard isAvailable else { return false }
    for type in shareTypes {
      guard await client.authorizationStatus(for: type) == .sharingAuthorized else { return false }
    }
    return true
  }

  func requestAccess() async {
    guard !isWorking else { return }
    guard isAvailable else {
      authorizationMessage = "Apple Health is not available on this device."
      return
    }

    authorizationMessage = nil
    isWorking = true
    defer { isWorking = false }

    do {
      try await client.requestAuthorization(toShare: shareTypes)
      await refreshAuthorizationStatus()
      if !isConnected {
        authorizationMessage =
          "Allow workouts, routes and distance in Health settings to sync new workouts."
      }
    } catch {
      authorizationMessage = "Apple Health could not be connected. Try again."
    }
  }

  @discardableResult
  func sync(_ record: WorkoutRecord, in context: ModelContext) -> Task<Void, Never>? {
    let key = record.id
    guard isConnected, record.needsHealthSync == true,
      busyWorkoutIDs.insert(key).inserted
    else { return nil }
    return Task {
      defer { busyWorkoutIDs.remove(key) }
      do {
        let snapshot = try record.snapshot()
        let id = try await client.save(snapshot)
        record.healthKitWorkoutID = id
        record.needsHealthSync = false
        try context.save()
      } catch {
        record.healthKitWorkoutID = nil
        record.needsHealthSync = true
      }
    }
  }

  @discardableResult
  func syncPending(in context: ModelContext) -> [Task<Void, Never>] {
    guard isConnected else { return [] }
    let descriptor = FetchDescriptor<WorkoutRecord>(
      predicate: #Predicate { $0.needsHealthSync == true }
    )
    guard let pending = try? context.fetch(descriptor) else { return [] }
    return pending.compactMap { sync($0, in: context) }
  }

  func deleteWorkout(_ record: WorkoutRecord) async -> Bool {
    let key = record.id
    guard let reference = record.healthReference, busyWorkoutIDs.insert(key).inserted else {
      return false
    }
    defer { busyWorkoutIDs.remove(key) }
    await refreshAuthorizationStatus()
    guard isConnected else { return false }

    do {
      try await client.deleteWorkout(reference)
      record.clearHealthLink()
      return true
    } catch {
      return false
    }
  }

  private var shareTypes: Set<HKSampleType> {
    [
      HKObjectType.workoutType(),
      HKQuantityType(.distanceWalkingRunning),
      HKSeriesType.workoutRoute()
    ]
  }
}
