import Foundation

enum NativeChatKeptState {
    static let lead = "Kept by Tandem from the part of this conversation that was summarized. It comes from the app's own records, not from the summary."
    static let touchedLead = "Changes already made in this conversation, from the record of actions:"
    static let unknownNote = " (it isn't known whether this went through, so check before doing it again)"
    static let entryBytes = 240
    static let valueBytes = 96
    static let entryLimit = 20

    static func cut(_ text: String, bytes: Int) -> String {
        var shown = text
        while shown.utf8.count > bytes { shown.removeLast() }
        return shown
    }

    static func detail(_ record: NativeEffectRecord) -> String {
        let target = record.proposal.target?.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) ?? ""
        let subject = CompanionTalkTools.subject(record)?.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) ?? ""
        var parts: [String] = []
        if !target.isEmpty { parts.append(target) }
        if !subject.isEmpty && subject != target { parts.append(subject) }
        if !parts.isEmpty { return parts.joined(separator: ": ") }
        guard let object = try? JSONSerialization.jsonObject(with: Data(record.proposal.argumentsJSON.utf8)) as? [String: Any] else { return "" }
        return object.keys.sorted().compactMap { key -> String? in
            guard let value = object[key] as? String else { return nil }
            let clean = value.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            return clean.isEmpty ? nil : key + " " + cut(clean, bytes: valueBytes)
        }.joined(separator: ", ")
    }

    static func named(_ record: NativeEffectRecord) -> String {
        let detail = detail(record)
        return cut(record.proposal.function + (detail.isEmpty ? "" : ": " + detail), bytes: entryBytes)
    }

    static func block(effects: [NativeEffectRecord]) -> String? {
        var seen = Set<String>()
        var entries: [String] = []
        for record in effects.sorted(by: { $0.createdAt > $1.createdAt }) {
            guard record.state == .completed || record.state == .uncertain, let ran = NativeCompanionWorker.ran(record) else { continue }
            guard seen.insert(record.proposal.function + "\n" + (record.proposal.target ?? "") + "\n" + record.proposal.argumentsJSON).inserted else { continue }
            entries.append("- " + named(record) + (ran ? "" : unknownNote))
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
        guard let local = repository as? LocalChatRepository,
              let stored = conversations.first(where: { $0.id == conversationID })?.messages,
              let index = stored.firstIndex(where: { $0.id == last }) else { return nil }
        let replies = stored[...index].filter { $0.role == .assistant }.map(\.id.uuidString)
        let ledger = NativeEffectLedgerStore(database: local.database)
        var effects = (try? ledger.records(conversationID: conversationID, replies: replies)) ?? []
        let summarized = Set(stored[...index].map(\.id))
        for reference in nativeTaskReferences where reference.origin.conversationID == conversationID && summarized.contains(reference.origin.assistantMessageID) {
            guard let remote = reference.remoteTaskID else { continue }
            effects += (try? ledger.records(taskID: remote)) ?? []
        }
        return NativeChatKeptState.block(effects: effects)
    }
}
