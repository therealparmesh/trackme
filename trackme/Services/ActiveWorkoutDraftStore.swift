import Foundation

protocol ActiveWorkoutDraftStoring {
    func load() throws -> ActiveWorkoutDraft?
    func save(_ draft: ActiveWorkoutDraft) throws
    func checkpoint(_ draft: ActiveWorkoutDraft, completion: @escaping @MainActor (Bool) -> Void)
    func clear() throws
}

final class FileActiveWorkoutDraftStore: ActiveWorkoutDraftStoring {
    private let queue = DispatchQueue(label: "trackme.draft", qos: .utility)
    private let fileURL: URL

    init(fileURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ActiveWorkoutDraft.json")) {
        self.fileURL = fileURL
    }

    func load() throws -> ActiveWorkoutDraft? {
        try queue.sync {
            do {
                return try JSONDecoder().decode(ActiveWorkoutDraft.self, from: Data(contentsOf: fileURL))
            } catch CocoaError.fileReadNoSuchFile {
                return nil
            }
        }
    }

    // Lifecycle writes and removal drain earlier checkpoints before returning.
    func save(_ draft: ActiveWorkoutDraft) throws {
        try queue.sync { try write(draft) }
    }

    func checkpoint(_ draft: ActiveWorkoutDraft, completion: @escaping @MainActor (Bool) -> Void) {
        queue.async {
            let saved = (try? self.write(draft)) != nil
            Task { @MainActor in completion(saved) }
        }
    }

    private func write(_ draft: ActiveWorkoutDraft) throws {
        let data = try JSONEncoder().encode(draft)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    func clear() throws {
        try queue.sync {
            do {
                try FileManager.default.removeItem(at: fileURL)
            } catch CocoaError.fileNoSuchFile {
                return
            }
        }
    }
}
