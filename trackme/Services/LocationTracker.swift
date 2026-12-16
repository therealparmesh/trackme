import CoreLocation
import Foundation
import Observation

enum GPSStatus: Equatable {
  case finding, ready, weak, lost
}

@MainActor
@Observable
final class LocationTracker: NSObject, @preconcurrency CLLocationManagerDelegate {
  enum State {
    case idle
    case tracking
    case paused
  }

  static let locationAccessMessage = "Allow location access while using trackme."
  static let preciseLocationMessage = "Turn on Precise Location for trackme."

  @ObservationIgnored let manager: LocationManagerClient
  @ObservationIgnored let activeDraftStore: ActiveWorkoutDraftStoring
  @ObservationIgnored let now: () -> Date

  var activity: ActivityKind = .walk
  var state: State = .idle
  var elapsed: TimeInterval = 0
  var distance: Double = 0
  var route: [RoutePoint] = []
  var gpsStatus: GPSStatus = .finding
  var idleUpdatesEnabled = true
  var isRequestingAuthorization = false
  var errorMessage: String?
  var recoveryMessage: String?
  var storageWarning: String?
  var recoveryBlocked = false
  var lastReadyLocation: CLLocation?

  var authorizationStatus: CLAuthorizationStatus = .notDetermined
  var hasPreciseLocation = true
  var sessionID = UUID()
  var startDate: Date?
  var pausedAt: Date?
  var pausedDuration: TimeInterval = 0
  var pauses: [WorkoutPause] = []
  var lastAcceptedLocation: CLLocation?
  @ObservationIgnored var lastUsableLocation: CLLocation?
  var lastLocationUpdateAt: Date?
  var lastUsableLocationUpdateAt: Date?
  @ObservationIgnored var lastCheckpoint: Date?
  @ObservationIgnored var clockTask: Task<Void, Never>?
  @ObservationIgnored var readinessTask: Task<Void, Never>?

  init(
    manager: LocationManagerClient = CLLocationManager(),
    activeDraftStore: ActiveWorkoutDraftStoring = FileActiveWorkoutDraftStore(),
    now: @escaping () -> Date = { .now }
  ) {
    self.manager = manager
    self.activeDraftStore = activeDraftStore
    self.now = now
    super.init()
    manager.delegate = self
    manager.activityType = .fitness
    manager.desiredAccuracy = kCLLocationAccuracyBest
    manager.distanceFilter = kCLDistanceFilterNone
    manager.pausesLocationUpdatesAutomatically = false
    authorizationStatus = manager.authorizationStatus
    hasPreciseLocation = manager.accuracyAuthorization == .fullAccuracy
  }

  deinit {
    clockTask?.cancel()
    readinessTask?.cancel()
  }

  func setIdleUpdates(_ enabled: Bool) {
    idleUpdatesEnabled = enabled
    guard state == .idle else { return }
    if enabled {
      prepareForWorkout()
    } else {
      stopUpdates()
      lastReadyLocation = nil
      lastLocationUpdateAt = nil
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

  func start() {
    guard state == .idle, idleUpdatesEnabled, !recoveryBlocked else { return }
    if authorizationStatus == .notDetermined {
      requestLocationAccess()
      return
    }
    guard isReadyToStart, let fix = lastReadyLocation else { return }
    stopTimers()
    clearSession()
    errorMessage = nil
    storageWarning = nil
    let startedAt = now()
    sessionID = UUID()
    startDate = startedAt
    lastLocationUpdateAt = max(startedAt, fix.timestamp)
    lastUsableLocationUpdateAt = startedAt
    append(fix, timestamp: startedAt)
    // Keep original measurement timestamp so initial speed checks reflect true elapsed time.
    lastAcceptedLocation = fix
    lastUsableLocation = fix
    beginTracking(signal: .ready)
  }

  func pause(at date: Date? = nil) {
    guard state == .tracking else { return }
    let pauseDate = date ?? now()
    pausedAt = recordingDate(pauseDate)
    updateElapsed(at: pauseDate)
    state = .paused
    breakSegment()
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
    let resumedAt = now()
    if let pausedAt {
      guard resumedAt >= pausedAt else {
        recoveryMessage = "Check your iPhone clock before resuming, or finish the saved portion."
        return
      }
      let gap = resumedAt.timeIntervalSince(pausedAt)
      if gap > 0 {
        pausedDuration += gap
        pauses.append(WorkoutPause(startDate: pausedAt, endDate: resumedAt))
      }
    }
    errorMessage = nil
    recoveryMessage = nil
    self.pausedAt = nil
    breakSegment()
    lastLocationUpdateAt = resumedAt
    lastReadyLocation = nil
    lastUsableLocationUpdateAt = resumedAt
    beginTracking(signal: .finding)
  }

  func finish(save: (WorkoutSnapshot) throws -> Void) rethrows -> WorkoutSnapshot? {
    guard let startDate, state != .idle, hasMeaningfulWorkout else { return nil }
    let endDate = pausedAt ?? recordingDate(now())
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
}

extension LocationTracker {
  func beginTracking(signal: GPSStatus) {
    state = .tracking
    gpsStatus = signal
    beginLocationUpdatesIfAuthorized(background: true)
    startClock()
    saveActiveDraft()
  }

  func breakSegment() {
    lastAcceptedLocation = nil
    lastUsableLocation = nil
  }

  func append(_ location: CLLocation, timestamp: Date? = nil, leg: CLLocationDistance = 0) {
    let previous = lastAcceptedLocation
    distance += leg
    let point = RoutePoint(
      location: location, startsNewSegment: previous == nil, timestamp: timestamp)
    let accepted = timestamp == nil ? location : point.location
    lastAcceptedLocation = accepted
    lastUsableLocation = accepted
    route.append(point)
  }

  // A wall-clock correction must not erase elapsed time or invalidate a draft.
  func recordingDate(_ date: Date) -> Date {
    guard let startDate else { return date }
    return max(date, startDate.addingTimeInterval(elapsed + pausedDuration))
  }

  func updateElapsed(at date: Date) {
    elapsed = max(elapsed, activeDuration(at: date))
  }

  func stopUpdates() {
    stopTimers()
    manager.stopUpdatingLocation()
    manager.allowsBackgroundLocationUpdates = false
    manager.showsBackgroundLocationIndicator = false
  }

  private func requestLocationAccess() {
    guard authorizationStatus == .notDetermined, !isRequestingAuthorization else { return }
    isRequestingAuthorization = true
    manager.requestWhenInUseAuthorization()
  }

  private func closeSession(saved: Bool) {
    do {
      try activeDraftStore.clear()
      storageWarning = nil
      recoveryBlocked = false
    } catch {
      if !saved && state == .tracking { pause() }
      storageWarning =
        saved
        ? "Workout saved. Its recovery file could not be removed."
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
        let current = self.now()
        self.updateElapsed(at: current)
        self.refreshSignalTimeout(now: current)
      }
    }
  }

  private func activeDuration(at date: Date) -> TimeInterval {
    guard let startDate else { return 0 }
    return max(0, (pausedAt ?? date).timeIntervalSince(startDate) - pausedDuration)
  }

  private func clearSession() {
    lastCheckpoint = nil
    breakSegment()
    startDate = nil
    pausedAt = nil
    pausedDuration = 0
    pauses = []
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
}

extension LocationTracker {
  var averagePace: TimeInterval {
    MetricFormatter.averagePace(elapsed, distance: distance)
  }

  var recoveredSignal: GPSStatus {
    guard lastAcceptedLocation != nil else { return .finding }
    guard let lastReadyLocation else { return .weak }
    return lastReadyLocation.timestamp >= (lastLocationUpdateAt ?? .distantPast) ? .ready : .weak
  }

  var isReadyToStart: Bool {
    state == .idle && idleUpdatesEnabled && !recoveryBlocked
      && canRecordLocation && gpsStatus == .ready && hasRecentReadyFix
  }

  var hasMeaningfulWorkout: Bool {
    distance >= 20
  }

  var requiresLocationSettings: Bool {
    authorizationStatus != .notDetermined && !canRecordLocation
  }

  var isAuthorized: Bool {
    authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse
  }

  var canRecordLocation: Bool { isAuthorized && hasPreciseLocation }

  var locationPermissionMessage: String? {
    if isAuthorized {
      return hasPreciseLocation ? nil : Self.preciseLocationMessage
    }
    return Self.locationAccessMessage
  }

  var mapFocusLocation: CLLocation? {
    if state == .paused { return route.last?.location }
    if let lastAcceptedLocation { return lastAcceptedLocation }
    guard canRecordLocation, hasRecentReadyFix else { return nil }
    return lastReadyLocation
  }

  var hasRecentReadyFix: Bool {
    guard let lastReadyLocation else { return false }
    return GPSPointFilter.isReadyFix(lastReadyLocation, now: now())
  }
}
