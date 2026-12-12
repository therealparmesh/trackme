import CoreLocation
import MapKit
import SwiftUI

enum TrackMapCamera {
    static func position(focusing location: CLLocation?) -> MapCameraPosition {
        guard let location else {
            return .userLocation(followsHeading: false, fallback: .automatic)
        }

        return .camera(
            MapCamera(
                centerCoordinate: location.coordinate,
                distance: 750,
                heading: 0,
                pitch: 0
            )
        )
    }
}
