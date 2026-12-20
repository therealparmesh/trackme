import CoreLocation
import HealthKit

@testable import trackme

@MainActor
final class AsyncGate {
  private var isResumed = false
  private var waitContinuation: CheckedContinuation<Void, Never>?
  private var waiterEnteredContinuation: CheckedContinuation<Void, Never>?
  private var isWaiting = false

  func wait() async {
    if isResumed { return }
    isWaiting = true
    waiterEnteredContinuation?.resume()
    waiterEnteredContinuation = nil
    await withCheckedContinuation { continuation in
      waitContinuation = continuation
    }
  }

  func waitUntilWaiting() async {
    if isWaiting || isResumed { return }
    await withCheckedContinuation { continuation in
      waiterEnteredContinuation = continuation
    }
  }

  func resume() {
    isResumed = true
    waitContinuation?.resume()
    waitContinuation = nil
    waiterEnteredContinuation?.resume()
    waiterEnteredContinuation = nil
  }
}

@MainActor
final class FakeHealthStoreClient: HealthStoreClient {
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
  var onAuthorizationStatus: ((HKSampleType) async -> HKAuthorizationStatus)?
  var onSave: (() async throws -> Void)?

  func authorizationStatus(for type: HKSampleType) async -> HKAuthorizationStatus {
    if let onAuthorizationStatus {
      return await onAuthorizationStatus(type)
    }
    return type == deniedType ? .sharingDenied : authorizationStatus
  }

  func requestAuthorization(toShare types: Set<HKSampleType>) async throws {
    if requestFails { throw HealthSyncError.workoutCreationFailed }
    requestedTypes = types
    authorizationStatus = .sharingAuthorized
  }

  func save(_ snapshot: WorkoutSnapshot) async throws -> UUID {
    exports.append(snapshot)
    if let onSave {
      try await onSave()
    }
    if saveFails { throw HealthSyncError.workoutCreationFailed }
    return nextSaveID
  }

  func deleteWorkout(_ reference: HealthWorkoutReference) async throws {
    deletions.append(reference)
    if deleteFails { throw HealthSyncError.deleteFailed }
  }
}

func makeHealthTestSnapshot(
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
