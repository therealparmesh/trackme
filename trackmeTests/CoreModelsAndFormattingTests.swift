import CoreLocation
import SwiftData
import XCTest

@testable import trackme

final class CoreModelsAndFormattingTests: XCTestCase {
  func testMetricFormatterDistanceDurationAndPace() throws {
    let metric = Locale.current.measurementSystem == .metric
    XCTAssertEqual(MetricFormatter.unit, metric ? "km" : "mi")
    let displayed = try Double(MetricFormatter.distance(5_006), format: .number)
    XCTAssertEqual(displayed, metric ? 5.01 : 3.11, accuracy: 0.0001)
    XCTAssertEqual(
      MetricFormatter.averagePace(1_500, distance: 5_000), metric ? 300 : 482.8032, accuracy: 0.001)
    XCTAssertEqual(MetricFormatter.duration(3_661), "1:01:01")
    XCTAssertEqual(MetricFormatter.duration(65), "01:05")
    XCTAssertEqual(MetricFormatter.pace(615), "10:15")
    XCTAssertEqual(MetricFormatter.pace(0), "--:--")
  }

  func testInvalidCoordinatesBlockMapAndHealthExport() throws {
    let start = Date(timeIntervalSince1970: 10_000)
    let snapshot = WorkoutSnapshot(
      activity: .walk, startDate: start, endDate: start.addingTimeInterval(60),
      duration: 60, distance: 111, elevationGain: 0, route: [], pauses: [])
    let record = try WorkoutRecord(snapshot: snapshot)
    record.routeData = try JSONEncoder().encode([
      RoutePoint(location: CLLocation(latitude: 41, longitude: -87), startsNewSegment: true),
      RoutePoint(location: CLLocation(latitude: 100, longitude: -87), startsNewSegment: false)
    ])
    XCTAssertTrue(record.route.isEmpty)
    XCTAssertThrowsError(try record.snapshot())
  }

  func testNonfiniteSensorValuesCanBeSavedWithoutInventingMeasurements() throws {
    let nanFix = CLLocation(
      coordinate: CLLocationCoordinate2D(latitude: 41, longitude: -87),
      altitude: .nan, horizontalAccuracy: 4, verticalAccuracy: .nan,
      course: .nan, courseAccuracy: .nan, speed: .nan, speedAccuracy: .nan, timestamp: .now)
    let data = try JSONEncoder().encode(RoutePoint(location: nanFix, startsNewSegment: true))
    let decoded = try JSONDecoder().decode(RoutePoint.self, from: data).location
    XCTAssertEqual(decoded.coordinate.latitude, 41)
    XCTAssertLessThan(decoded.verticalAccuracy, 0)
    XCTAssertLessThan(decoded.speed, 0)
    XCTAssertLessThan(decoded.course, 0)
  }

  func testInsightRangesCutoffsAndTimelines() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
    calendar.firstWeekday = 1
    let date = try XCTUnwrap(
      calendar.date(from: DateComponents(year: 2026, month: 6, day: 14, hour: 12)))

    XCTAssertEqual(
      InsightsView.Range.week.cutoffDate(relativeTo: date, calendar: calendar),
      calendar.date(from: DateComponents(year: 2026, month: 6, day: 8)))
    XCTAssertEqual(
      InsightsView.Range.month.cutoffDate(relativeTo: date, calendar: calendar),
      calendar.date(from: DateComponents(year: 2026, month: 5, day: 16)))
    XCTAssertEqual(
      InsightsView.Range.quarter.cutoffDate(relativeTo: date, calendar: calendar),
      calendar.date(from: DateComponents(year: 2026, month: 4, day: 1)))

    XCTAssertEqual(
      InsightsView.Range.week.bucketStarts(relativeTo: date, calendar: calendar).count, 7)
    XCTAssertEqual(
      InsightsView.Range.month.bucketStarts(relativeTo: date, calendar: calendar).count, 6)
    let quarter = InsightsView.Range.quarter.bucketStarts(relativeTo: date, calendar: calendar)
    XCTAssertEqual(quarter.count, 3)
    XCTAssertEqual(quarter.first, calendar.date(from: DateComponents(year: 2026, month: 4, day: 1)))
    XCTAssertEqual(quarter.last, calendar.date(from: DateComponents(year: 2026, month: 6, day: 1)))
  }

  func testHistoryPeriodsUseLocalBoundariesWhenClocksChangeAtMidnight() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Santiago"))
    calendar.firstWeekday = 1
    // Midnight was skipped on Sunday, September 6. The following days start at midnight.
    func noon(_ day: Int) throws -> Date {
      try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 9, day: day, hour: 12)))
    }
    let week = InsightsView.Range.week
    let days = week.bucketStarts(relativeTo: try noon(12), calendar: calendar)
    XCTAssertEqual(days, try (6...12).map { calendar.startOfDay(for: try noon($0)) })
    XCTAssertEqual(
      week.cutoffDate(relativeTo: try noon(6), calendar: calendar),
      calendar.date(from: DateComponents(year: 2026, month: 8, day: 31)))

    let month = InsightsView.Range.month
    let weeks = month.bucketStarts(relativeTo: try noon(13), calendar: calendar)
    XCTAssertEqual(weeks.last, calendar.startOfDay(for: try noon(13)))
  }

  @MainActor
  func testOriginalHistoryMigratesWithRouteIntact() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let config = ModelConfiguration(url: directory.appendingPathComponent("test.store"))
    let id = UUID()
    let data = try JSONEncoder().encode([
      RoutePoint(location: CLLocation(latitude: 41, longitude: -87), startsNewSegment: true)
    ])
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
