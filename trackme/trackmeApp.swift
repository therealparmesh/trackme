import Foundation
import SwiftData
import SwiftUI

enum AppEnvironment {
    #if DEBUG
        static let isUITest = ProcessInfo.processInfo.environment["TRACKME_TEST_WORKOUT"] == "paused"
    #else
        static let isUITest = false
    #endif
    static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
}

@main
struct TrackmeApp: App {
    @State private var modelContainer: ModelContainer? = openStore()

    private static func openStore() -> ModelContainer? {
        let inMemory = AppEnvironment.isRunningTests || AppEnvironment.isUITest
        let configuration = ModelConfiguration(isStoredInMemoryOnly: inMemory)
        return try? ModelContainer(for: WorkoutRecord.self, configurations: configuration)
    }

    var body: some Scene {
        WindowGroup {
            if let modelContainer {
                RootView()
                    .preferredColorScheme(.dark)
                    .modelContainer(modelContainer)
            } else {
                ContentUnavailableView {
                    Label("History unavailable", systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text("Unlock your iPhone and check available storage. Your data has not been reset.")
                } actions: {
                    Button("Try again") { modelContainer = Self.openStore() }
                }
            }
        }
    }
}
