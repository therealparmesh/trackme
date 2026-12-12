import SwiftData
import SwiftUI

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var context
    @State private var tracker: LocationTracker = {
        #if DEBUG
            if AppEnvironment.isUITest {
                do {
                    return LocationTracker(activeDraftStore: try AppEnvironment.testDraftStore())
                } catch {
                    fatalError("Cannot set up test workout: \(error)")
                }
            }
        #endif
        return LocationTracker()
    }()
    @State private var health = HealthKitService()
    @State private var showRecoveryError = false
    @State private var selectedTab: AppTab = .track

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                TrackView(retryRecovery: restore) {
                    selectedTab = .history
                }
            }
            .tabItem { AppTab.track.label }
            .tag(AppTab.track)

            NavigationStack {
                InsightsView { selectedTab = .track }
            }
            .tabItem { AppTab.history.label }
            .tag(AppTab.history)

            NavigationStack {
                SettingsView()
            }
            .tabItem { AppTab.settings.label }
            .tag(AppTab.settings)
        }
        .tint(TokyoTheme.cyan)
        .environment(tracker)
        .environment(health)
        .task {
            guard !AppEnvironment.isRunningTests || AppEnvironment.isUITest else { return }
            restore()
        }
        .onChange(of: selectedTab) { updateLocation() }
        .onChange(of: scenePhase) {
            if scenePhase == .active { health.refreshAuthorizationStatus() }
            if scenePhase == .background { tracker.saveActiveDraft() }
            updateLocation()
        }
        .alert("Workout recovery unavailable", isPresented: $showRecoveryError) {
            Button("Keep file", role: .cancel) {}
            Button("Discard recovery file", role: .destructive) {
                tracker.discard()
                restore()
            }
        } message: {
            Text(
                "Your last workout could not be opened. Retry before starting a new one, or discard it permanently."
            )
        }
    }

    private func restore() {
        tracker.restoreActiveWorkoutIfAvailable { id in
            var query = FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.id == id })
            query.fetchLimit = 1
            return try !context.fetch(query).isEmpty
        }
        showRecoveryError = tracker.recoveryBlocked
        updateLocation()
    }

    private func updateLocation() {
        tracker.setIdleUpdates(selectedTab == .track && scenePhase == .active)
    }
}
