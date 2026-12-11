import Foundation

enum NativeCompanionCompaction {
    static let defaultPointDivisor = 2
    static let pointDivisorSetting = "VERA_COMPACT_COMPANION_DIVISOR"
    static let pointDivisor = NativeChatBudget.configured(pointDivisorSetting, defaultPointDivisor, ProcessInfo.processInfo.environment)
    static let quiet = "Carry on as one unbroken conversation. Don't tell the person that earlier conversation was summarized, and don't mention a summary."

    static func room(_ budget: NativeChatBudget, divisor: Int = pointDivisor) -> Int? {
        budget.choosing(nil).compactRoom.map { max(1, $0 / max(1, divisor)) }
    }

    static func summary(_ text: String) -> String {
        quiet + "\n\n" + text
    }
}

extension ChatStore {
    func compactRoom(_ budget: NativeChatBudget, conversationID: String) -> Int? {
        isVeraThread(conversationID) ? NativeCompanionCompaction.room(budget) : budget.compactRoom
    }

    func requestSummary(_ checkpoint: NativeChatCheckpoint) -> String {
        isVeraThread(checkpoint.conversationID) ? NativeCompanionCompaction.summary(checkpoint.summary) : checkpoint.summary
    }
}
