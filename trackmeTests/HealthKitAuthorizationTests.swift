import HealthKit
import SwiftData
import XCTest

@testable import trackme

@MainActor
final class HealthKitAuthorizationTests: XCTestCase {
  func testStaleConcurrentAuthorizationRefreshDoesNotOverwriteNewerStatus() async {
    let client = FakeHealthStoreClient()
    client.authorizationStatus = .sharingDenied
    let service = HealthKitService(client: client)

    let staleGate = AsyncGate()
    var callCount = 0
    client.onAuthorizationStatus = { type in
      callCount += 1
      if callCount == 1 {
        await staleGate.wait()
        return .sharingDenied
      }
      return type == client.deniedType ? .sharingDenied : client.authorizationStatus
    }

    let staleRefresh = Task { await service.refreshAuthorizationStatus() }
    await staleGate.waitUntilWaiting()
    await service.requestAccess()
    XCTAssertTrue(service.isConnected)
    staleGate.resume()
    await staleRefresh.value
    XCTAssertTrue(service.isConnected)
    XCTAssertTrue(service.hasCurrentAuthorization)
  }

  func testSupersededRefreshWaitsForNewerPermissionCheck() async {
    let client = FakeHealthStoreClient()
    client.authorizationStatus = .sharingAuthorized
    let service = HealthKitService(client: client)
    await service.refreshAuthorizationStatus()

    let supersededGate = AsyncGate()
    let freshGate = AsyncGate()
    client.onAuthorizationStatus = { type in
      if client.authorizationStatus == .sharingAuthorized {
        await supersededGate.wait()
        return .sharingAuthorized
      }
      await freshGate.wait()
      return type == client.deniedType ? .sharingDenied : client.authorizationStatus
    }

    let firstCheck = Task { await service.refreshAuthorizationStatus() }
    await supersededGate.waitUntilWaiting()
    client.authorizationStatus = .sharingDenied
    let secondCheck = Task { await service.refreshAuthorizationStatus() }
    await freshGate.waitUntilWaiting()

    supersededGate.resume()
    await Task.yield()
    XCTAssertFalse(service.hasCurrentAuthorization)
    freshGate.resume()
    await firstCheck.value
    await secondCheck.value
    XCTAssertFalse(service.isConnected)
    XCTAssertTrue(service.hasCurrentAuthorization)
  }

  func testSlowInitialAuthorizationRefreshDoesNotClearRequestAccessError() async {
    let client = FakeHealthStoreClient()
    client.authorizationStatus = .sharingDenied
    client.requestFails = true
    let service = HealthKitService(client: client)

    let gate = AsyncGate()
    client.onAuthorizationStatus = { _ in
      await gate.wait()
      return .sharingDenied
    }

    let initialRefresh = Task { await service.refreshAuthorizationStatus() }
    await gate.waitUntilWaiting()

    await service.requestAccess()
    let message = service.authorizationMessage
    XCTAssertNotNil(message)

    gate.resume()
    await initialRefresh.value
    XCTAssertEqual(service.writeAccess, false)
    XCTAssertEqual(service.authorizationMessage, message)
  }

  func testSavingDuringRefreshSyncsWhenPermissionWasGranted() async throws {
    let container = try ModelContainer(
      for: WorkoutRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let context = container.mainContext
    let client = FakeHealthStoreClient()
    client.authorizationStatus = .sharingDenied
    let service = HealthKitService(client: client)
    await service.refreshAuthorizationStatus()

    let foregroundGate = AsyncGate()
    var calls = 0
    client.onAuthorizationStatus = { _ in
      calls += 1
      if calls == 1 { await foregroundGate.wait() }
      return .sharingAuthorized
    }

    let foregroundRefresh = Task { await service.refreshAuthorizationStatus() }
    await foregroundGate.waitUntilWaiting()
    XCTAssertFalse(service.hasCurrentAuthorization)

    let record = try WorkoutRecord(snapshot: makeHealthTestSnapshot())
    let export = try XCTUnwrap(record.save(in: context, health: service))
    await export.value
    foregroundGate.resume()
    await foregroundRefresh.value

    XCTAssertEqual(client.exports.map(\.id), [record.id])
    XCTAssertEqual(record.healthKitWorkoutID, client.nextSaveID)
    XCTAssertEqual(record.needsHealthSync, false)
  }

  func testSavingDuringRefreshSkipsSyncWhenPermissionWasRevoked() async throws {
    let container = try ModelContainer(
      for: WorkoutRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let context = container.mainContext
    let client = FakeHealthStoreClient()
    client.authorizationStatus = .sharingAuthorized
    let service = HealthKitService(client: client)
    await service.refreshAuthorizationStatus()

    let foregroundGate = AsyncGate()
    var calls = 0
    client.onAuthorizationStatus = { _ in
      calls += 1
      if calls == 1 { await foregroundGate.wait() }
      return .sharingDenied
    }

    let foregroundRefresh = Task { await service.refreshAuthorizationStatus() }
    await foregroundGate.waitUntilWaiting()

    let record = try WorkoutRecord(snapshot: makeHealthTestSnapshot())
    let export = try XCTUnwrap(record.save(in: context, health: service))
    await export.value
    foregroundGate.resume()
    await foregroundRefresh.value

    XCTAssertTrue(client.exports.isEmpty)
    XCTAssertNil(record.healthKitWorkoutID)
    XCTAssertEqual(record.needsHealthSync, false)
    XCTAssertFalse(service.isConnected)
  }

  func testCancelledSupersedingRefreshStillResolvesActiveCaller() async {
    let client = FakeHealthStoreClient()
    client.authorizationStatus = .sharingAuthorized
    let service = HealthKitService(client: client)
    await service.refreshAuthorizationStatus()
    XCTAssertTrue(service.isConnected)

    let firstGate = AsyncGate()
    let secondGate = AsyncGate()
    var calls = 0
    client.authorizationStatus = .sharingDenied
    client.onAuthorizationStatus = { _ in
      calls += 1
      let call = calls
      if call == 1 {
        await firstGate.wait()
      } else if call == 2 {
        await secondGate.wait()
      }
      return client.authorizationStatus
    }

    let activeCaller = Task { await service.refreshAuthorizationStatus() }
    await firstGate.waitUntilWaiting()

    let cancelledCaller = Task { await service.refreshAuthorizationStatus() }
    await secondGate.waitUntilWaiting()

    cancelledCaller.cancel()
    firstGate.resume()
    await Task.yield()
    XCTAssertFalse(service.hasCurrentAuthorization)

    secondGate.resume()
    await cancelledCaller.value
    await activeCaller.value

    XCTAssertFalse(service.isConnected)
    XCTAssertTrue(service.hasCurrentAuthorization)
    XCTAssertEqual(calls, 2)
  }

  func testPreCancelledRefreshDoesNotDisruptInFlightRefresh() async {
    let client = FakeHealthStoreClient()
    client.authorizationStatus = .sharingAuthorized
    let service = HealthKitService(client: client)

    let gate = AsyncGate()
    var calls = 0
    client.onAuthorizationStatus = { _ in
      calls += 1
      if calls == 1 { await gate.wait() }
      return .sharingAuthorized
    }

    let activeCaller = Task { await service.refreshAuthorizationStatus() }
    await gate.waitUntilWaiting()

    let cancelledBeforeRefresh = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      await service.refreshAuthorizationStatus()
    }
    await cancelledBeforeRefresh.value

    XCTAssertFalse(service.hasCurrentAuthorization)
    XCTAssertEqual(calls, 1)

    gate.resume()
    await activeCaller.value

    XCTAssertTrue(service.isConnected)
    XCTAssertTrue(service.hasCurrentAuthorization)
    XCTAssertEqual(calls, 3)
  }

  func testSuspendedSyncBlocksDeleteAndRefreshesRevokedAuth() async throws {
    let container = try ModelContainer(
      for: WorkoutRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let context = container.mainContext
    let client = FakeHealthStoreClient()
    client.authorizationStatus = .sharingAuthorized
    let service = HealthKitService(client: client)
    await service.refreshAuthorizationStatus()

    let saveGate = AsyncGate()
    client.onSave = {
      await saveGate.wait()
      throw HealthSyncError.workoutCreationFailed
    }

    let record = try WorkoutRecord(snapshot: makeHealthTestSnapshot())
    let syncTask = try XCTUnwrap(record.save(in: context, health: service))
    await saveGate.waitUntilWaiting()

    XCTAssertTrue(service.busyWorkoutIDs.contains(record.id))
    XCTAssertNil(service.sync(record, in: context))
    let deletedWhileSuspended = await service.deleteWorkout(record)
    XCTAssertFalse(deletedWhileSuspended)
    XCTAssertTrue(client.deletions.isEmpty)

    client.authorizationStatus = .sharingDenied
    saveGate.resume()
    await syncTask.value

    XCTAssertFalse(service.isConnected)
    XCTAssertEqual(record.needsHealthSync, true)
    XCTAssertNil(record.healthKitWorkoutID)
  }
}
