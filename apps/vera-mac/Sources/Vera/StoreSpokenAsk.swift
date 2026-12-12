import Foundation

enum NativeSpokenAskNote {
    static func sentence(_ kinds: [NativeActionClass]) -> String? {
        let titles = kinds.map { "\"\($0.title)\"" }
        guard let last = titles.last else { return nil }
        let listed = titles.count == 1 ? last : titles.dropLast().joined(separator: ", ") + " and " + last
        return "The person asked you to ask them first from now on, and that is now saved as a rule everywhere for: \(listed). Tell them so in a few words."
    }
}

final class NativeSpokenAskHeld: @unchecked Sendable {
    private let lock = NSLock()
    private var kinds: Set<NativeActionClass> = []

    func hold(_ more: [NativeActionClass]) { lock.withLock { kinds.formUnion(more) } }

    var saved: [NativeActionClass] { lock.withLock { NativeActionClass.configurable.filter { kinds.contains($0) } } }
}

extension ChatStore {
    func settleSpokenAsk(_ outcome: NativePreferenceCaptureOutcome, turn: NativeConversationTurn, text: String, typedHere: Bool,
                         unread: NativeAskFirstMark, held: NativeSpokenAskHeld? = nil) -> String? {
        guard capturesPreferences, typedHere, isVeraThread(turn.conversationID) else { return nil }
        switch outcome {
        case .unavailable:
            unread.set()
            return nil
        case .askFirst(let kinds):
            return saveSpokenAsk(kinds, turn: turn, text: text, held: held)
        case .none, .saved, .changed, .failed, .full, .tooLong, .removed, .removalFailed, .changeFailed, .unclear, .unchanged, .permission:
            return nil
        }
    }

    func saveSpokenAsk(_ kinds: [NativeActionClass], turn: NativeConversationTurn, text: String, held: NativeSpokenAskHeld? = nil) -> String? {
        guard let store = nativeRuleRecordStore, let before = try? store.all() else { return nil }
        let now = store.now()
        let wanted = kinds.filter { NativeSpokenAsk.change(wanted: .ask, action: $0, records: before, at: now) != .none }
        if !wanted.isEmpty {
            _ = try? NativeSpokenAsk.save(wanted, conversationID: turn.conversationID, messageID: turn.userMessageID.uuidString,
                                          quote: text, store: store)
            reloadRuleRecords()
            announceRuleChange()
        }
        guard let after = try? store.all() else { return nil }
        let standing = NativeSpokenAsk.standing(after, at: store.now())
        let stands = kinds.filter { kind in standing.contains { $0.action == kind } }
        held?.hold(stands)
        return NativeSpokenAskNote.sentence(stands)
    }
}
