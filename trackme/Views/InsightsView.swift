import Charts
import SwiftData
import SwiftUI

struct InsightsView: View {
  enum Range: String, CaseIterable, Identifiable {
    case week = "7 days"
    case month = "30 days"
    case quarter = "3 months"
    var id: String { rawValue }

    private var bucket: Calendar.Component {
      switch self {
      case .week: .day
      case .month: .weekOfYear
      case .quarter: .month
      }
    }

    func cutoffDate(relativeTo date: Date, calendar: Calendar) -> Date {
      switch self {
      case .week, .month:
        let days = self == .week ? 7 : 30
        let first = calendar.date(byAdding: .day, value: 1 - days, to: date) ?? date
        return calendar.startOfDay(for: first)
      case .quarter:
        let first = calendar.date(byAdding: .month, value: -2, to: date) ?? date
        return bucketStart(for: first, calendar: calendar)
      }
    }

    func bucketStart(for date: Date, calendar: Calendar) -> Date {
      calendar.dateInterval(of: bucket, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    func bucketStarts(relativeTo date: Date, calendar: Calendar) -> [Date] {
      var cursor = cutoffDate(relativeTo: date, calendar: calendar)
      var starts: [Date] = []
      // Use each local boundary, since a daylight-saving transition can skip midnight.
      while cursor <= date, let interval = calendar.dateInterval(of: bucket, for: cursor) {
        starts.append(interval.start)
        cursor = interval.end
      }
      return starts
    }

    func axisLabel(for date: Date) -> String {
      switch self {
      case .week:
        return date.formatted(.dateTime.weekday(.abbreviated))
      case .month:
        return date.formatted(.dateTime.month(.abbreviated).day())
      case .quarter:
        return date.formatted(.dateTime.month(.abbreviated))
      }
    }

    var accessibilityLabel: String {
      switch self {
      case .week: "Past 7 days"
      case .month: "Past 30 days"
      case .quarter: "Past 3 months"
      }
    }

    var chartTitle: String {
      switch self {
      case .week: "Distance by day"
      case .month: "Distance by week"
      case .quarter: "Distance by month"
      }
    }
  }

  let onTrack: () -> Void
  @Environment(\.dynamicTypeSize) private var size
  @Environment(\.scenePhase) private var phase
  @State private var now = Date.now
  @Query(sort: \WorkoutRecord.startDate, order: .reverse) private var workouts: [WorkoutRecord]
  @State private var range: Range = .week

  var body: some View {
    Group {
      if workouts.isEmpty {
        ContentUnavailableView {
          Label("No workouts yet", systemImage: "figure.walk")
        } description: {
          Text("Record a walk or run to see your route and progress here.")
        } actions: {
          Button("Go to Track", action: onTrack)
        }
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 16) {
            Picker("Distance over time", selection: $range) {
              ForEach(Range.allCases) { item in
                Text(item.rawValue).tag(item).accessibilityLabel(item.accessibilityLabel)
              }
            }
            .pickerStyle(.segmented)
            summary
            Text("All workouts")
              .font(.title2.bold())
              .foregroundStyle(TokyoTheme.primaryText)
              .padding(.top, 4)
            ForEach(workouts) { workout in
              NavigationLink {
                WorkoutDetailView(workout: workout)
              } label: {
                WorkoutRow(workout: workout)
              }
              .buttonStyle(.plain)
              .accessibilityIdentifier("workout-row")
            }
          }
          .padding(20)
        }
      }
    }
    .background(TokyoTheme.background.ignoresSafeArea())
    .navigationTitle("History")
    .onAppear { now = .now }
    .onChange(of: phase) { if phase == .active { now = .now } }
    .onChange(of: workouts.first?.id) { now = .now }
    .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in now = .now }
  }

  private var summary: some View {
    let calendar = Calendar.current
    let cutoff = range.cutoffDate(relativeTo: now, calendar: calendar)
    let records = workouts.prefix { $0.startDate >= cutoff }.filter { $0.startDate <= now }
    let distances = records.reduce(into: [Date: Double]()) { totals, workout in
      let date = range.bucketStart(for: workout.startDate, calendar: calendar)
      totals[date, default: 0] += workout.distance
    }
    let points = range.bucketStarts(relativeTo: now, calendar: calendar).map { date in
      DistancePoint(
        date: date, label: range.axisLabel(for: max(date, cutoff)),
        distance: distances[date, default: 0])
    }
    let layout =
      size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout())
    return VStack(alignment: .leading, spacing: 16) {
      Text(
        cutoff.formatted(date: .abbreviated, time: .omitted) + " – "
          + now.formatted(date: .abbreviated, time: .omitted)
      )
      .font(.subheadline).foregroundStyle(TokyoTheme.secondaryText)
      if records.isEmpty {
        Text("No workouts in this period. Choose a longer range or browse all workouts below.")
          .font(.subheadline)
          .foregroundStyle(TokyoTheme.secondaryText)
      } else {
        DistanceReadout(meters: records.reduce(0) { $0 + $1.distance })
        layout {
          MetricCell(label: "Workouts", value: "\(records.count)")
          MetricCell.time(records.reduce(0) { $0 + $1.duration })
        }
        Rectangle()
          .fill(TokyoTheme.raised)
          .frame(height: 1)
        SectionTitle(title: range.chartTitle)
        distanceChart(points)
      }
    }
    .padding(16)
    .tokyoCard()
  }

  @ViewBuilder
  private func distanceChart(_ points: [DistancePoint]) -> some View {
    if size.isAccessibilitySize {
      ForEach(points) { point in
        let value = MetricFormatter.distance(point.distance)
        MetricCell(
          label: point.label, value: "\(value) \(MetricFormatter.unit)",
          spoken: "\(value) \(MetricFormatter.spokenUnit)")
      }
    } else {
      Chart(points) { point in
        BarMark(
          x: .value("Period", point.label),
          y: .value(MetricFormatter.unit, point.distance / MetricFormatter.metersPerUnit)
        )
        .foregroundStyle(TokyoTheme.cyan)
        .cornerRadius(6)
      }
      .chartXAxis {
        AxisMarks { _ in
          AxisValueLabel(collisionResolution: .greedy(minimumSpacing: 4))
            .foregroundStyle(TokyoTheme.secondaryText)
        }
      }
      .chartYAxis {
        AxisMarks(position: .leading) { _ in
          AxisGridLine()
            .foregroundStyle(TokyoTheme.raised)
          AxisValueLabel()
            .foregroundStyle(TokyoTheme.secondaryText)
        }
      }
      .frame(height: 160)
    }
  }
}

private struct DistancePoint: Identifiable {
  let date: Date
  let label: String
  let distance: Double
  var id: Date { date }
}

private struct WorkoutRow: View {
  let workout: WorkoutRecord
  @Environment(HealthKitService.self) private var health
  @Environment(\.dynamicTypeSize) private var size

  var body: some View {
    let layout =
      size.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading))
      : AnyLayout(HStackLayout(spacing: 14))
    layout {
      if !size.isAccessibilitySize {
        Image(systemName: workout.activity.systemImage)
          .font(.title3)
          .foregroundStyle(workout.activity == .run ? TokyoTheme.magenta : TokyoTheme.cyan)
          .frame(width: 46, height: 46)
          .background(TokyoTheme.raised)
          .clipShape(Circle())
          .accessibilityHidden(true)
      }

      VStack(alignment: .leading, spacing: 4) {
        Text(workout.activity.title)
          .font(.headline)
          .foregroundStyle(TokyoTheme.primaryText)
        if workout.needsHealthSync == true {
          Text(
            health.busyWorkoutIDs.contains(workout.id)
              ? "Updating Health…" : "Health sync incomplete"
          )
          .font(.caption).foregroundStyle(TokyoTheme.amber)
        }
        Text(workout.startDate, format: .dateTime.year().month(.abbreviated).day().hour().minute())
          .font(.caption)
          .foregroundStyle(TokyoTheme.secondaryText)
      }
      if !size.isAccessibilitySize { Spacer() }
      VStack(alignment: size.isAccessibilitySize ? .leading : .trailing, spacing: 4) {
        Text("\(MetricFormatter.distance(workout.distance)) \(MetricFormatter.unit)")
          .font(.system(.headline, design: .rounded, weight: .semibold))
          .monospacedDigit()
          .foregroundStyle(TokyoTheme.primaryText)
        Text(MetricFormatter.duration(workout.duration))
          .font(.caption.monospacedDigit())
          .foregroundStyle(TokyoTheme.secondaryText)
      }
      if !size.isAccessibilitySize {
        Image(systemName: "chevron.right")
          .font(.caption.bold())
          .foregroundStyle(TokyoTheme.secondaryText)
          .accessibilityHidden(true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .tokyoCard()
    .contentShape(Rectangle())
  }
}
