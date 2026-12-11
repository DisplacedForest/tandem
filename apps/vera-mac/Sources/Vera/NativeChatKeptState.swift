import Foundation

enum NativeChatKeptState {
    static let lead = "Kept by Tandem from the part of this conversation that was summarized. It comes from the app's own records, not from the summary."
    static let touchedLead = "Changes already made in this conversation, from the record of actions:"
    static let unknownNote = " (it isn't known whether this went through, so check before doing it again)"
    static let entryBytes = 240
    static let entryLimit = 20

    static func cut(_ text: String, bytes: Int) -> String {
        var shown = text
        while shown.utf8.count > bytes { shown.removeLast() }
        return shown
    }

    static func named(_ record: NativeEffectRecord) -> String {
        let target = record.proposal.target?.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) ?? ""
        let subject = CompanionTalkTools.subject(record)?.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) ?? ""
        var parts = [record.proposal.function]
        if !target.isEmpty { parts.append(target) }
        if !subject.isEmpty && subject != target { parts.append(subject) }
        return cut(parts.joined(separator: ": "), bytes: entryBytes)
    }

    static func block(effects: [NativeEffectRecord]) -> String? {
        var seen = Set<String>()
        var entries: [String] = []
        for record in effects.sorted(by: { $0.createdAt > $1.createdAt }) {
            guard record.state == .completed || record.state == .uncertain, let ran = NativeCompanionWorker.ran(record) else { continue }
            let name = named(record)
            guard seen.insert(name).inserted else { continue }
            entries.append("- " + name + (ran ? "" : unknownNote))
        }
        guard !entries.isEmpty else { return nil }
        let kept = Array(entries.prefix(entryLimit).reversed())
        let left = entries.count - kept.count
        return lead + "\n\n" + touchedLead + "\n" + (left > 0 ? "(\(left) earlier ones are left out.)\n" : "") + kept.joined(separator: "\n")
    }

    static func joined(summary: String, kept: String?) -> String {
        kept.map { summary + "\n\n" + $0 } ?? summary
    }
}

extension ChatStore {
    func keptChatState(through last: UUID, conversationID: String) -> String? {
        guard !isVeraThread(conversationID), let local = repository as? LocalChatRepository,
              let stored = conversations.first(where: { $0.id == conversationID })?.messages,
              let index = stored.firstIndex(where: { $0.id == last }), stored.indices.contains(index + 1) else { return nil }
        let boundary = stored[index + 1].createdAt
        let effects = (try? NativeEffectLedgerStore(database: local.database).records(conversationID: conversationID)) ?? []
        return NativeChatKeptState.block(effects: effects.filter { $0.createdAt < boundary })
    }
}
