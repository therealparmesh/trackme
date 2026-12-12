import CoreLocation
import HealthKit
import SwiftData
import XCTest

@testable import trackme

final class TrackmeCoreTests: XCTestCase {
    func testDistanceUsesLocalUnits() {
        let metric = Locale.current.measurementSystem == .metric
        let expected = metric ? 5.0 : 3.11
        XCTAssertEqual(MetricFormatter.unit, metric ? "km" : "mi")
        XCTAssertEqual(MetricFormatter.distance(5_000), expected.formatted(.number.precision(.fractionLength(2))))
        XCTAssertEqual(
            MetricFormatter.averagePace(1_500, distance: 5_000), metric ? 300 : 482.8032, accuracy: 0.001)
    }

    func testDurationFormatting() {
        XCTAssertEqual(MetricFormatter.duration(3_661), "1:01:01")
        XCTAssertEqual(MetricFormatter.duration(65), "01:05")
    }

    func testPaceFormatting() {
        XCTAssertEqual(MetricFormatter.pace(615), "10:15")
        XCTAssertEqual(MetricFormatter.pace(0), "--:--")
    }

    @MainActor
    func testOnlyExplicitStartRequestsPermissionAndCannotPromptTwice() {
        let manager = SignalTestLocationManager()
        let tracker = LocationTracker(manager: manager, activeDraftStore: InMemoryActiveWorkoutDraftStore())
        tracker.prepareForWorkout()
        XCTAssertEqual(manager.authorizationRequests, 0)
        tracker.start()
        tracker.start()
        XCTAssertEqual(manager.authorizationRequests, 1)
        XCTAssertTrue(tracker.isRequestingAuthorization)

        tracker.updateAuthorization(.denied, precise: false)
        XCTAssertTrue(tracker.requiresLocationSettings)
        XCTAssertFalse(tracker.isRequestingAuthorization)
        XCTAssertEqual(manager.startUpdatingLocationCalls, 0)

        tracker.updateAuthorization(.authorizedWhenInUse, precise: true)
        XCTAssertEqual(manager.startUpdatingLocationCalls, 1)
        XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
        XCTAssertEqual(tracker.gpsStatus, .finding)
        XCTAssertNil(tracker.errorMessage)
    }

    @MainActor
    func testMapFocusIgnoresStaleReadyFix() {
        let manager = SignalTestLocationManager()
        manager.authorizationStatus = .authorizedWhenInUse
        let tracker = LocationTracker(manager: manager, activeDraftStore: InMemoryActiveWorkoutDraftStore())
        tracker.lastReadyLocation = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 41, longitude: -87),
            altitude: 0,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            timestamp: .now.addingTimeInterval(-120)
        )

        XCTAssertNil(tracker.mapFocusLocation)
    }

    @MainActor
    func testUnavailableHealthDoesNotPromptOrReportConnected() async {
        let client = FakeHealthStoreClient()
        client.isHealthDataAvailable = false
        client.authorizationStatus = .sharingAuthorized
        let service = HealthKitService(client: client)
        await service.requestAccess()
        XCTAssertFalse(service.isConnected)
        XCTAssertTrue(client.requestedTypes.isEmpty)
        XCTAssertNotNil(service.authorizationMessage)
    }

    @MainActor
    func testHealthConnectionRequiresEveryExportType() async {
        let client = FakeHealthStoreClient()
        let service = HealthKitService(client: client)
        await service.requestAccess()
        XCTAssertEqual(
            client.requestedTypes,
            [
                HKObjectType.workoutType(), HKSeriesType.workoutRoute(), HKQuantityType(.distanceWalkingRunning)
            ])
        XCTAssertTrue(service.isConnected)
        client.deniedType = HKSeriesType.workoutRoute()
        service.refreshAuthorizationStatus()
        XCTAssertFalse(service.isConnected)
    }

    @MainActor
    func testHealthDistanceSamplesExcludePausesAndGPSGaps() {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let route = [
            (0.0, 0.0, true), (0.0003, 21.0, false),
            (0.0010, 40.0, true), (0.0012, 50.0, false),
            (0.0020, 75.0, true), (0.0024, 85.0, false),
            (0.0030, 89.0, true)
        ].map { latitude, offset, startsNewSegment in
            RoutePoint(
                location: CLLocation(latitude: latitude, longitude: 0),
                startsNewSegment: startsNewSegment,
                timestamp: start.addingTimeInterval(offset)
            )
        }
        let snapshot = WorkoutSnapshot(
            activity: .walk, startDate: start, endDate: start.addingTimeInterval(90),
            duration: 75, distance: 99.52, elevationGain: 0, route: route,
            pauses: [WorkoutPause(startDate: start.addingTimeInterval(20), endDate: start.addingTimeInterval(35))]
        )

        let segments = LiveHealthStoreClient.routeSegments(for: snapshot)
        XCTAssertEqual(segments.map(\.count), [2, 2, 2])
        XCTAssertEqual(segments.first?.last?.timestamp, start.addingTimeInterval(20))
        let samples = LiveHealthStoreClient.distanceSamples(for: segments)
        XCTAssertEqual(samples.map { $0.startDate.timeIntervalSince(start) }, [0, 40, 75])
        XCTAssertEqual(samples.map { $0.endDate.timeIntervalSince(start) }, [20, 50, 85])
        XCTAssertEqual(samples.reduce(0) { $0 + $1.quantity.doubleValue(for: .meter()) }, 99.52, accuracy: 0.2)
    }

    @MainActor
    func testHealthDeletionTargetsLinkedAndInterruptedExportsOnly() async throws {
        let client = FakeHealthStoreClient()
        client.authorizationStatus = .sharingAuthorized
        let health = HealthKitService(client: client)
        let record = try WorkoutRecord(snapshot: snapshot())
        let id = UUID()
        record.healthKitWorkoutID = id
        let linked = await health.deleteWorkout(record)
        XCTAssertTrue(linked)
        XCTAssertNil(record.healthKitWorkoutID)

        record.needsHealthSync = true
        let pending = await health.deleteWorkout(record)
        XCTAssertTrue(pending)
        XCTAssertEqual(record.needsHealthSync, false)
        let localOnly = await health.deleteWorkout(record)
        XCTAssertFalse(localOnly)
        XCTAssertEqual(client.deletions, [.linked(id), .external(record.id)])
    }

    @MainActor
    func testHealthDeletionPreservesRetryAfterRevocationOrFailure() async throws {
        let client = FakeHealthStoreClient()
        let health = HealthKitService(client: client)
        let record = try WorkoutRecord(snapshot: snapshot())
        record.needsHealthSync = true
        client.authorizationStatus = .sharingDenied
        let denied = await health.deleteWorkout(record)
        XCTAssertFalse(denied)
        XCTAssertTrue(client.deletions.isEmpty)

        client.authorizationStatus = .sharingAuthorized
        client.deleteFails = true
        let failed = await health.deleteWorkout(record)
        XCTAssertFalse(failed)
        XCTAssertEqual(client.deletions, [.external(record.id)])
        XCTAssertEqual(record.needsHealthSync, true)
        client.deleteFails = false
        let retried = await health.deleteWorkout(record)
        XCTAssertTrue(retried)
        XCTAssertNil(record.healthReference)
    }

    func testInvalidStoredCoordinatesCannotReachMapsOrHealth() throws {
        let record = try WorkoutRecord(snapshot: snapshot())
        record.routeData = try JSONEncoder().encode([
            routePoint(latitude: 41, startsNewSegment: true),
            routePoint(latitude: 100, startsNewSegment: false)
        ])
        XCTAssertTrue(record.route.isEmpty)
        XCTAssertThrowsError(try record.snapshot())
    }

    func testUnavailableSensorReadingsDoNotPreventRouteStorage() throws {
        let fix = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 41, longitude: -87),
            altitude: .nan, horizontalAccuracy: 4, verticalAccuracy: .nan,
            course: .nan, courseAccuracy: .nan, speed: .nan, speedAccuracy: .nan, timestamp: .now
        )
        let data = try JSONEncoder().encode(RoutePoint(location: fix, startsNewSegment: true))
        let saved = try JSONDecoder().decode(RoutePoint.self, from: data).location
        XCTAssertEqual(saved.coordinate.latitude, 41)
        XCTAssertLessThan(saved.verticalAccuracy, 0)
        XCTAssertLessThan(saved.speed, 0)
        XCTAssertLessThan(saved.course, 0)
    }

    func testInsightRangesIncludeCurrentPeriod() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let date = try XCTUnwrap(
            calendar.date(
                from: DateComponents(
                    year: 2026,
                    month: 6,
                    day: 14,
                    hour: 12
                )))

        XCTAssertEqual(
            InsightsView.Range.week.cutoffDate(relativeTo: date, calendar: calendar),
            calendar.date(from: DateComponents(year: 2026, month: 6, day: 8))
        )
        XCTAssertEqual(
            InsightsView.Range.month.cutoffDate(relativeTo: date, calendar: calendar),
            calendar.date(from: DateComponents(year: 2026, month: 5, day: 16))
        )
        XCTAssertEqual(
            InsightsView.Range.quarter.cutoffDate(relativeTo: date, calendar: calendar),
            calendar.date(from: DateComponents(year: 2026, month: 4, day: 1))
        )
    }

    func testInsightRangesGenerateCompleteTimelines() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        calendar.firstWeekday = 1
        let date = try XCTUnwrap(
            calendar.date(
                from: DateComponents(
                    year: 2026,
                    month: 6,
                    day: 14,
                    hour: 12
                )))

        let week = InsightsView.Range.week.bucketStarts(relativeTo: date, calendar: calendar)
        let month = InsightsView.Range.month.bucketStarts(relativeTo: date, calendar: calendar)
        let quarter = InsightsView.Range.quarter.bucketStarts(relativeTo: date, calendar: calendar)

        XCTAssertEqual(week.count, 7)
        XCTAssertEqual(month.count, 6)
        XCTAssertEqual(quarter.count, 3)
        XCTAssertEqual(
            quarter.first,
            calendar.date(from: DateComponents(year: 2026, month: 4, day: 1))
        )
        XCTAssertEqual(
            quarter.last,
            calendar.date(from: DateComponents(year: 2026, month: 6, day: 1))
        )
    }

    private func routePoint(latitude: Double, startsNewSegment: Bool) -> RoutePoint {
        RoutePoint(
            location: CLLocation(latitude: latitude, longitude: -87),
            startsNewSegment: startsNewSegment
        )
    }

    private func snapshot() -> WorkoutSnapshot {
        let start = Date(timeIntervalSince1970: 10_000)
        return WorkoutSnapshot(
            activity: .walk,
            startDate: start,
            endDate: start.addingTimeInterval(80),
            duration: 60,
            distance: 111,
            elevationGain: 2,
            route: [
                RoutePoint(
                    location: CLLocation(latitude: 41, longitude: -87),
                    startsNewSegment: true, timestamp: start),
                RoutePoint(
                    location: CLLocation(latitude: 41.001, longitude: -87),
                    startsNewSegment: false, timestamp: start.addingTimeInterval(30))
            ],
            pauses: [WorkoutPause(startDate: start.addingTimeInterval(30), endDate: start.addingTimeInterval(50))]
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
    var saveFails = false
    var deletions: [HealthWorkoutReference] = []
    var deleteFails = false

    func authorizationStatus(for type: HKSampleType) -> HKAuthorizationStatus {
        type == deniedType ? .sharingDenied : authorizationStatus
    }

    func requestAuthorization(toShare types: Set<HKSampleType>) async throws {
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

extension TrackmeCoreTests {
    @MainActor
    func testInterruptedSyncCanRetryWithoutConcurrentExports() async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: WorkoutRecord.self, configurations: config)
        let context = container.mainContext
        let client = FakeHealthStoreClient()
        client.authorizationStatus = .sharingAuthorized
        client.saveFails = true
        let service = HealthKitService(client: client)
        let record = try WorkoutRecord(snapshot: snapshot())
        record.needsHealthSync = true
        context.insert(record)
        try context.save()

        let attempt = try XCTUnwrap(service.sync(record, in: context))
        XCTAssertNil(service.sync(record, in: context))
        let deleted = await service.deleteWorkout(record)
        XCTAssertFalse(deleted)
        XCTAssertTrue(client.deletions.isEmpty)
        await attempt.value
        XCTAssertEqual(client.exports.count, 1)
        XCTAssertTrue(record.needsHealthSync == true)
        XCTAssertNil(record.healthKitWorkoutID)

        client.saveFails = false
        let retry = try XCTUnwrap(service.sync(record, in: context))
        await retry.value
        let saved = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<WorkoutRecord>()).first)
        XCTAssertEqual(saved.healthKitWorkoutID, client.nextSaveID)
        XCTAssertFalse(saved.needsHealthSync == true)
        XCTAssertEqual(client.exports.map(\.id), [record.id, record.id])
        let exported = try XCTUnwrap(client.exports.last)
        XCTAssertEqual(exported.pauses.first?.endDate, Date(timeIntervalSince1970: 10_050))
        XCTAssertEqual(exported.endDate, Date(timeIntervalSince1970: 10_080))
        XCTAssertEqual(exported.route.map(\.latitude), [41, 41.001])
        XCTAssertNil(service.sync(record, in: context))
    }
}

private enum OriginalSchema {
    @Model
    final class WorkoutRecord {
        var id: UUID
        var activityRawValue: String
        var startDate: Date
        var duration: TimeInterval
        var distance: Double
        var elevationGain: Double
        var healthKitWorkoutUUIDString: String?
        @Attribute(.externalStorage) var routeData: Data

        init(id: UUID, routeData: Data) {
            self.id = id
            self.routeData = routeData
            activityRawValue = "walk"
            startDate = .now
            duration = 123
            distance = 150
            elevationGain = 2
        }
    }
}

extension TrackmeCoreTests {
    @MainActor
    func testOriginalHistoryMigratesWithRouteIntact() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = ModelConfiguration(url: directory.appendingPathComponent("test.store"))
        let id = UUID()
        let data = try JSONEncoder().encode([routePoint(latitude: 41, startsNewSegment: true)])
        do {
            let old = try ModelContainer(for: OriginalSchema.WorkoutRecord.self, configurations: config)
            old.mainContext.insert(OriginalSchema.WorkoutRecord(id: id, routeData: data))
            try old.mainContext.save()
        }
        let current = try ModelContainer(for: WorkoutRecord.self, configurations: config)
        let record = try XCTUnwrap(current.mainContext.fetch(FetchDescriptor<WorkoutRecord>()).first)
        XCTAssertEqual(record.id, id)
        XCTAssertEqual(record.route.first?.latitude, 41)
        XCTAssertEqual(record.distance, 150)
        XCTAssertNil(record.needsHealthSync)
    }
}
