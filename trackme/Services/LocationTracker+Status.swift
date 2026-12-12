import CoreLocation

enum GPSStatus: Equatable {
    case finding, ready, weak, lost
}

extension LocationTracker {
    static let locationAccessMessage =
        "Allow location access while using trackme."
    static let preciseLocationMessage =
        "Turn on Precise Location for trackme."

    var recoveredSignal: GPSStatus {
        guard lastAcceptedLocation != nil else { return .finding }
        guard let lastReadyLocation else { return .weak }
        return lastReadyLocation.timestamp >= (lastRawLocationUpdateAt ?? .distantPast) ? .ready : .weak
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
        if let lastAcceptedLocation {
            return lastAcceptedLocation
        }
        guard canRecordLocation, hasRecentReadyFix else { return nil }
        return lastReadyLocation
    }

    var hasRecentReadyFix: Bool {
        guard let lastReadyLocation else { return false }
        return GPSPointFilter.isReadyFix(lastReadyLocation)
    }
}
