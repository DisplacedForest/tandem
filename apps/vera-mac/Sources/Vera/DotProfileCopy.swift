import SwiftUI

enum DotProfileCopy {
    static func startOverTitle(_ name: String) -> String { "Start over with \(name)?" }

    static let pausedNote = "While paused, scheduled work is skipped and nothing catches up later. Chat keeps working."

    @MainActor
    static func saveName(_ name: String, config: ConfigStore, store: ChatStore) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = config["assistant_name"]
        guard trimmed != previous.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        config["assistant_name"] = trimmed
        do {
            try config.save()
        } catch {
            config["assistant_name"] = previous
            return "The name couldn't be saved: \(error.localizedDescription)"
        }
        store.adoptAssistantName(config.suppliedAssistantName)
        return nil
    }
}
