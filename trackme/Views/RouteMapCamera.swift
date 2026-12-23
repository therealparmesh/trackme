import MapKit
import SwiftUI

enum RouteMapCamera {
  private static let minimumMapSizeMeters: CLLocationDistance = 90
  private static let paddingRatio = 0.10

  static func position(
    focusing location: CLLocation?,
    followsUserLocation: Bool = true
  ) -> MapCameraPosition {
    guard let location else {
      return followsUserLocation
        ? .userLocation(followsHeading: false, fallback: .automatic)
        : .automatic
    }
    return .camera(
      MapCamera(centerCoordinate: location.coordinate, distance: 750, heading: 0, pitch: 0))
  }

  static func position(fitting route: [RoutePoint]) -> MapCameraPosition {
    guard let first = route.first else { return .automatic }
    let origin = MKMapPoint(first.coordinate)
    let world = MKMapSize.world.width
    var routeRect = MKMapRect(origin: origin, size: .init(width: 0, height: 0))
    for point in route.dropFirst() {
      var position = MKMapPoint(point.coordinate)
      // Use the nearest copy of the map for routes crossing the date line.
      if position.x - origin.x > world / 2 { position.x -= world }
      if origin.x - position.x > world / 2 { position.x += world }
      routeRect = routeRect.union(MKMapRect(origin: position, size: .init(width: 0, height: 0)))
    }

    let centerX = (routeRect.midX + world).truncatingRemainder(dividingBy: world)
    let center = MKMapPoint(x: centerX, y: routeRect.midY)
    let coordinate = center.coordinate
    let minimumMapPoints = minimumMapSizeMeters * MKMapPointsPerMeterAtLatitude(coordinate.latitude)
    let width = max(routeRect.width, minimumMapPoints)
    let height = max(routeRect.height, minimumMapPoints)
    let fittedRect = MKMapRect(
      x: center.x - width / 2,
      y: center.y - height / 2,
      width: width,
      height: height
    )
    .insetBy(dx: -(width * paddingRatio), dy: -(height * paddingRatio))

    return .region(MKCoordinateRegion(fittedRect))
  }
}
