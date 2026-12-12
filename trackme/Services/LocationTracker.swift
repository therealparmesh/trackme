import CoreLocation
import Foundation
import Observation

@MainActor
@Observable
final class LocationTracker: NSObject, @preconcurrency CLLocationManagerDelegate {
    enum State {
        case idle
        case tracking
        case paused
    }

    @ObservationIgnored let manager: LocationManagerClient
    @ObservationIgnored private let activeDraftStore: ActiveWorkoutDraftStoring
    var idleUpdatesEnabled = true
    var recoveryMessage: String?
    var storageWarning: String?
    var recoveryBlocked = false
    private var sessionID = UUID()
    @ObservationIgnored private var lastCheckpoint: Date?
    var lastAcceptedLocation: CLLocation?
    var lastReadyLocation: CLLocation?
    var lastRawLocationUpdateAt: Date?
    var lastTrackingFixAt: Date?
    var lastUsableLocationUpdateAt: Date?
    var routeAnchorNotBefore: Date?
    var startDate: Date?
    private var pausedAt: Date?
    private var pausedDuration: TimeInterval = 0
    private var pauses: [WorkoutPause] = []
    var gpsStatus: GPSStatus = .finding
    @ObservationIgnored private var clockTask: Task<Void, Never>?
    @ObservationIgnored var readinessTask: Task<Void, Never>?

    var state: State = .idle
    var activity: ActivityKind = .walk
    var elapsed: TimeInterval = 0
    var distance: Double = 0
    var route: [RoutePoint] = []
    var authorizationStatus: CLAuthorizationStatus = .notDetermined
    var hasPreciseLocation = true
    var isRequestingAuthorization = false
    var errorMessage: String?

    init(
        manager: LocationManagerClient = CLLocationManager(),
        activeDraftStore: ActiveWorkoutDraftStoring = FileActiveWorkoutDraftStore()
    ) {
        self.manager = manager
        self.activeDraftStore = activeDraftStore
        super.init()
        manager.delegate = self
        manager.activityType = .fitness
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        authorizationStatus = manager.authorizationStatus
        hasPreciseLocation = manager.accuracyAuthorization == .fullAccuracy
    }

    var averagePace: TimeInterval {
        MetricFormatter.averagePace(elapsed, distance: distance)
    }

    func setIdleUpdates(_ enabled: Bool) {
        idleUpdatesEnabled = enabled
        guard state == .idle else { return }
        if enabled {
            prepareForWorkout()
        } else {
            stopUpdates()
            lastReadyLocation = nil
            lastRawLocationUpdateAt = nil
            gpsStatus = .finding
        }
    }

    func prepareForWorkout() {
        guard state == .idle, idleUpdatesEnabled else { return }

        switch authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            guard hasPreciseLocation else {
                errorMessage = Self.preciseLocationMessage
                return
            }
            expireIdleReadinessIfNeeded()
            beginLocationUpdatesIfAuthorized(background: false)
        case .notDetermined:
            gpsStatus = .finding
        case .denied, .restricted:
            gpsStatus = .lost
            errorMessage = Self.locationAccessMessage
        @unknown default:
            gpsStatus = .finding
            errorMessage = "Your location is temporarily unavailable. Try again in a moment."
        }
    }

    private func requestLocationAccess() {
        guard authorizationStatus == .notDetermined, !isRequestingAuthorization else { return }
        isRequestingAuthorization = true
        manager.requestWhenInUseAuthorization()
    }

    func start() {
        guard state == .idle, idleUpdatesEnabled, !recoveryBlocked else { return }
        if authorizationStatus == .notDetermined {
            requestLocationAccess()
            return
        }
        guard isReadyToStart, let fix = lastReadyLocation else { return }
        clearSession()
        errorMessage = nil
        let now = Date.now
        sessionID = UUID()
        storageWarning = nil
        startDate = now
        lastUsableLocationUpdateAt = now
        append(fix, timestamp: now)
        beginTracking(signal: .ready)
    }

    func pause(now: Date = .now) {
        guard state == .tracking else { return }
        pausedAt = recordingDate(now)
        updateElapsed(at: now)
        state = .paused
        breakRouteForSignalGap()
        stopUpdates()
        saveActiveDraft()
    }

    func resume() {
        guard state == .paused else { return }
        guard canRecordLocation else {
            errorMessage = locationPermissionMessage
            requestLocationAccess()
            return
        }
        errorMessage = nil
        recoveryMessage = nil
        let resumedAt = Date.now
        if let pausedAt {
            guard resumedAt >= pausedAt else {
                recoveryMessage = "Check your iPhone clock before resuming, or finish the saved portion."
                return
            }
            pausedDuration += resumedAt.timeIntervalSince(pausedAt)
            pauses.append(WorkoutPause(startDate: pausedAt, endDate: resumedAt))
        }
        self.pausedAt = nil
        breakRouteForSignalGap(notBefore: resumedAt)
        lastUsableLocationUpdateAt = resumedAt
        beginTracking(signal: .finding)
    }

    private func beginTracking(signal: GPSStatus) {
        state = .tracking
        gpsStatus = signal
        beginLocationUpdatesIfAuthorized(background: true)
        startClock()
        saveActiveDraft()
    }

    func finish(save: (WorkoutSnapshot) throws -> Void) rethrows -> WorkoutSnapshot? {
        guard let startDate, state != .idle, hasMeaningfulWorkout else { return nil }
        let endDate = pausedAt ?? recordingDate(.now)

        let snapshot = WorkoutSnapshot(
            id: sessionID,
            activity: activity,
            startDate: startDate,
            endDate: endDate,
            duration: activeDuration(at: endDate),
            distance: distance,
            elevationGain: ElevationGainCalculator.totalGain(from: route),
            route: route,
            pauses: pauses
        )
        try save(snapshot)
        closeSession(saved: true)
        return snapshot
    }

    func discard() {
        closeSession(saved: false)
    }

    private func closeSession(saved: Bool) {
        do {
            try activeDraftStore.clear()
            storageWarning = nil
        } catch {
            if !saved && state == .tracking { pause() }
            storageWarning = saved ? "Workout saved. Its recovery file could not be removed."
                : "Could not discard the workout. Try again."
            if !saved { return }
        }
        recoveryMessage = nil
        if gpsStatus == .lost || gpsStatus == .weak { lastReadyLocation = nil }
        stopUpdates()
        state = .idle
        clearSession()
        errorMessage = nil
        if idleUpdatesEnabled {
            restoreIdleReadiness()
            prepareForWorkout()
        } else {
            lastReadyLocation = nil
            gpsStatus = .finding
        }
    }

    private func startClock() {
        clockTask?.cancel()
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
                guard let self else { return }
                let now = Date.now
                self.updateElapsed(at: now)
                self.refreshSignalTimeout(now: now)
            }
        }
    }

    // A wall-clock correction must not erase time already shown or invalidate a draft.
    private func recordingDate(_ date: Date) -> Date {
        guard let startDate else { return date }
        return max(date, startDate.addingTimeInterval(elapsed + pausedDuration))
    }

    private func updateElapsed(at date: Date) {
        elapsed = max(elapsed, activeDuration(at: date))
    }

    private func activeDuration(at date: Date) -> TimeInterval {
        guard let startDate else { return 0 }
        return max(0, (pausedAt ?? date).timeIntervalSince(startDate) - pausedDuration)
    }

    private func clearSession() {
        stopTimers()
        lastCheckpoint = nil
        lastAcceptedLocation = nil
        startDate = nil
        pausedAt = nil
        pausedDuration = 0
        pauses = []
        routeAnchorNotBefore = nil
        lastRawLocationUpdateAt = nil
        lastTrackingFixAt = nil
        lastUsableLocationUpdateAt = nil
        elapsed = 0
        distance = 0
        route = []
    }

    private func stopTimers() {
        clockTask?.cancel()
        clockTask = nil
        readinessTask?.cancel()
        readinessTask = nil
    }

    func stopUpdates() {
        stopTimers()
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        manager.showsBackgroundLocationIndicator = false
    }

    static let locationAccessMessage =
        "Allow location access while using trackme."
    static let preciseLocationMessage =
        "Turn on Precise Location for trackme."
}

extension LocationTracker {
    @discardableResult
    func restoreActiveWorkoutIfAvailable(
        now: Date = .now, alreadySaved: (UUID) throws -> Bool = { _ in false }
    ) -> Bool {
        guard state == .idle else { return false }
        recoveryBlocked = false
        storageWarning = nil
        let draft: ActiveWorkoutDraft
        do {
            guard let loaded = try activeDraftStore.load() else { return false }
            if let id = loaded.sessionID, try alreadySaved(id) {
                try activeDraftStore.clear()
                return false
            }
            try loaded.validate()
            draft = loaded
        } catch {
            recoveryBlocked = true
            storageWarning = "Could not open your last workout. Its recovery file is untouched."
            return false
        }
        apply(draft)
        switch draft.state {
        case .tracking:
            state = .tracking
            let checkpoint = draft.checkpoint
            if !canRecordLocation || checkpoint > now || GPSPointFilter.signalTimedOut(since: checkpoint, now: now) {
                recoveryMessage = "Recovered workout. Recording stopped at the last checkpoint."
                pause(now: checkpoint)
                return true
            }
            if GPSPointFilter.signalTimedOut(since: lastUsableLocationUpdateAt, now: now) {
                breakRouteForSignalGap(notBefore: now)
                lastUsableLocationUpdateAt = now
            } else if lastAcceptedLocation == nil {
                routeAnchorNotBefore = now
            }
            updateElapsed(at: now)
            beginTracking(signal: recoveredSignal)
            return true
        case .paused:
            stopUpdates()
            state = .paused
            gpsStatus = .weak
            updateElapsed(at: now)
        }

        saveActiveDraft()
        return true
    }

    private func apply(_ draft: ActiveWorkoutDraft) {
        sessionID = draft.sessionID ?? UUID()
        activity = draft.activity
        startDate = draft.startDate
        pausedAt = draft.pausedAt
        pausedDuration = draft.pausedDuration
        pauses = draft.pauses
        distance = draft.distance
        route = draft.route
        lastAcceptedLocation = draft.startsNewSegment ? nil : draft.route.last?.location
        lastReadyLocation = draft.lastReadyLocation?.location
        lastRawLocationUpdateAt = draft.lastRawLocationUpdateAt
        lastTrackingFixAt = draft.lastTrackingFixAt ?? draft.lastRawLocationUpdateAt
        lastUsableLocationUpdateAt = draft.lastUsableLocationUpdateAt
            ?? lastAcceptedLocation?.timestamp ?? lastReadyLocation?.timestamp
        routeAnchorNotBefore = nil
        errorMessage = locationPermissionMessage
    }

    func saveActiveDraft(checkpoint: Bool = false) {
        let date = Date.now
        if checkpoint, let lastCheckpoint, (0..<10).contains(date.timeIntervalSince(lastCheckpoint)) { return }
        guard let draft = activeDraft else { return }
        lastCheckpoint = date
        let warning = "Recovery unavailable. Keep the app open until you save your workout."
        if checkpoint {
            activeDraftStore.checkpoint(draft) { [weak self] saved in
                guard let self, self.lastCheckpoint == date, self.state == .tracking else { return }
                self.storageWarning = saved ? nil : warning
            }
        } else {
            do {
                try activeDraftStore.save(draft)
                storageWarning = nil
            } catch {
                lastCheckpoint = nil
                storageWarning = warning
            }
        }
    }

    private var activeDraft: ActiveWorkoutDraft? {
        guard let startDate, state != .idle else { return nil }
        return ActiveWorkoutDraft(
            state: state == .tracking ? .tracking : .paused,
            activity: activity,
            startDate: startDate,
            pausedAt: pausedAt,
            pausedDuration: pausedDuration,
            pauses: pauses,
            startsNewSegment: lastAcceptedLocation == nil,
            elapsed: elapsed,
            distance: distance,
            route: route,
            lastReadyLocation: lastReadyLocation.map {
                RoutePoint(location: $0, startsNewSegment: false)
            },
            lastRawLocationUpdateAt: lastRawLocationUpdateAt,
            lastTrackingFixAt: lastTrackingFixAt,
            lastUsableLocationUpdateAt: lastUsableLocationUpdateAt,
            sessionID: sessionID, checkpointDate: recordingDate(.now)
        )
    }
}
