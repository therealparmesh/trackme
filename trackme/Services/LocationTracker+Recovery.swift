import CoreLocation
import Foundation

extension LocationTracker {
  @discardableResult
  func restoreActiveWorkoutIfAvailable(
    alreadySaved: (UUID) throws -> Bool = { _ in false }
  ) -> Bool {
    guard state == .idle else { return false }
    let current = now()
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
      let stale = GPSPointFilter.signalTimedOut(since: checkpoint, now: current)
      if !canRecordLocation || checkpoint > current || stale {
        recoveryMessage = "Recovered workout. Recording stopped at the last checkpoint."
        pause(at: checkpoint)
        return true
      }
      if GPSPointFilter.signalTimedOut(since: lastUsableLocationUpdateAt, now: current) {
        breakSegment()
        lastUsableLocationUpdateAt = current
      }
      if lastAcceptedLocation == nil { lastLocationUpdateAt = current }
      updateElapsed(at: current)
      beginTracking(signal: recoveredSignal)
      return true
    case .paused:
      stopUpdates()
      state = .paused
      gpsStatus = .weak
      updateElapsed(at: current)
    }

    saveActiveDraft()
    return true
  }

  func saveActiveDraft(checkpoint: Bool = false) {
    let date = now()
    if checkpoint, let lastCheckpoint, (0..<10).contains(date.timeIntervalSince(lastCheckpoint)) {
      return
    }
    guard let draft = activeDraft(at: date) else { return }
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

  private func apply(_ draft: ActiveWorkoutDraft) {
    sessionID = draft.sessionID ?? UUID()
    activity = draft.activity
    startDate = draft.startDate
    pausedAt = draft.pausedAt
    pausedDuration = draft.pausedDuration
    pauses = draft.pauses
    elapsed = draft.elapsed
    distance = draft.distance
    route = draft.route
    lastAcceptedLocation = draft.startsNewSegment ? nil : draft.route.last?.location
    speedReference = draft.speedReference?.location ?? lastAcceptedLocation
    lastReadyLocation = draft.lastReadyLocation?.location
    lastLocationUpdateAt = draft.lastRawLocationUpdateAt
    lastUsableLocationUpdateAt =
      draft.lastUsableLocationUpdateAt
      ?? lastAcceptedLocation?.timestamp ?? lastReadyLocation?.timestamp
    errorMessage = locationPermissionMessage
  }

  private func activeDraft(at date: Date) -> ActiveWorkoutDraft? {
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
      lastRawLocationUpdateAt: lastLocationUpdateAt,
      lastUsableLocationUpdateAt: lastUsableLocationUpdateAt,
      speedReference: speedReference.map { RoutePoint(location: $0, startsNewSegment: false) },
      sessionID: sessionID,
      checkpointDate: recordingDate(date)
    )
  }
}
