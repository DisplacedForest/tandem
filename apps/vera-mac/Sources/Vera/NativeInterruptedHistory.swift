import Foundation
import GRDB

enum NativeKeptExchange: String, Codable, Sendable {
    case text
    case calls
}

enum NativeInterruptedEnd: String, Codable, Sendable {
    case stopped
    case failed
}

enum NativeInterruptedHistory {
    static let mark = "may_have_happened"
    static let stoppedNote = "The previous reply in this conversation was stopped before it finished."
    static let failedNote = "The previous reply in this conversation failed before it finished."

    static func end(_ message: Message) -> NativeInterruptedEnd {
        ReplyStatus.stoppedByPerson(message.failure) ? .stopped : .failed
    }

    static func note(_ history: [NativeTurnHistoryMessage], current: UUID) -> String? {
        guard let index = history.firstIndex(where: { $0.id == current }), index > 0,
              history[index - 1].role == "assistant", let end = history[index - 1].interrupted else { return nil }
        return end == .stopped ? stoppedNote : failedNote
    }

    static func whole(_ request: String) -> Bool {
        guard let data = request.data(using: .utf8) else { return false }
        return (try? JSONSerialization.jsonObject(with: data)) is [String: Any]
    }

    static func result(_ activity: NativeToolActivity) -> String? {
        guard let saved = activity.result else { return nil }
        guard activity.unconfirmed == true else { return saved }
        guard let data = saved.data(using: .utf8), var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return "{\"" + mark + "\":true}"
        }
        object[mark] = true
        guard let marked = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return saved }
        return String(decoding: marked, as: UTF8.self)
    }

    static func steps(_ message: Message) -> [NativeToolActivity] {
        message.toolActivities.compactMap { activity in
            guard !NativeCompanionProfileTools.retired(activity), whole(activity.request), let sent = result(activity) else { return nil }
            var step = activity
            step.result = sent
            step.progress = nil
            return step
        }
    }

    static func words(_ message: Message, keeps: NativeKeptExchange) -> String {
        guard keeps == .text else { return "" }
        var text = message.text
        if let appWritten = text.range(of: NativeToolLoop.unfinishedLead) { text = String(text[..<appWritten.lowerBound]) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func shaped(_ message: Message, keeps: NativeKeptExchange) -> Message? {
        guard message.role == .assistant, message.state == .interrupted else { return nil }
        let text = words(message, keeps: keeps)
        let sent = steps(message)
        guard !text.isEmpty || !sent.isEmpty else { return nil }
        return Message(id: message.id, role: .assistant, text: text, createdAt: message.createdAt, toolActivities: sent)
    }

    static let stoppedWork = "{\"started\":true,\"stopped_before_finishing\":true}"

    static func stopped(_ work: NativeTaskReference) -> Bool {
        work.cancelRequested || work.snapshot?.state == .canceled
    }

    static func started(by reply: UUID, in references: [NativeTaskReference]) -> [Bool]? {
        let works = references.filter { $0.origin.assistantMessageID == reply }.sorted { ($0.origin.index ?? 0) < ($1.origin.index ?? 0) }
        return works.isEmpty ? nil : works.map(stopped)
    }

    static func settled(_ messages: [Message], history: [NativeTurnHistoryMessage], started: (UUID) -> [Bool]?) -> [Message] {
        let kept = Set(history.filter { $0.interrupted != nil }.map(\.id))
        guard !kept.isEmpty else { return messages }
        return messages.map { message in
            guard kept.contains(message.id) else { return message }
            let starts = message.toolActivities.indices.filter { message.toolActivities[$0].toolID == NativeTaskTools.toolID }
            guard !starts.isEmpty, let works = started(message.id), works.count == starts.count else { return message }
            var copy = message
            for (slot, stopped) in zip(starts, works) where stopped { copy.toolActivities[slot].result = stoppedWork }
            return copy
        }
    }

    static func marked(_ turns: [NativeConversationTurn]) -> Set<UUID> {
        Set(turns.filter { $0.keptExchange != nil }.map(\.assistantMessageID))
    }
}

extension LocalChatRepository {
    static func keptReplies(conversationID: String, db: Database) throws -> Set<UUID> {
        let records = try String.fetchAll(db, sql: "SELECT record_json FROM native_conversation_turns WHERE conversation_id=?", arguments: [conversationID])
        return NativeInterruptedHistory.marked(records.compactMap { try? JSONDecoder().decode(NativeConversationTurn.self, from: Data($0.utf8)) })
    }
}
