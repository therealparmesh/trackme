import CoreLocation
import HealthKit
import SwiftData
import XCTest

@testable import trackme

@MainActor
final class HealthKitSyncTests: XCTestCase {
  func testUnavailableHealthDoesNotPromptOrReportConnected() async {
    let client = FakeHealthStoreClient()
    client.isHealthDataAvailable = false
    client.authorizationStatus = .sharingAuthorized
    let service = HealthKitService(client: client)
    await service.refreshAuthorizationStatus()
    await service.requestAccess()
    XCTAssertFalse(service.isConnected)
    XCTAssertTrue(client.requestedTypes.isEmpty)
    XCTAssertNotNil(service.authorizationMessage)
  }

  func testHealthConnectionRequiresEveryShareType() async {
    let client = FakeHealthStoreClient()
    let service = HealthKitService(client: client)
    client.requestFails = true
    await service.requestAccess()
    XCTAssertFalse(service.isConnected)
    XCTAssertNotNil(service.authorizationMessage)

    client.requestFails = false
    client.deniedType = HKSeriesType.workoutRoute()
    await service.requestAccess()
    XCTAssertFalse(service.isConnected)
    XCTAssertNotNil(service.authorizationMessage)

    client.deniedType = nil
    await service.requestAccess()
    XCTAssertEqual(
      client.requestedTypes,
      [
        HKObjectType.workoutType(),
        HKSeriesType.workoutRoute(),
        HKQuantityType(.distanceWalkingRunning)
      ])
    XCTAssertTrue(service.isConnected)
    XCTAssertNil(service.authorizationMessage)

    for type in client.requestedTypes {
      client.deniedType = type
      await service.refreshAuthorizationStatus()
      XCTAssertFalse(service.isConnected)
      client.deniedType = nil
      await service.refreshAuthorizationStatus()
      XCTAssertTrue(service.isConnected)
    }
  }

  func testRouteSegmentsAndDistanceSamplesRespectPausesGapsAndTimestampBounds() {
    let start = Date(timeIntervalSinceReferenceDate: 100)
    let route = [
      (0.0, -2.0, true), (0.000_3, 21.0, false),
      (0.001_0, 40.0, true), (0.001_2, 50.0, false),
      (0.002_0, 75.0, true), (0.002_4, 95.0, false),
      (0.003_0, 89.0, true)
    ].map { latitude, offset, startsNewSegment in
      RoutePoint(
        location: CLLocation(latitude: latitude, longitude: 0),
        startsNewSegment: startsNewSegment,
        timestamp: start.addingTimeInterval(offset))
    }
    let snapshot = WorkoutSnapshot(
      activity: .walk,
      startDate: start,
      endDate: start.addingTimeInterval(90),
      duration: 75,
      distance: 99.52,
      elevationGain: 0,
      route: route,
      pauses: [
        WorkoutPause(
          startDate: start.addingTimeInterval(20), endDate: start.addingTimeInterval(35)),
        // Zero-duration and out-of-range pauses must be ignored.
        WorkoutPause(
          startDate: start.addingTimeInterval(60), endDate: start.addingTimeInterval(60)),
        WorkoutPause(
          startDate: start.addingTimeInterval(95), endDate: start.addingTimeInterval(100))
      ]
    )

    XCTAssertEqual(LiveHealthStoreClient.validPauses(for: snapshot).count, 1)

    let segments = LiveHealthStoreClient.routeSegments(for: snapshot)
    XCTAssertEqual(segments.map(\.count), [2, 2, 2])

    let samples = LiveHealthStoreClient.distanceSamples(for: segments)
    XCTAssertEqual(samples.map { $0.startDate.timeIntervalSince(start) }, [0, 40, 75])
    XCTAssertEqual(samples.map { $0.endDate.timeIntervalSince(start) }, [20, 50, 90])
    XCTAssertEqual(
      samples.reduce(0) { $0 + $1.quantity.doubleValue(for: .meter()) }, 99.52, accuracy: 0.2)
  }

  func testWorkoutMetadataIncludesElevationOnlyWhenAvailable() {
    let withElevation = makeSnapshot(elevationPoints: [100, 106, 112], elevationGain: 12)
    let metadata = LiveHealthStoreClient.workoutMetadata(for: withElevation)
    XCTAssertEqual(metadata[HKMetadataKeyIndoorWorkout] as? Bool, false)
    XCTAssertEqual(metadata[HKMetadataKeyExternalUUID] as? String, withElevation.id.uuidString)
    let ascended = metadata[HKMetadataKeyElevationAscended] as? HKQuantity
    XCTAssertEqual(ascended?.doubleValue(for: .meter()), 12)

    let withoutElevation = makeSnapshot(elevationPoints: [100, 106], elevationGain: 0)
    let plainMetadata = LiveHealthStoreClient.workoutMetadata(for: withoutElevation)
    XCTAssertNil(plainMetadata[HKMetadataKeyElevationAscended])
  }

  func testSavingBeforeTheFirstHealthCheckPersistsLocallyAndHonorsPermission() async throws {
    let container = try ModelContainer(
      for: WorkoutRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let context = container.mainContext
    for permission in [HKAuthorizationStatus.sharingAuthorized, .sharingDenied] {
      let client = FakeHealthStoreClient()
      client.authorizationStatus = permission
      let service = HealthKitService(client: client)
      let record = try WorkoutRecord(snapshot: makeSnapshot())
      let export = try record.save(in: context, health: service)

      let saved = try ModelContext(container).fetch(FetchDescriptor<WorkoutRecord>())
      XCTAssertTrue(saved.contains { $0.id == record.id })
      await export?.value
      XCTAssertEqual(client.exports.map(\.id), permission == .sharingAuthorized ? [record.id] : [])
      XCTAssertEqual(record.needsHealthSync, false)
      XCTAssertTrue(client.requestedTypes.isEmpty)
    }
  }

  func testDeletingBeforeTheFirstHealthCheckPreventsAnExport() async throws {
    let container = try ModelContainer(
      for: WorkoutRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let context = container.mainContext
    let client = FakeHealthStoreClient()
    client.authorizationStatus = .sharingAuthorized
    let service = HealthKitService(client: client)
    let record = try WorkoutRecord(snapshot: makeSnapshot())
    let export = try record.save(in: context, health: service)
    context.delete(record)
    try context.save()
    await export?.value
    XCTAssertTrue(client.exports.isEmpty)
  }

  func testInterruptedSyncReusesWorkoutIDAndBlocksConcurrentDelete() async throws {
    let container = try ModelContainer(
      for: WorkoutRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let context = container.mainContext
    let client = FakeHealthStoreClient()
    client.authorizationStatus = .sharingAuthorized
    client.saveFails = true
    let service = HealthKitService(client: client)
    await service.refreshAuthorizationStatus()

    let record = try WorkoutRecord(snapshot: makeSnapshot())
    let attempt = try XCTUnwrap(record.save(in: context, health: service))
    XCTAssertNil(service.sync(record, in: context))
    let deletedWhileBusy = await service.deleteWorkout(record)
    XCTAssertFalse(deletedWhileBusy)
    XCTAssertTrue(client.deletions.isEmpty)
    await attempt.value
    XCTAssertEqual(record.needsHealthSync, true)
    XCTAssertNil(record.healthKitWorkoutID)

    client.saveFails = false
    let retry = try XCTUnwrap(service.sync(record, in: context))
    await retry.value
    let persisted = try XCTUnwrap(
      ModelContext(container).fetch(FetchDescriptor<WorkoutRecord>()).first)
    XCTAssertEqual(persisted.healthKitWorkoutID, client.nextSaveID)
    XCTAssertEqual(persisted.needsHealthSync, false)
    XCTAssertEqual(client.exports.map(\.id), [record.id, record.id])
    XCTAssertNil(service.sync(record, in: context))
  }

  func testSyncPendingExportsOnlyReadablePendingWorkouts() async throws {
    let container = try ModelContainer(
      for: WorkoutRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let context = container.mainContext
    let client = FakeHealthStoreClient()
    client.authorizationStatus = .sharingAuthorized
    let service = HealthKitService(client: client)
    await service.refreshAuthorizationStatus()

    let pending = try WorkoutRecord(snapshot: makeSnapshot())
    pending.needsHealthSync = true
    let alreadySynced = try WorkoutRecord(snapshot: makeSnapshot())
    alreadySynced.healthKitWorkoutID = UUID()
    alreadySynced.needsHealthSync = false
    let localOnly = try WorkoutRecord(snapshot: makeSnapshot())
    try localOnly.save(in: context, health: nil)
    let missingRoute = try WorkoutRecord(snapshot: makeSnapshot())
    missingRoute.routeData = Data("[]".utf8)
    missingRoute.needsHealthSync = true

    context.insert(pending)
    context.insert(alreadySynced)
    context.insert(missingRoute)
    try context.save()

    for task in service.syncPending(in: context) { await task.value }

    XCTAssertEqual(client.exports.map(\.id), [pending.id])
    XCTAssertEqual(pending.healthKitWorkoutID, client.nextSaveID)
    XCTAssertEqual(pending.needsHealthSync, false)
    XCTAssertNil(localOnly.healthKitWorkoutID)
    XCTAssertEqual(missingRoute.needsHealthSync, true)
    XCTAssertNil(missingRoute.healthKitWorkoutID)
  }

  func testDeletionTargetsLinkedAndInterruptedExportsAndPreservesRetryOnError() async throws {
    let client = FakeHealthStoreClient()
    client.authorizationStatus = .sharingAuthorized
    let service = HealthKitService(client: client)
    let record = try WorkoutRecord(snapshot: makeSnapshot())
    let healthID = UUID()
    record.healthKitWorkoutID = healthID

    let deletedLinked = await service.deleteWorkout(record)
    XCTAssertTrue(deletedLinked)
    XCTAssertNil(record.healthReference)

    // Interrupted export uses external UUID; denied/failed delete keeps reference for retry.
    record.needsHealthSync = true
    client.authorizationStatus = .sharingDenied
    let denied = await service.deleteWorkout(record)
    XCTAssertFalse(denied)

    client.authorizationStatus = .sharingAuthorized
    client.deleteFails = true
    let failed = await service.deleteWorkout(record)
    XCTAssertFalse(failed)
    XCTAssertEqual(record.needsHealthSync, true)

    client.deleteFails = false
    let retried = await service.deleteWorkout(record)
    XCTAssertTrue(retried)
    XCTAssertNil(record.healthReference)

    // Local-only workout is not sent to HealthKit.
    let localOnly = await service.deleteWorkout(record)
    XCTAssertFalse(localOnly)
    XCTAssertEqual(
      client.deletions, [.linked(healthID), .external(record.id), .external(record.id)])
  }

  private func makeSnapshot(
    elevationPoints: [Double] = [0, 0], elevationGain: Double = 0
  ) -> WorkoutSnapshot {
    let start = Date(timeIntervalSince1970: 10_000)
    let route = elevationPoints.enumerated().map { index, altitude in
      RoutePoint(
        location: makeTestLocation(
          latitude: 41 + Double(index) * 0.001, altitude: altitude,
          timestamp: start.addingTimeInterval(Double(index * 10))),
        startsNewSegment: index == 0)
    }
    return WorkoutSnapshot(
      activity: .walk,
      startDate: start,
      endDate: start.addingTimeInterval(80),
      duration: 60,
      distance: 111,
      elevationGain: elevationGain,
      route: route,
      pauses: [
        WorkoutPause(startDate: start.addingTimeInterval(30), endDate: start.addingTimeInterval(50))
      ]
    )
  }
}

@MainActor
private final class FakeHealthStoreClient: HealthStoreClient {
  var isHealthDataAvailable = true
  var authorizationStatus: HKAuthorizationStatus = .notDetermined
  var nextSaveID = UUID()
  var requestedTypes: Set<HKSampleType> = []
  var deniedType: HKSampleType?
  var exports: [WorkoutSnapshot] = []
  var requestFails = false
  var saveFails = false
  var deletions: [HealthWorkoutReference] = []
  var deleteFails = false

  func authorizationStatus(for type: HKSampleType) -> HKAuthorizationStatus {
    type == deniedType ? .sharingDenied : authorizationStatus
  }

  func requestAuthorization(toShare types: Set<HKSampleType>) async throws {
    if requestFails { throw HealthSyncError.workoutCreationFailed }
    requestedTypes = types
    authorizationStatus = .sharingAuthorized
  }

  func save(_ snapshot: WorkoutSnapshot) async throws -> UUID {
    exports.append(snapshot)
    if saveFails { throw HealthSyncError.workoutCreationFailed }
    return nextSaveID
  }

  func deleteWorkout(_ reference: HealthWorkoutReference) async throws {
    deletions.append(reference)
    if deleteFails { throw HealthSyncError.deleteFailed }
  }
}
