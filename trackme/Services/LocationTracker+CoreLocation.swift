import CoreLocation

@MainActor
protocol LocationManagerClient: AnyObject {
    var authorizationStatus: CLAuthorizationStatus { get }
    var accuracyAuthorization: CLAccuracyAuthorization { get }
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
        updateAuthorization(manager.authorizationStatus, precise: manager.accuracyAuthorization == .fullAccuracy)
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
                lastRawLocationUpdateAt = nil
            }
            gpsStatus = .lost
            errorMessage = status == .notDetermined && state == .idle ? nil : locationPermissionMessage
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard canRecordLocation else { return }
        processLocationUpdates(locations, receivedAt: .now)
    }

    func processLocationUpdates(_ locations: [CLLocation], receivedAt: Date) {
        guard state != .paused else { return }

        if state == .idle {
            guard canRecordLocation, idleUpdatesEnabled else { return }
            updateReadiness(from: locations, now: receivedAt)
            return
        }

        guard let startDate else { return }
        let previousUpdate = lastRawLocationUpdateAt
        for location in locations {
            let previous = lastRawLocationUpdateAt ?? lastAcceptedLocation?.timestamp
            guard GPSPointFilter.isValidSample(location, since: startDate, now: receivedAt),
                location.timestamp > (previous ?? .distantPast),
                location.timestamp >= (routeAnchorNotBefore ?? startDate)
            else { continue }

            // Decide route continuity from measurement time, even for delayed batches.
            if signalHasTimedOut(at: location.timestamp) {
                breakRouteForSignalGap()
            }
            let usable = record(location)
            lastRawLocationUpdateAt = location.timestamp
            if usable { lastUsableLocationUpdateAt = location.timestamp }
            updateLiveSignal(from: location, usable: usable, receivedAt: receivedAt)
        }
        refreshSignalTimeout(now: receivedAt)
        if previousUpdate != lastRawLocationUpdateAt { saveActiveDraft(checkpoint: true) }
    }

    private func updateLiveSignal(from location: CLLocation, usable: Bool, receivedAt: Date) {
        guard !GPSPointFilter.signalTimedOut(since: location.timestamp, now: receivedAt) else { return }
        if usable { errorMessage = nil }
        if usable && GPSPointFilter.hasReadyAccuracy(location) {
            lastReadyLocation = location
            gpsStatus = .ready
        } else if gpsStatus != .lost || usable {
            gpsStatus = .weak
        }
    }

    // A stationary fix still counts as usable for signal continuity.
    private func record(_ fix: CLLocation) -> Bool {
        guard GPSPointFilter.hasTrackingAccuracy(fix) else { return false }
        // Poor readings have no usable position. Accurate-looking jumps still bound the next interval.
        let previous = lastTrackingFixAt
        lastTrackingFixAt = fix.timestamp
        guard let anchor = lastAcceptedLocation else {
            append(fix)
            return true
        }

        let seconds = fix.timestamp.timeIntervalSince(previous ?? anchor.timestamp)
        let meters = fix.distance(from: anchor)
        guard meters <= GPSPointFilter.maximumDisplacement(after: seconds) else { return false }
        if meters >= GPSPointFilter.samplingDistance(for: fix) {
            append(fix, leg: meters)
        }
        return true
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

    func refreshSignalTimeout(now: Date = .now) {
        guard state == .tracking else { return }
        if signalHasTimedOut(at: now) {
            gpsStatus = .lost
        }
    }

    private func signalHasTimedOut(at date: Date) -> Bool {
        GPSPointFilter.signalTimedOut(
            since: lastUsableLocationUpdateAt ?? startDate,
            now: date
        )
    }

    private func updateReadiness(from locations: [CLLocation], now: Date) {
        let latest = now.addingTimeInterval(GPSPointFilter.futureTimestampTolerance)
        let eligible = locations.filter { $0.timestamp <= latest }
        guard let readyLocation = eligible.max(by: { $0.timestamp < $1.timestamp }),
            readyLocation.timestamp > (lastRawLocationUpdateAt ?? .distantPast)
        else { return }
        lastRawLocationUpdateAt = readyLocation.timestamp
        if GPSPointFilter.isReadyFix(readyLocation, now: now) {
            lastReadyLocation = readyLocation
            errorMessage = nil
            gpsStatus = .ready
            scheduleReadinessExpiry(for: readyLocation)
        } else {
            lastReadyLocation = nil
            gpsStatus = .weak
            cancelReadinessExpiry()
        }
    }

    func append(_ location: CLLocation, timestamp: Date? = nil, leg: CLLocationDistance = 0) {
        let previous = lastAcceptedLocation
        distance += leg
        let point = RoutePoint(location: location, startsNewSegment: previous == nil, timestamp: timestamp)
        lastAcceptedLocation = timestamp == nil ? location : point.location
        route.append(point)
        routeAnchorNotBefore = nil
    }

    private func markSignalWeak() {
        if gpsStatus != .lost { gpsStatus = .weak }
    }

    func breakRouteForSignalGap(notBefore date: Date? = nil) {
        routeAnchorNotBefore = date
        lastAcceptedLocation = nil
    }

    func restoreIdleReadiness() {
        if canRecordLocation, let lastReadyLocation, GPSPointFilter.isReadyFix(lastReadyLocation) {
            gpsStatus = .ready
            scheduleReadinessExpiry(for: lastReadyLocation)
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

    private func scheduleReadinessExpiry(for location: CLLocation) {
        readinessTask?.cancel()
        let expiresAt = GPSPointFilter.readyFixExpiration(for: location)
        readinessTask = Task { [weak self] in
            do {
                // Cached fixes have only the remainder of their lifetime left.
                try await Task.sleep(for: .seconds(max(0, expiresAt.timeIntervalSinceNow)))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.state == .idle,
                self.gpsStatus == .ready, !self.hasRecentReadyFix
            else { return }
            self.gpsStatus = .finding
        }
    }

    private func cancelReadinessExpiry() {
        readinessTask?.cancel()
        readinessTask = nil
    }
}
