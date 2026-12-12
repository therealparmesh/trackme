import Charts
import SwiftData
import SwiftUI

struct InsightsView: View {
    enum Range: String, CaseIterable, Identifiable {
        case week = "7 days"
        case month = "30 days"
        case quarter = "3 months"
        var id: String { rawValue }

        func cutoffDate(relativeTo date: Date, calendar: Calendar) -> Date {
            let day = calendar.startOfDay(for: date)
            switch self {
            case .week:
                return calendar.date(byAdding: .day, value: -6, to: day) ?? .distantPast
            case .month:
                return calendar.date(byAdding: .day, value: -29, to: day) ?? .distantPast
            case .quarter:
                let month = calendar.dateInterval(of: .month, for: day)?.start ?? day
                return calendar.date(byAdding: .month, value: -2, to: month) ?? .distantPast
            }
        }

        func bucketStart(for date: Date, calendar: Calendar) -> Date {
            switch self {
            case .week:
                return calendar.startOfDay(for: date)
            case .month:
                return calendar.dateInterval(of: .weekOfYear, for: date)?.start
                    ?? calendar.startOfDay(for: date)
            case .quarter:
                return calendar.dateInterval(of: .month, for: date)?.start
                    ?? calendar.startOfDay(for: date)
            }
        }

        func bucketStarts(relativeTo date: Date, calendar: Calendar) -> [Date] {
            let end = calendar.startOfDay(for: date)
            let cutoff = cutoffDate(relativeTo: end, calendar: calendar)

            switch self {
            case .week:
                return (0..<7).compactMap {
                    calendar.date(byAdding: .day, value: $0, to: cutoff)
                }
            case .month:
                var result: [Date] = []
                var cursor = bucketStart(for: cutoff, calendar: calendar)
                while cursor <= end {
                    result.append(cursor)
                    guard let next = calendar.date(byAdding: .weekOfYear, value: 1, to: cursor) else { break }
                    cursor = next
                }
                return result
            case .quarter:
                return (0..<3).compactMap {
                    calendar.date(byAdding: .month, value: $0, to: cutoff)
                }
            }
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
                        Text("All workouts").font(.title2.bold())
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
        let records = workouts.filter { (cutoff...now).contains($0.startDate) }
        let grouped = Dictionary(grouping: records) { range.bucketStart(for: $0.startDate, calendar: calendar) }
        let points = range.bucketStarts(relativeTo: now, calendar: calendar).map { date in
            DistancePoint(
                date: date, label: range.axisLabel(for: max(date, cutoff)),
                distance: grouped[date, default: []].reduce(0) { $0 + $1.distance })
        }
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout())
        return VStack(alignment: .leading, spacing: 16) {
            Text(
                cutoff.formatted(date: .abbreviated, time: .omitted) + " – "
                    + now.formatted(date: .abbreviated, time: .omitted)
            )
            .font(.subheadline).foregroundStyle(TokyoTheme.secondaryText)
            if records.isEmpty {
                Text("No workouts in this period. Choose a longer range or browse all workouts below.")
            } else {
                Text("\(MetricFormatter.distance(points.reduce(0) { $0 + $1.distance })) \(MetricFormatter.unit)")
                    .font(.largeTitle.bold().monospacedDigit())
                layout {
                    MetricCell(label: "Workouts", value: "\(records.count)")
                    MetricCell.time(records.reduce(0) { $0 + $1.duration })
                }
                SectionTitle(title: range.chartTitle)
                Chart(points) { point in
                    BarMark(
                        x: .value("Period", point.label),
                        y: .value(MetricFormatter.unit, point.distance / MetricFormatter.metersPerUnit)
                    )
                    .foregroundStyle(TokyoTheme.cyan)
                    .cornerRadius(3)
                }
                .chartYAxis { AxisMarks(position: .leading) }
                .frame(height: 160)
            }
        }
        .padding(16)
        .tokyoCard()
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
            Image(systemName: workout.activity.systemImage)
                .font(.title3)
                .foregroundStyle(workout.activity == .run ? TokyoTheme.magenta : TokyoTheme.cyan)
                .frame(width: 46, height: 46)
                .background(TokyoTheme.raised)
                .clipShape(Circle())

            VStack(alignment: .leading, spacing: 4) {
                Text(workout.activity.title)
                    .font(.headline)
                    .foregroundStyle(TokyoTheme.primaryText)
                if workout.needsHealthSync == true {
                    Text(health.busyWorkoutIDs.contains(workout.id) ? "Updating Health…" : "Health sync incomplete")
                        .font(.caption).foregroundStyle(TokyoTheme.amber)
                }
                Text(workout.startDate, format: .dateTime.year().month(.abbreviated).day().hour().minute())
                    .font(.caption)
                    .foregroundStyle(TokyoTheme.secondaryText)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text("\(MetricFormatter.distance(workout.distance)) \(MetricFormatter.unit)")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(TokyoTheme.primaryText)
                Text(MetricFormatter.duration(workout.duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(TokyoTheme.secondaryText)
            }
            Image(systemName: "chevron.right")
                .font(.caption.bold())
                .foregroundStyle(TokyoTheme.secondaryText)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}
