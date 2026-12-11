import Foundation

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

    static func reactions(_ summarized: [Message], marks: [UUID: [String]]) -> String? {
        let lines = summarized.compactMap { message -> String? in
            guard let given = marks[message.id], !given.isEmpty else { return nil }
            let who = message.role == .user ? "The person wrote" : "You wrote"
            return "- " + who + " " + CompanionTalkTools.quoted(CompanionTalkTools.clipped(message.text, reactionTextCharacters)) + " " + MessageReplyCopy.reactionLine(given)
        }
        guard !lines.isEmpty else { return nil }
        return reactionsLead + "\n" + lines.suffix(reactionLimit).joined(separator: "\n")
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
        return NativeCompanionCompaction.reactions(Array(stored[...index]), marks: marks.reactions)
    }
}
