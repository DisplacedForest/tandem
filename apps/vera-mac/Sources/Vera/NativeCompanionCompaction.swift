import Foundation
import GRDB

enum NativeCompanionCompaction {
    static let defaultPointDivisor = 2
    static let pointDivisorSetting = "VERA_COMPACT_COMPANION_DIVISOR"
    static let pointDivisor = NativeChatBudget.configured(pointDivisorSetting, defaultPointDivisor, ProcessInfo.processInfo.environment)
    static let quiet = "Carry on as one unbroken conversation. Don't tell the person that earlier conversation was summarized, and don't mention a summary."

    static func room(_ budget: NativeChatBudget, divisor: Int = pointDivisor) -> Int? {
        budget.choosing(nil).compactRoom.map { max(1, $0 / max(1, divisor)) }
    }

    static let reactionsLead = "Reactions the person has put on earlier messages that are now summarized:"
    static let reactionLimit = 10
    static let reactionTextCharacters = 160

    static func summary(_ text: String, reactions: String? = nil) -> String {
        quiet + "\n\n" + text + (reactions.map { "\n\n" + $0 } ?? "")
    }

    static func reactions(_ summarized: [Message], marks: [UUID: [String]], latest: [UUID: Double] = [:]) -> String? {
        let reacted = summarized.enumerated().filter { marks[$0.element.id]?.isEmpty == false }
        guard !reacted.isEmpty else { return nil }
        let newest = Set(reacted.sorted { first, second in
            let one = latest[first.element.id] ?? 0
            let two = latest[second.element.id] ?? 0
            return one != two ? one > two : first.offset > second.offset
        }.prefix(reactionLimit).map(\.offset))
        let lines = reacted.filter { newest.contains($0.offset) }.map { item -> String in
            let who = item.element.role == .user ? "The person wrote" : "You wrote"
            return "- " + who + " " + CompanionTalkTools.quoted(CompanionTalkTools.clipped(item.element.text, reactionTextCharacters)) + " "
                + MessageReplyCopy.reactionLine(marks[item.element.id] ?? [])
        }
        return reactionsLead + "\n" + lines.joined(separator: "\n")
    }
}

extension ChatStore {
    func compactRoom(_ budget: NativeChatBudget, conversationID: String) -> Int? {
        isVeraThread(conversationID) ? NativeCompanionCompaction.room(budget) : budget.compactRoom
    }

    func requestSummary(_ checkpoint: NativeChatCheckpoint) -> String {
        guard isVeraThread(checkpoint.conversationID) else { return checkpoint.summary }
        return NativeCompanionCompaction.summary(checkpoint.summary, reactions: summarizedReactions(checkpoint))
    }

    func summarizedReactions(_ checkpoint: NativeChatCheckpoint) -> String? {
        guard let local = repository as? LocalChatRepository, let marks = try? local.messageMarks(conversationID: checkpoint.conversationID),
              let stored = conversations.first(where: { $0.id == checkpoint.conversationID })?.messages,
              let index = stored.firstIndex(where: { $0.id == checkpoint.lastMessageID }) else { return nil }
        return NativeCompanionCompaction.reactions(Array(stored[...index]), marks: marks.reactions,
                                                   latest: (try? local.latestReactions(conversationID: checkpoint.conversationID)) ?? [:])
    }
}

extension LocalChatRepository {
    func latestReactions(conversationID: String) throws -> [UUID: Double] {
        try database.read { db in
            var latest: [UUID: Double] = [:]
            for row in try Row.fetchAll(db, sql: """
                SELECT r.message_id AS message_id, MAX(r.created_at) AS newest FROM message_reactions r JOIN messages m ON m.id = r.message_id
                WHERE m.conversation_id = ? GROUP BY r.message_id
                """, arguments: [conversationID]) {
                guard let id = UUID(uuidString: row["message_id"]) else { continue }
                latest[id] = row["newest"]
            }
            return latest
        }
    }
}
