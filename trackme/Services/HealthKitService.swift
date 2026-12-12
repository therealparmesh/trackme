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

    func authorizationStatus(for type: HKSampleType) -> HKAuthorizationStatus
    func requestAuthorization(toShare types: Set<HKSampleType>) async throws
    func save(_ snapshot: WorkoutSnapshot) async throws -> UUID
    func deleteWorkout(_ reference: HealthWorkoutReference) async throws
}

@MainActor
final class LiveHealthStoreClient: HealthStoreClient {
    private let store = HKHealthStore()

    var isHealthDataAvailable: Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    func authorizationStatus(for type: HKSampleType) -> HKAuthorizationStatus {
        store.authorizationStatus(for: type)
    }

    func requestAuthorization(toShare types: Set<HKSampleType>) async throws {
        try await store.requestAuthorization(toShare: types, read: [])
    }

    func save(_ snapshot: WorkoutSnapshot) async throws -> UUID {
        let identifier = snapshot.id.uuidString
        let segments = Self.routeSegments(for: snapshot)
        let workout: HKWorkout
        if let match = try await self.workout(for: .external(snapshot.id)) {
            workout = match
        } else {
            workout = try await createWorkout(snapshot, segments: segments)
        }

        // Resume an interrupted export without adding another workout or repeating completed segments.
        let routes = try await samples(
            of: HKSeriesType.workoutRoute(),
            predicate: HKQuery.predicateForObjects(from: workout))
        let segmentKey = "com.parmscript.trackme.segment"
        let completed = Set(routes.compactMap { $0.metadata?[segmentKey] as? String })
        for (index, locations) in segments.enumerated() {
            let key = "\(identifier)-\(index)"
            guard !completed.contains(key) else { continue }
            let builder = HKWorkoutRouteBuilder(healthStore: store, device: .local())
            try await builder.insertRouteData(locations)
            try await builder.finishRoute(with: workout, metadata: [segmentKey: key])
        }
        return workout.uuid
    }

    static func routeSegments(for snapshot: WorkoutSnapshot) -> [[CLLocation]] {
        snapshot.route.routeSegments.compactMap { segment in
            guard let first = segment.first, segment.count > 1 else { return nil }
            let end = snapshot.pauses.first { $0.endDate > first.timestamp }?.startDate ?? snapshot.endDate
            return segment.map { $0.location(endingBy: end) }
        }
    }

    private func createWorkout(_ snapshot: WorkoutSnapshot, segments: [[CLLocation]]) async throws -> HKWorkout {
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = snapshot.activity == .run ? .running : .walking
        configuration.locationType = .outdoor
        let builder = HKWorkoutBuilder(healthStore: store, configuration: configuration, device: .local())

        try await builder.beginCollection(at: snapshot.startDate)
        try await builder.addSamples(Self.distanceSamples(for: segments))
        let pauseEvents = snapshot.pauses.flatMap { pause in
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
        try await builder.addMetadata([
            HKMetadataKeyIndoorWorkout: false, HKMetadataKeyExternalUUID: snapshot.id.uuidString
        ])
        try await builder.endCollection(at: snapshot.endDate)
        guard let workout = try await builder.finishWorkout() else {
            throw HealthSyncError.workoutCreationFailed
        }
        return workout
    }

    static func distanceSamples(for segments: [[CLLocation]]) -> [HKQuantitySample] {
        let type = HKQuantityType(.distanceWalkingRunning)
        // HealthKit prorates cumulative samples across pauses. Sample each recorded segment separately.
        return segments.compactMap { segment in
            guard segment.count > 1, let first = segment.first, let last = segment.last else { return nil }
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

    func deleteWorkout(_ reference: HealthWorkoutReference) async throws {
        guard let workout = try await workout(for: reference) else { return }
        let workoutPredicate = HKQuery.predicateForObjects(from: workout)
        let distanceSamples = try await samples(
            of: HKQuantityType(.distanceWalkingRunning),
            predicate: workoutPredicate
        )
        let routes = try await samples(
            of: HKSeriesType.workoutRoute(),
            predicate: workoutPredicate
        )
        try await delete(distanceSamples + routes + [workout])
    }

    private func workout(for reference: HealthWorkoutReference) async throws -> HKWorkout? {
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
        return matches.first { $0.sourceRevision.source == .default() } as? HKWorkout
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

    private(set) var isConnected = false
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
        refreshAuthorizationStatus()
    }

    func refreshAuthorizationStatus() {
        let wasConnected = isConnected
        isConnected =
            isAvailable && shareTypes.allSatisfy { client.authorizationStatus(for: $0) == .sharingAuthorized }
        if isConnected != wasConnected {
            authorizationMessage = nil
        }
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
            refreshAuthorizationStatus()
            if isConnected {
                authorizationMessage = nil
            } else {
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
        refreshAuthorizationStatus()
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

    func deleteWorkout(_ record: WorkoutRecord) async -> Bool {
        let key = record.id
        guard let reference = record.healthReference, busyWorkoutIDs.insert(key).inserted else { return false }
        defer { busyWorkoutIDs.remove(key) }
        refreshAuthorizationStatus()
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
