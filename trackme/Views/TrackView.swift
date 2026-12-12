import MapKit
import SwiftData
import SwiftUI
import UIKit

struct TrackView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var distanceSize = 56
    @State private var reviewing = false
    @Environment(\.openURL) private var openURL
    @Environment(\.modelContext) private var modelContext
    @Environment(LocationTracker.self) private var tracker
    @Environment(HealthKitService.self) private var health
    @AppStorage(AppPreferenceKey.autoSyncHealth) private var autoSyncHealth = true
    @AppStorage(AppPreferenceKey.hapticControls) private var hapticControls = true
    let retryRecovery: () -> Void
    let onWorkoutSaved: () -> Void
    @State private var camera: MapCameraPosition = .userLocation(followsHeading: false, fallback: .automatic)
    @State private var mapFollowsUser = true
    @State private var trackAlert: TrackAlert?

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                if tracker.state == .idle && !tracker.canRecordLocation {
                    permissionPanel.frame(minHeight: proxy.size.height)
                } else {
                    VStack(spacing: 0) {
                        LiveRouteMap(camera: $camera, tracker: tracker, recenter: recenterMap)
                            .frame(height: min(440, max(160, proxy.size.height - 250)))
                        trackingPanel
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            controls.padding(.horizontal, 20).padding(.vertical, 10).background(TokyoTheme.background)
        }
        .background(TokyoTheme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .alert(item: $trackAlert, content: alert)
        .confirmationDialog("Finish workout?", isPresented: $reviewing, titleVisibility: .visible) {
            if tracker.hasMeaningfulWorkout {
                Button("Save workout", action: saveWorkout)
            }
            if tracker.canRecordLocation { Button("Resume", action: togglePause) }
            Button("Discard workout", role: .destructive) { trackAlert = .discard }
            Button("Stay paused", role: .cancel) {}
        } message: {
            Text(
                tracker.hasMeaningfulWorkout
                    ? "Recording is paused while you review."
                    : "Record at least 20 meters to save this workout.")
        }
        .onChange(of: tracker.lastReadyLocation?.timestamp) {
            if tracker.state == .idle { followMapIfNeeded() }
        }
        .onChange(of: tracker.route.count) {
            followMapIfNeeded()
        }
        .onChange(of: tracker.state) { oldState, state in
            guard oldState != .tracking, state == .tracking else { return }
            recenterMap()
        }
        .onChange(of: camera.positionedByUser) {
            if camera.positionedByUser {
                mapFollowsUser = false
            }
        }
    }

    private var permissionPanel: some View {
        VStack(alignment: .leading, spacing: 20) {
            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath.fill")
                .font(.largeTitle)
                .foregroundStyle(TokyoTheme.cyan)
                .accessibilityHidden(true)
            Text("Map your workout")
                .font(.largeTitle.bold())
            Text(tracker.errorMessage ?? "Use precise location to map your route and measure your pace.")
                .foregroundStyle(TokyoTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            activityPicker
        }
        .padding(24)
    }

    private var trackingPanel: some View {
        VStack(spacing: 22) {
            if let message = tracker.storageWarning ?? tracker.recoveryMessage ?? tracker.errorMessage {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(TokyoTheme.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if tracker.state == .idle { activityPicker }

            VStack(spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text(MetricFormatter.distance(tracker.distance))
                        .font(.system(size: distanceSize, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(TokyoTheme.primaryText)
                    Text(MetricFormatter.unit)
                        .font(.caption.weight(.bold))
                        .tracking(1.5)
                        .foregroundStyle(TokyoTheme.secondaryText)
                    Spacer()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Distance")
                .accessibilityValue("\(MetricFormatter.distance(tracker.distance)) \(MetricFormatter.spokenUnit)")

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
        .padding(.top, 20)
        .padding(.bottom, 16)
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
                Button("Retry workout recovery", action: retryRecovery)
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(TokyoTheme.background)
            } else {
                StartWorkoutButton(tracker: tracker, action: startWorkout, openSettings: openLocationSettings)
            }
        case .tracking, .paused:
            let layout =
                typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 8))
                : AnyLayout(HStackLayout(spacing: 10))
            layout {
                Button(action: tracker.requiresLocationSettings ? openLocationSettings : togglePause) {
                    Label(
                        pauseTitle,
                        systemImage: tracker.canRecordLocation ? pauseIcon : "location.fill"
                    )
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 56)
                    .background(TokyoTheme.raised)
                    .foregroundStyle(TokyoTheme.primaryText)
                    .clipShape(Capsule())
                }
                .disabled(tracker.isRequestingAuthorization)

                Button {
                    if tracker.state == .tracking { tracker.pause() }
                    reviewing = true
                } label: {
                    Label("Finish", systemImage: "stop.fill")
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 56)
                        .background(TokyoTheme.magenta)
                        .foregroundStyle(TokyoTheme.background)
                        .clipShape(Capsule())
                }
                .accessibilityLabel("Finish workout")
            }
        }
    }
}

extension TrackView {
    private func recenterMap() {
        mapFollowsUser = true
        moveMapToCurrentFocus()
    }

    private func followMapIfNeeded() {
        guard mapFollowsUser else { return }
        moveMapToCurrentFocus()
    }

    private func moveMapToCurrentFocus() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
            camera = TrackMapCamera.position(focusing: tracker.mapFocusLocation)
        }
    }

    private func startWorkout() {
        impact(.medium)
        tracker.start()
    }

    private func togglePause() {
        impact(.light)
        if tracker.state == .tracking {
            tracker.pause()
        } else {
            tracker.resume()
        }
    }

    private func saveWorkout() {
        impact(.rigid)
        health.refreshAuthorizationStatus()
        var record: WorkoutRecord?
        do {
            guard
                try tracker.finish(save: { snapshot in
                    let workout = try WorkoutRecord(snapshot: snapshot)
                    workout.needsHealthSync = !AppEnvironment.isUITest && autoSyncHealth && health.isConnected
                    modelContext.insert(workout)
                    try modelContext.save()
                    record = workout
                }) != nil, let record
            else { return }

            if record.needsHealthSync == true { health.sync(record, in: modelContext) }
            onWorkoutSaved()
        } catch {
            modelContext.rollback()
            trackAlert = .saveFailure
        }
    }

    private func discardWorkout() {
        impact(.light)
        tracker.discard()
        recenterMap()
    }

    private func openLocationSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }

    private func alert(for alert: TrackAlert) -> Alert {
        switch alert {
        case .discard:
            Alert(
                title: Text("Discard this workout?"),
                message: Text("The route and workout will be permanently removed."),
                primaryButton: .cancel(Text("Keep paused")),
                secondaryButton: .destructive(Text("Discard workout"), action: discardWorkout)
            )
        case .saveFailure:
            Alert(
                title: Text("Could not save workout"),
                message: Text("Your workout is paused. Check available storage and try again."),
                primaryButton: .default(Text("Try again"), action: saveWorkout),
                secondaryButton: .cancel(Text("Keep paused"))
            )
        }
    }

    private func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        guard hapticControls else { return }
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }
}
