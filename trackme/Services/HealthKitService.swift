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

enum HealthSyncError: Error {
  case workoutCreationFailed
  case deleteFailed
}

@MainActor
@Observable
final class HealthKitService {
  @ObservationIgnored private let client: HealthStoreClient
  @ObservationIgnored private var authorizationGeneration = 0
  @ObservationIgnored private var completedAuthorizationGeneration = 0
  @ObservationIgnored private var activeRefresh: (generation: Int, task: Task<Void, Never>)?

  private(set) var writeAccess: Bool?
  var isConnected: Bool { writeAccess == true }
  var hasCurrentAuthorization: Bool { writeAccess != nil && activeRefresh == nil }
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
    let generation = authorizationGeneration + 1
    authorizationGeneration = generation
    activeRefresh?.task.cancel()

    let task = Task { [weak self] in
      guard let self else { return }
      defer {
        if self.activeRefresh?.generation == generation {
          self.activeRefresh = nil
        }
      }
      let connected = await self.hasWriteAccess(for: generation)
      guard !Task.isCancelled, self.authorizationGeneration == generation else { return }
      self.completedAuthorizationGeneration = generation
      if self.writeAccess != connected {
        self.writeAccess = connected
      }
      if connected {
        self.authorizationMessage = nil
      }
    }
    activeRefresh = (generation, task)

    await withTaskCancellationHandler {
      await task.value
      while !Task.isCancelled, let current = activeRefresh, current.generation > generation {
        await current.task.value
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        guard let self, self.activeRefresh?.generation == generation else { return }
        task.cancel()
      }
    }

    if !Task.isCancelled, completedAuthorizationGeneration < generation {
      await refreshAuthorizationStatus()
    }
  }

  private func hasWriteAccess(for generation: Int) async -> Bool {
    guard isAvailable else { return false }
    for type in shareTypes {
      guard !Task.isCancelled, authorizationGeneration == generation else { return false }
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
        let id: UUID
        do {
          id = try await client.save(snapshot)
        } catch {
          await refreshAuthorizationStatus()
          throw error
        }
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
