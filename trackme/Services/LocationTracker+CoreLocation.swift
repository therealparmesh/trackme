import CoreLocation

@MainActor
protocol LocationManagerClient: AnyObject {
  var delegate: CLLocationManagerDelegate? { get set }
  var activityType: CLActivityType { get set }
  var desiredAccuracy: CLLocationAccuracy { get set }
  var distanceFilter: CLLocationDistance { get set }
  var pausesLocationUpdatesAutomatically: Bool { get set }
  var allowsBackgroundLocationUpdates: Bool { get set }
  var showsBackgroundLocationIndicator: Bool { get set }

  func requestWhenInUseAuthorization()
  func startUpdatingLocation()
  func stopUpdatingLocation()
}

extension CLLocationManager: LocationManagerClient {}

extension LocationTracker {
  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    updateAuthorization(
      manager.authorizationStatus, precise: manager.accuracyAuthorization == .fullAccuracy)
  }

  func updateAuthorization(_ status: CLAuthorizationStatus, precise: Bool) {
    let previouslyAllowed = canRecordLocation
    hasPreciseLocation = precise
    authorizationStatus = status
    isRequestingAuthorization = false

    if canRecordLocation {
      errorMessage = nil
      if state == .tracking {
        beginLocationUpdatesIfAuthorized(background: true)
      } else if state == .idle {
        if !previouslyAllowed { gpsStatus = .finding }
        prepareForWorkout()
      }
    } else {
      lastReadyLocation = nil
      if state == .tracking { pause() }
      if state == .idle {
        stopUpdates()
        lastLocationUpdateAt = nil
      }
      gpsStatus = .lost
      errorMessage = status == .notDetermined && state == .idle ? nil : locationPermissionMessage
    }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard canRecordLocation else { return }
    processLocationUpdates(locations)
  }

  func processLocationUpdates(_ locations: [CLLocation], receivedAt: Date? = nil) {
    let receivedAt = receivedAt ?? now()
    guard state != .paused else { return }

    if state == .idle {
      guard canRecordLocation, idleUpdatesEnabled else { return }
      updateReadiness(from: locations, now: receivedAt)
      return
    }

    guard let startDate else { return }
    let previousUpdate = lastLocationUpdateAt
    for location in locations {
      let previous = lastLocationUpdateAt ?? lastAcceptedLocation?.timestamp
      guard GPSPointFilter.isValid(location, now: receivedAt),
        location.timestamp >= startDate,
        location.timestamp > (previous ?? .distantPast)
      else { continue }

      // Decide segment continuity from measurement timestamps, even for delayed batches.
      if signalHasTimedOut(at: location.timestamp) {
        breakSegment()
      }
      let usable = record(location)
      lastLocationUpdateAt = location.timestamp
      if usable { lastUsableLocationUpdateAt = location.timestamp }
      updateLiveSignal(from: location, usable: usable, receivedAt: receivedAt)
    }
    refreshTracking(at: receivedAt)
    if state == .tracking, previousUpdate != lastLocationUpdateAt {
      saveActiveDraft(checkpoint: true)
    }
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    guard state != .paused else { return }
    switch (error as? CLError)?.code {
    case .locationUnknown:
      markSignalWeak()
    case .denied:
      let status = manager.authorizationStatus
      updateAuthorization(status == .restricted ? .restricted : .denied, precise: false)
    case .network:
      gpsStatus = .lost
      errorMessage = "Your location could not be updated. Check your connection and try again."
    default:
      markSignalWeak()
      errorMessage = "Your location could not be updated. Try again."
    }
  }

  func beginLocationUpdatesIfAuthorized(background: Bool) {
    guard canRecordLocation else { return }
    manager.allowsBackgroundLocationUpdates = background
    manager.showsBackgroundLocationIndicator = background
    manager.startUpdatingLocation()
  }

  func refreshTracking(at date: Date) {
    guard state == .tracking else { return }
    if recordingDate(date).timeIntervalSince(date) > GPSPointFilter.futureTimestampTolerance {
      recoveryMessage = Self.clockMessage
      pause(at: date)
      return
    }
    updateElapsed(at: date)
    if signalHasTimedOut(at: date) {
      gpsStatus = .lost
    }
  }

  func restoreIdleReadiness() {
    if let fix = lastReadyLocation, canRecordLocation, GPSPointFilter.isReadyFix(fix, now: now()) {
      gpsStatus = .ready
      scheduleReadinessExpiry(for: fix)
    } else {
      gpsStatus = .finding
      cancelReadinessExpiry()
    }
  }

  func expireIdleReadinessIfNeeded() {
    if gpsStatus == .ready, !hasRecentReadyFix {
      gpsStatus = .finding
      cancelReadinessExpiry()
    }
  }

  private func record(_ fix: CLLocation) -> Bool {
    guard fix.horizontalAccuracy <= GPSPointFilter.maximumTrackingAccuracy else { return false }
    guard let anchor = lastAcceptedLocation else {
      append(fix)
      return true
    }
    let meters = fix.distance(from: anchor)
    let belowThreshold = meters < GPSPointFilter.samplingDistance(for: fix)
    guard GPSPointFilter.isPlausible(fix, from: speedReference ?? anchor) else {
      // Small, fast jitter keeps the signal alive but cannot advance the speed reference.
      return belowThreshold
    }
    if belowThreshold {
      speedReference = fix
    } else {
      append(fix, leg: meters)
    }
    return true
  }

  private func updateLiveSignal(from location: CLLocation, usable: Bool, receivedAt: Date) {
    guard !GPSPointFilter.signalTimedOut(since: location.timestamp, now: receivedAt) else {
      return
    }
    if usable { errorMessage = nil }
    if usable && location.horizontalAccuracy <= GPSPointFilter.maximumReadyAccuracy {
      lastReadyLocation = location
      gpsStatus = .ready
    } else if gpsStatus != .lost || usable {
      gpsStatus = .weak
    }
  }

  private func signalHasTimedOut(at date: Date) -> Bool {
    GPSPointFilter.signalTimedOut(since: lastUsableLocationUpdateAt ?? startDate, now: date)
  }

  private func updateReadiness(from locations: [CLLocation], now date: Date) {
    let latest = date.addingTimeInterval(GPSPointFilter.futureTimestampTolerance)
    if let lastLocationUpdateAt, lastLocationUpdateAt > latest {
      self.lastLocationUpdateAt = nil
    }
    let eligible = locations.lazy.filter { $0.timestamp <= latest }
    guard let candidate = eligible.max(by: { $0.timestamp < $1.timestamp }),
      candidate.timestamp > (lastLocationUpdateAt ?? .distantPast)
    else { return }
    lastLocationUpdateAt = candidate.timestamp
    if GPSPointFilter.isReadyFix(candidate, now: date) {
      lastReadyLocation = candidate
      errorMessage = nil
      gpsStatus = .ready
      scheduleReadinessExpiry(for: candidate)
    } else if date < GPSPointFilter.readyExpiration(for: candidate) {
      lastReadyLocation = nil
      gpsStatus = .weak
      cancelReadinessExpiry()
    } else {
      lastReadyLocation = nil
      if gpsStatus == .ready { gpsStatus = .finding }
      cancelReadinessExpiry()
    }
  }

  private func markSignalWeak() {
    if gpsStatus != .lost { gpsStatus = .weak }
  }

  private func scheduleReadinessExpiry(for location: CLLocation) {
    readinessTask?.cancel()
    let expiresAt = GPSPointFilter.readyExpiration(for: location)
    readinessTask = Task { [weak self] in
      while !Task.isCancelled {
        guard let remaining = self?.nextReadinessExpiryDelay(until: expiresAt) else { return }
        do {
          try await Task.sleep(for: .seconds(remaining))
        } catch {
          return
        }
      }
    }
  }

  private func nextReadinessExpiryDelay(until expiresAt: Date) -> TimeInterval? {
    guard state == .idle, gpsStatus == .ready else { return nil }
    if !hasRecentReadyFix {
      gpsStatus = .finding
      return nil
    }
    return max(0.05, expiresAt.timeIntervalSince(now()))
  }

  private func cancelReadinessExpiry() {
    readinessTask?.cancel()
    readinessTask = nil
  }
}
