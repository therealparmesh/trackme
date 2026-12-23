import SwiftData
import SwiftUI
import UIKit

struct TrackView: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .largeTitle) private var distanceSize = 58
  @State private var reviewing = false
  @Environment(\.openURL) private var openURL
  @Environment(\.modelContext) private var modelContext
  @Environment(LocationTracker.self) private var tracker
  @Environment(HealthKitService.self) private var health
  @AppStorage(AppPreferenceKey.autoSyncHealth) private var autoSyncHealth = true
  @AppStorage(AppPreferenceKey.hapticControls) private var hapticControls = true
  let retryRecovery: () -> Void
  let onWorkoutSaved: () -> Void
  @State private var activeAlert: TrackAlert?

  var body: some View {
    Group {
      if tracker.state == .idle && !tracker.canRecordLocation {
        GeometryReader { proxy in
          ScrollView {
            permissionPanel.frame(minHeight: proxy.size.height, alignment: .center)
          }
          .scrollBounceBehavior(.basedOnSize)
        }
      } else if typeSize.isAccessibilitySize {
        ScrollView {
          VStack(spacing: 0) {
            LiveRouteMap(tracker: tracker)
              .frame(height: 280)
            trackingPanel
          }
        }
        .scrollBounceBehavior(.basedOnSize)
      } else {
        VStack(spacing: 0) {
          LiveRouteMap(tracker: tracker)
            .frame(minHeight: 240, maxHeight: .infinity)
          trackingPanel
        }
      }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      controls.padding(.horizontal, 20).padding(.vertical, 12).background(TokyoTheme.background)
    }
    .background(TokyoTheme.background.ignoresSafeArea())
    .toolbar(.hidden, for: .navigationBar)
    .alert(
      activeAlert?.title ?? "",
      isPresented: Binding(
        get: { activeAlert != nil },
        set: { if !$0 { activeAlert = nil } }
      ),
      presenting: activeAlert
    ) { alert in
      switch alert {
      case .discard:
        Button("Discard workout", role: .destructive, action: discardWorkout)
        Button("Keep paused", role: .cancel) {}
      case .saveFailure:
        Button("Try again") { Task { saveWorkout() } }
        Button("Keep paused", role: .cancel) {}
      }
    } message: { alert in
      Text(alert.message)
    }
    .confirmationDialog("Finish workout?", isPresented: $reviewing, titleVisibility: .visible) {
      if tracker.hasMeaningfulWorkout {
        Button("Save workout", action: saveWorkout)
      }
      if tracker.canRecordLocation { Button("Resume", action: togglePause) }
      Button("Discard workout", role: .destructive) { activeAlert = .discard }
      Button("Stay paused", role: .cancel) {}
    } message: {
      Text(
        tracker.hasMeaningfulWorkout
          ? "Recording is paused while you review."
          : "Record at least 20 meters to save this workout.")
    }
  }

  private var statusMessage: String? {
    tracker.storageWarning ?? tracker.recoveryMessage ?? tracker.errorMessage
  }

  private var permissionPanel: some View {
    VStack(alignment: .leading, spacing: 20) {
      Image(systemName: "point.topleft.down.to.point.bottomright.curvepath.fill")
        .font(.system(size: 28, weight: .semibold))
        .foregroundStyle(TokyoTheme.cyan)
        .frame(width: 60, height: 60)
        .tokyoCard()
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 8) {
        Text("Map your workout")
          .font(.largeTitle.bold())
          .foregroundStyle(TokyoTheme.primaryText)
        Text(
          statusMessage ?? "Use precise location to map your route and measure your pace."
        )
        .foregroundStyle(TokyoTheme.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
      }
      activityPicker
    }
    .padding(24)
  }

  private var trackingPanel: some View {
    VStack(spacing: 18) {
      if let message = statusMessage {
        Text(message)
          .font(.subheadline)
          .foregroundStyle(TokyoTheme.amber)
          .frame(maxWidth: .infinity, alignment: .leading)
          .fixedSize(horizontal: false, vertical: true)
      }
      if tracker.state == .idle { activityPicker }

      VStack(spacing: 16) {
        DistanceReadout(
          meters: tracker.distance,
          font: .system(size: distanceSize, weight: .bold, design: .rounded)
        )
        .frame(maxWidth: .infinity, alignment: .leading)

        Rectangle()
          .fill(TokyoTheme.raised)
          .frame(height: 1)

        let layout =
          typeSize.isAccessibilitySize
          ? AnyLayout(VStackLayout(spacing: 12))
          : AnyLayout(HStackLayout())
        layout {
          MetricCell.time(tracker.elapsed)
          MetricCell.pace(tracker.averagePace)
        }
      }
    }
    .padding(.horizontal, 22)
    .padding(.top, 14)
    .padding(.bottom, 12)
    .background(TokyoTheme.background)
  }

  private var activityPicker: some View {
    @Bindable var tracker = tracker
    return Picker("Activity", selection: $tracker.activity) {
      ForEach(ActivityKind.allCases) { activity in
        Text(activity.title).tag(activity)
      }
    }
    .pickerStyle(.segmented)
  }

  private var pauseTitle: String {
    if tracker.requiresLocationSettings { return "Open Settings" }
    if !tracker.canRecordLocation { return "Enable location" }
    return tracker.state == .tracking ? "Pause" : "Resume"
  }

  private var pauseIcon: String { tracker.state == .tracking ? "pause.fill" : "play.fill" }

  @ViewBuilder
  private var controls: some View {
    switch tracker.state {
    case .idle:
      if tracker.recoveryBlocked {
        Button(action: retryRecovery) {
          Label("Retry workout recovery", systemImage: "arrow.clockwise")
            .font(.headline)
            .labelStyle(WorkoutControlStyle(fill: TokyoTheme.cyan))
        }
      } else {
        StartWorkoutButton(
          tracker: tracker, action: startWorkout, openSettings: openLocationSettings)
      }
    case .tracking, .paused:
      let layout =
        typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(spacing: 8))
        : AnyLayout(HStackLayout(spacing: 10))
      layout {
        Button(action: togglePause) {
          Label(
            pauseTitle,
            systemImage: tracker.canRecordLocation ? pauseIcon : "location.fill"
          )
          .font(.subheadline.weight(.semibold))
          .labelStyle(
            WorkoutControlStyle(fill: TokyoTheme.raised, foreground: TokyoTheme.primaryText))
        }
        .disabled(tracker.isRequestingAuthorization)

        Button {
          if tracker.state == .tracking { tracker.pause() }
          reviewing = true
        } label: {
          Label("Finish", systemImage: "stop.fill")
            .font(.subheadline.weight(.bold))
            .labelStyle(WorkoutControlStyle(fill: TokyoTheme.magenta))
        }
        .accessibilityLabel("Finish workout")
      }
    }
  }
}

extension TrackView {
  private func startWorkout() {
    impact(.medium)
    tracker.start()
  }

  private func togglePause() {
    if tracker.requiresLocationSettings {
      openLocationSettings()
      return
    }
    impact(.light)
    if tracker.state == .tracking {
      tracker.pause()
    } else {
      tracker.resume()
    }
  }

  private func saveWorkout() {
    impact(.rigid)
    do {
      guard
        try tracker.finish(save: { snapshot in
          #if DEBUG
            if AppEnvironment.consumeTestSaveFailure() {
              throw CocoaError(.fileWriteOutOfSpace)
            }
          #endif
          let workout = try WorkoutRecord(snapshot: snapshot)
          let sync = autoSyncHealth && !AppEnvironment.isUITest
          try workout.save(in: modelContext, health: sync ? health : nil)
        }) != nil
      else { return }
      onWorkoutSaved()
    } catch {
      modelContext.rollback()
      activeAlert = .saveFailure
    }
  }

  private func discardWorkout() {
    impact(.light)
    tracker.discard()
  }

  private func openLocationSettings() {
    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
    openURL(url)
  }

  private func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
    guard hapticControls else { return }
    UIImpactFeedbackGenerator(style: style).impactOccurred()
  }
}

private enum TrackAlert: Equatable {
  case discard
  case saveFailure

  var title: String {
    switch self {
    case .discard: "Discard this workout?"
    case .saveFailure: "Could not save workout"
    }
  }

  var message: String {
    switch self {
    case .discard: "The route and workout will be permanently removed."
    case .saveFailure: "Your workout is paused. Check available storage and try again."
    }
  }
}
