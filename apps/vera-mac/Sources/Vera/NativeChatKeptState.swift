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

    static func entry(_ record: NativeEffectRecord) -> String? {
        guard record.state == .completed || record.state == .uncertain, let ran = NativeCompanionWorker.ran(record) else { return nil }
        let target = record.proposal.target?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let what = cut(record.proposal.function + (target.isEmpty ? "" : ": " + target), bytes: entryBytes)
        return "- " + what + (ran ? "" : unknownNote)
    }

    static func block(effects: [NativeEffectRecord]) -> String? {
        var seen = Set<String>()
        var entries: [String] = []
        for record in effects.reversed() {
            guard let line = entry(record), seen.insert(record.proposal.function + "\n" + (record.proposal.target ?? "")).inserted else { continue }
            entries.append(line)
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
    func keptChatState(tail: [Message], conversationID: String) -> String? {
        guard !isVeraThread(conversationID), let local = repository as? LocalChatRepository, let boundary = tail.first?.createdAt else { return nil }
        let effects = (try? NativeEffectLedgerStore(database: local.database).records(conversationID: conversationID)) ?? []
        return NativeChatKeptState.block(effects: effects.filter { $0.createdAt < boundary })
    }
}
