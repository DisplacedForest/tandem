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
    static let noteLead = "A note from the app, not from the person: the previous reply in this conversation "
    static let stoppedNote = noteLead + "was stopped before it finished."
    static let failedNote = noteLead + "failed before it finished."
    static let workNote = " It had started work, and that work was stopped before it produced anything. That work is not running and nothing will arrive from it."
    static let askedNote = " It had started work, and that work was told to stop with it. It has not confirmed that it stopped."
    static let noteTail = " Bring this up only if the person asks about that reply or its work."

    static func end(_ message: Message) -> NativeInterruptedEnd {
        ReplyStatus.chosenStop(message.failure) ? .stopped : .failed
    }

    static func note(_ history: [NativeTurnHistoryMessage], current: UUID, messages: [Message] = [], directlyAfter: UUID?? = nil) -> String? {
        guard let index = history.firstIndex(where: { $0.id == current }), index > 0,
              history[index - 1].role == "assistant", let end = history[index - 1].interrupted else { return nil }
        let reply = history[index - 1].id
        if let directlyAfter, directlyAfter != reply { return nil }
        let results = messages.first { $0.id == reply }?.toolActivities.map(\.result) ?? []
        let work = results.contains(stoppedWork) ? workNote : results.contains(askedWork) ? askedNote : ""
        return (end == .stopped ? stoppedNote : failedNote) + work + noteTail
    }

    static func beside(_ messages: [NativeChatMessage], note: String?) -> [NativeChatMessage] {
        guard let note, let index = NativePreferenceBeside.latestRequest(messages) else { return messages }
        var result = messages
        let said = messages[index].content
        result[index] = NativePreferenceBeside.replaced(messages[index], content: said.isEmpty ? note : said + "\n\n" + note)
        return result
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

    static let stoppedWork = "{\"detail\":\"This work was started and then stopped before it produced anything. It is not running and nothing will arrive from it.\",\"status\":\"stopped\"}"

    static let askedWork = "{\"detail\":\"This work was started and then told to stop when the reply was stopped. It has not confirmed that it stopped.\",\"status\":\"stop requested\"}"

    static func stopped(_ work: NativeTaskReference) -> String? {
        if work.snapshot?.state == .canceled { return stoppedWork }
        guard work.cancelRequested, work.snapshot?.state != .completed, work.snapshot?.state != .failed else { return nil }
        return askedWork
    }

    static func started(by reply: UUID, in references: [NativeTaskReference]) -> [String?]? {
        let works = references.filter { $0.origin.assistantMessageID == reply }.sorted { ($0.origin.index ?? 0) < ($1.origin.index ?? 0) }
        return works.isEmpty ? nil : works.map(stopped)
    }

    static func settled(_ messages: [Message], history: [NativeTurnHistoryMessage], started: (UUID) -> [String?]?) -> [Message] {
        let kept = Set(history.filter { $0.interrupted != nil }.map(\.id))
        guard !kept.isEmpty else { return messages }
        return messages.map { message in
            guard kept.contains(message.id) else { return message }
            let starts = message.toolActivities.indices.filter { message.toolActivities[$0].toolID == NativeTaskTools.toolID }
            guard !starts.isEmpty, let works = started(message.id), works.count == starts.count else { return message }
            var copy = message
            for (slot, fact) in zip(starts, works) { if let fact { copy.toolActivities[slot].result = fact } }
            return copy
        }
    }

    static func without(_ messages: [NativeChatMessage], note: String?) -> [NativeChatMessage] {
        guard let note, let index = NativePreferenceBeside.latestRequest(messages) else { return messages }
        let content = Array(messages[index].content.utf8)
        let alone = Array(note.utf8)
        let after = Array(("\n\n" + note).utf8)
        var result = messages
        if content == alone {
            result[index] = NativePreferenceBeside.replaced(messages[index], content: "")
        } else if content.count > after.count, content.suffix(after.count).elementsEqual(after) {
            result[index] = NativePreferenceBeside.replaced(messages[index], content: String(decoding: content.dropLast(after.count), as: UTF8.self))
        }
        return result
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

@MainActor
extension ChatStore {
    func compactBeforeSend(turn: NativeConversationTurn, history: [NativeChatMessage], beside note: String?,
                           measure: @Sendable ([NativeChatMessage]) -> NativeChatBudget) async throws -> [NativeChatMessage]? {
        guard let note else { return try await compactBeforeSend(turn: turn, history: history, measure: measure) }
        let bare = NativeInterruptedHistory.without(history, note: note)
        let changed = try await compactBeforeSend(turn: turn, history: bare) { measure(NativeInterruptedHistory.beside($0, note: note)) }
        return changed.map { NativeInterruptedHistory.beside($0, note: note) }
    }
}
