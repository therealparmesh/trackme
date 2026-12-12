import MapKit
import SwiftUI

struct RouteTrailLine: Identifiable {
    let id: Int
    let coordinates: [CLLocationCoordinate2D]
}

enum RouteTrailStyle {
    static func lines(from route: [RoutePoint]) -> [RouteTrailLine] {
        route.routeSegments.enumerated().compactMap { index, points in
            guard points.count > 1 else { return nil }
            return RouteTrailLine(id: index, coordinates: points.map(\.coordinate))
        }
    }

    @MainActor
    @MapContentBuilder
    static func trail(_ route: [RoutePoint]) -> some MapContent {
        ForEach(lines(from: route)) { line in
            MapPolyline(coordinates: line.coordinates)
                .stroke(TokyoTheme.cyan, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
        }
    }
}
