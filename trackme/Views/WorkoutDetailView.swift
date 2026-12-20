import SwiftData
import SwiftUI

struct WorkoutDetailView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.modelContext) private var modelContext
  @Environment(HealthKitService.self) private var health
  let workout: WorkoutRecord
  @State private var route: [RoutePoint]?
  @State private var hasElevation = false
  @State private var isConfirmingDelete = false
  @State private var isDeleting = false
  @State private var retriedSync = false
  @State private var isShowingDeleteError = false
  @State private var deleteErrorMessage = "The workout is still in your history. Try again."

  var body: some View {
    ZStack {
      TokyoTheme.background.ignoresSafeArea()
      ScrollView {
        VStack(alignment: .leading, spacing: 22) {
          if let route {
            WorkoutRouteMap(route: route, height: 260)
          } else {
            ProgressView().frame(height: 260)
          }
          healthStatusSection

          VStack(alignment: .leading, spacing: 4) {
            Text(workout.startDate, format: .dateTime.weekday(.wide).month(.wide).day().year())
              .font(.title2.weight(.semibold))
              .foregroundStyle(TokyoTheme.primaryText)
            Text(workout.startDate, format: .dateTime.hour().minute())
              .font(.subheadline)
              .foregroundStyle(TokyoTheme.secondaryText)
          }

          WorkoutMetricsCard(
            distance: workout.distance,
            duration: workout.duration,
            averagePace: workout.averagePace,
            elevationGain: hasElevation ? workout.elevationGain : nil
          )
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 40)
      }
    }
    .task(id: workout.id) {
      let points = workout.route
      hasElevation = ElevationGainCalculator.hasElevation(points)
      route = points
    }
    .navigationTitle(workout.activity.title)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar(.hidden, for: .tabBar)
    .toolbarColorScheme(.dark, for: .navigationBar)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button("Delete workout", systemImage: "trash", role: .destructive) {
          isConfirmingDelete = true
        }
        .labelStyle(.iconOnly)
        .disabled(isDeleting || health.busyWorkoutIDs.contains(workout.id))
      }
    }
    .alert("Delete this workout?", isPresented: $isConfirmingDelete) {
      if workout.healthReference != nil && (health.isConnected || health.writeAccess == nil) {
        Button("Delete from both", role: .destructive) { deleteWorkout(includingHealth: true) }
      }
      Button("Delete only from trackme", role: .destructive) {
        deleteWorkout(includingHealth: false)
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(deleteConfirmationMessage)
    }
    .alert("Could not delete workout", isPresented: $isShowingDeleteError) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(deleteErrorMessage)
    }
  }

  @ViewBuilder
  private var healthStatusSection: some View {
    if workout.needsHealthSync == true {
      VStack(alignment: .leading, spacing: 10) {
        if health.busyWorkoutIDs.contains(workout.id) {
          ProgressView("Updating Apple Health")
            .tint(TokyoTheme.cyan)
            .foregroundStyle(TokyoTheme.primaryText)
        } else if let route, !route.hasRouteLeg {
          Text("Health sync is unavailable because the saved route could not be read.")
            .font(.subheadline)
            .foregroundStyle(TokyoTheme.secondaryText)
        } else if health.isConnected {
          if retriedSync {
            Text("Sync failed. Your workout is still saved on this iPhone.")
              .font(.subheadline)
              .foregroundStyle(TokyoTheme.amber)
          }
          Button {
            retriedSync = health.sync(workout, in: modelContext) != nil
          } label: {
            Label("Retry incomplete Health sync", systemImage: "arrow.clockwise")
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(TokyoTheme.background)
              .padding(.horizontal, 16)
              .padding(.vertical, 10)
              .background(TokyoTheme.cyan, in: Capsule())
          }
        } else if health.writeAccess == nil {
          ProgressView("Checking Apple Health")
            .tint(TokyoTheme.cyan)
            .foregroundStyle(TokyoTheme.primaryText)
        } else {
          Text("Connect Apple Health in Settings to retry this incomplete sync.")
            .font(.subheadline)
            .foregroundStyle(TokyoTheme.secondaryText)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(14)
      .tokyoCard()
    } else if workout.healthKitWorkoutID != nil {
      HStack(spacing: 8) {
        Image(systemName: "heart.fill")
          .foregroundStyle(TokyoTheme.cyan)
        Text("Saved to Apple Health")
          .font(.subheadline.weight(.medium))
          .foregroundStyle(TokyoTheme.primaryText)
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 9)
      .tokyoCard()
    }
  }

  private var deleteConfirmationMessage: String {
    if workout.healthReference != nil {
      return
        "Deleting only from trackme leaves any Apple Health data in place. This cannot be undone."
    }
    return "This removes the workout and route from trackme. It cannot be undone."
  }

  private func deleteWorkout(includingHealth: Bool) {
    guard !isDeleting, !health.busyWorkoutIDs.contains(workout.id) else { return }
    isDeleting = true
    Task {
      defer { isDeleting = false }
      if includingHealth, !(await health.deleteWorkout(workout)) {
        deleteErrorMessage =
          health.isConnected
          ? "Could not remove the workout from Apple Health. Your local copy is still saved."
          : "Reconnect Apple Health to remove this workout from Health."
        isShowingDeleteError = true
        return
      }

      modelContext.delete(workout)
      do {
        try modelContext.save()
        dismiss()
      } catch {
        modelContext.rollback()
        deleteErrorMessage =
          includingHealth
          ? restoreAfterHealthDeletion()
          : "The workout is still in your history. Try again."
        isShowingDeleteError = true
      }
    }
  }

  // A SwiftData rollback restores the old link, but can't undo the Health deletion.
  private func restoreAfterHealthDeletion() -> String {
    workout.clearHealthLink()
    do {
      try modelContext.save()
      return "Removed from Health. The local workout could not be deleted. Try again."
    } catch {
      return "Removed from Health. Local sync status may be outdated."
    }
  }
}
