import CoreLocation
import XCTest

@testable import trackme

final class MapCameraAndRouteTests: XCTestCase {
  func testRouteTrailSeparatesDistinctSegments() throws {
    let route = [
      routePoint(latitude: 41, startsNewSegment: true),
      routePoint(latitude: 41.001, startsNewSegment: false),
      routePoint(latitude: 41.01, startsNewSegment: true),
      routePoint(latitude: 41.011, startsNewSegment: false)
    ]

    let lines = RouteTrailStyle.lines(from: route)
    XCTAssertEqual(lines.count, 2)
    XCTAssertEqual(try XCTUnwrap(lines[0].coordinates.first).latitude, 41, accuracy: 0.000_001)
    XCTAssertEqual(try XCTUnwrap(lines[0].coordinates.last).latitude, 41.001, accuracy: 0.000_001)
    XCTAssertEqual(try XCTUnwrap(lines[1].coordinates.first).latitude, 41.01, accuracy: 0.000_001)
    XCTAssertEqual(try XCTUnwrap(lines[1].coordinates.last).latitude, 41.011, accuracy: 0.000_001)
  }

  func testRouteMapCameraFitsStandardShortAndDateLineRoutes() throws {
    let normal = [
      routePoint(latitude: 41, longitude: -87.01, startsNewSegment: true),
      routePoint(latitude: 41.01, longitude: -87, startsNewSegment: false)
    ]
    let region = try XCTUnwrap(RouteMapCamera.position(fitting: normal).region)
    XCTAssertEqual(region.center.latitude, 41.005, accuracy: 0.000_001)
    XCTAssertEqual(region.center.longitude, -87.005, accuracy: 0.000_001)
    XCTAssertGreaterThan(region.span.latitudeDelta, 0.01)

    let short = [
      routePoint(latitude: 41, startsNewSegment: true),
      routePoint(latitude: 41.000_4, startsNewSegment: false)
    ]
    let tight = try XCTUnwrap(RouteMapCamera.position(fitting: short).region)
    XCTAssertLessThan(tight.span.latitudeDelta, 0.002)

    let dateLine = [
      routePoint(latitude: 0, longitude: 179.999, startsNewSegment: true),
      routePoint(latitude: 0, longitude: -179.999, startsNewSegment: false)
    ]
    let wrapped = try XCTUnwrap(RouteMapCamera.position(fitting: dateLine).region)
    XCTAssertEqual(abs(wrapped.center.longitude), 180, accuracy: 0.000_001)
    XCTAssertGreaterThan(wrapped.span.longitudeDelta, 0.002)
    XCTAssertLessThan(wrapped.span.longitudeDelta, 0.003)
  }

  func testLiveMapCameraFocusesKnownLocationOrFollowsUser() throws {
    let location = CLLocation(latitude: 41.881_832, longitude: -87.623_177)
    let camera = try XCTUnwrap(RouteMapCamera.position(focusing: location).camera)
    XCTAssertEqual(camera.centerCoordinate.latitude, 41.881_832, accuracy: 0.000_001)
    XCTAssertEqual(camera.distance, 750, accuracy: 0.001)
    XCTAssertEqual(camera.pitch, 0, accuracy: 0.001)

    let fallback = RouteMapCamera.position(focusing: nil)
    XCTAssertTrue(fallback.followsUserLocation)
    XCTAssertFalse(fallback.followsUserHeading)
  }

  private func routePoint(
    latitude: Double, longitude: Double = -87, startsNewSegment: Bool
  ) -> RoutePoint {
    RoutePoint(
      location: CLLocation(latitude: latitude, longitude: longitude),
      startsNewSegment: startsNewSegment)
  }
}
