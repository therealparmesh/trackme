import Foundation

enum TrackAlert: String, Identifiable {
    case discard
    case saveFailure
    var id: String { rawValue }
}
