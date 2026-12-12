import SwiftUI

enum TokyoTheme {
    static let background = Color(red: 0.03, green: 0.04, blue: 0.10)
    static let surface = Color(red: 0.07, green: 0.09, blue: 0.17)
    static let raised = Color(red: 0.10, green: 0.12, blue: 0.22)
    static let cyan = Color(red: 0.47, green: 1.00, blue: 0.88)
    static let magenta = Color(red: 1.00, green: 0.42, blue: 0.74)
    static let violet = Color(red: 0.62, green: 0.55, blue: 1.00)
    static let amber = Color(red: 1.00, green: 0.74, blue: 0.33)
    static let primaryText = Color(red: 0.96, green: 0.97, blue: 1.00)
    static let secondaryText = Color(red: 0.57, green: 0.61, blue: 0.72)

}

enum AppPreferenceKey {
    static let autoSyncHealth = "autoSyncHealth"
    static let hapticControls = "hapticControls"
}

enum MetricFormatter {
    static let metric = Locale.current.measurementSystem == .metric
    static let unit = metric ? "km" : "mi"
    static let spokenUnit = metric ? "kilometers" : "miles"
    static let metersPerUnit = metric ? 1_000.0 : 1_609.344

    static func averagePace(_ duration: TimeInterval, distance: Double) -> TimeInterval {
        distance > 0 ? duration * metersPerUnit / distance : 0
    }

    static func distance(_ meters: Double) -> String {
        (meters / metersPerUnit).formatted(.number.precision(.fractionLength(2)))
    }

    static func elevation(_ meters: Double) -> String {
        let value = metric ? meters : meters * 3.28084
        return value.formatted(.number.precision(.fractionLength(0))) + (metric ? " m" : " ft")
    }

    static func spokenTime(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds.rounded()).formatted(
            .units(
                allowed: [.hours, .minutes, .seconds], width: .wide
            ))
    }

    static func duration(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval.rounded()))
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    static func pace(_ secondsPerUnit: TimeInterval) -> String {
        guard secondsPerUnit.isFinite, secondsPerUnit > 0 else { return "--:--" }
        let value = Int(secondsPerUnit.rounded())
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}

extension View {
    func tokyoCard() -> some View {
        background(TokyoTheme.surface, in: RoundedRectangle(cornerRadius: 16))
    }
}
