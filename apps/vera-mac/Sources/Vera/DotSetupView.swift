import SwiftUI

enum DotProfileCopy {
    static let subtitle = "Set {name}'s name and what asks first. You can change all of this later from the header."

    static let startOver = "Removes the conversation, what {name} remembered from it and its schedules. Your Library is kept."

    static let pausedNote = "While paused, scheduled work is skipped and nothing catches up later. Chat keeps working."
    static let rulesNote = "These can only ask more than your defaults in Settings, never less."

    @MainActor
    static func draftRules(_ store: ChatStore) -> [NativeActionClass: NativeRuleChoice] {
        guard let id = store.veraThreadID else { return [:] }
        return store.conversationRules(for: id).choices
    }

    @MainActor
    static func commitRules(_ rules: [NativeActionClass: NativeRuleChoice], revokedPrefixes: Set<String> = [], store: ChatStore) {
        guard let id = store.veraThreadID else { return }
        for action in NativeActionClass.configurable {
            store.tightenConversationRule(rules[action] ?? store.nativeRules.choice(for: action), for: action, conversationID: id)
        }
        let approved = Set(store.approvedCommandRecords(for: id).map(\.id))
        for record in revokedPrefixes.sorted() where approved.contains(record) {
            store.revokeRuleRecord(id: record)
        }
    }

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

struct DotProfileForm: View {
    @EnvironmentObject var store: ChatStore
    @Binding var name: String
    @Binding var rules: [NativeActionClass: NativeRuleChoice]
    @Binding var revokedPrefixes: Set<String>

    var body: some View {
        Form {
            TextField("Name", text: $name, prompt: Text("Name"))
            VStack(alignment: .leading, spacing: 8) {
                Text("What asks first").help(DotProfileCopy.rulesNote)
                ConversationRulesEditor(conversationID: store.veraThreadID, embedded: true, draft: $rules, revokedPrefixes: $revokedPrefixes)
            }
            .padding(.top, 6)
        }
        .formStyle(.columns)
    }
}
