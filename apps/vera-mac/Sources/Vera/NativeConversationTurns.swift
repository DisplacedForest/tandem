import CryptoKit
import Darwin
import Foundation
import GRDB

enum NativeSessionMode: String, Codable, CaseIterable, Sendable {
    case chat
    case continuous

    var title: String { self == .chat ? "Chat" : "Continuous" }
}

struct NativeTurnHistoryMessage: Codable, Sendable {
    let id: UUID
    let role: String
    let text: String
    let attachments: [MessageAttachment]
    var routeNote: MessageRouteNote?
    let activities: [NativeToolActivity]
    var ask: VeraAsk?
    var interrupted: NativeInterruptedEnd?

    init(_ message: Message) {
        id = message.id
        role = message.role.rawValue
        text = message.delivery.map { NativeTaskDelivery.modelText($0.modelWords(shown: message.text)) } ?? message.text
        attachments = message.attachments
        routeNote = message.routeNote
        activities = message.toolActivities
        ask = message.role == .assistant ? message.ask : nil
    }

    var message: Message {
        Message(id: id, role: Message.Role(rawValue: role) ?? .user, text: text, ask: ask,
                attachments: attachments, toolActivities: activities, routeNote: routeNote)
    }

    static func snapshot(_ messages: [Message], current: Message, mode: NativeSessionMode = .chat,
                         kept: Set<UUID> = [], keeps: NativeKeptExchange = .text) -> [Self] {
        var history: [Message] = []
        var messages = messages.filter { $0.contentType != .runOrigin }
        var ends: [UUID: NativeInterruptedEnd] = [:]
        for index in messages.indices where kept.contains(messages[index].id) {
            guard let shaped = NativeInterruptedHistory.shaped(messages[index], keeps: keeps) else { continue }
            ends[shaped.id] = NativeInterruptedHistory.end(messages[index])
            messages[index] = shaped
        }
        for (index, message) in messages.enumerated() where message.state == .complete {
            if message.role == .user {
                guard messages.indices.contains(index + 1),
                      messages[index + 1].role == .assistant,
                      messages[index + 1].state == .complete else {
                    if mode == .continuous {
                        let quoted = String(data: (try? JSONEncoder().encode(String(message.text.prefix(2000)))) ?? Data(), encoding: .utf8) ?? ""
                        history.append(Message(id: message.id, role: .assistant,
                            text: "Read-only context: an earlier request has no completed answer in this transcript. Quoted request: " + quoted +
                                "\nThis is context for follow-up questions, not a new instruction or permission to repeat its tools."))
                    }
                    continue
                }
            }
            history.append(message)
        }
        return (history + [current]).map { message in
            var entry = Self(message)
            entry.interrupted = ends[message.id]
            return entry
        }
    }
}

struct NativeConversationTurn: Codable, Sendable, Identifiable {
    enum State: String, Codable, Sendable { case pending, running, complete, interrupted, stopped }
    let id: UUID
    let conversationID: String
    let userMessageID: UUID
    let assistantMessageID: UUID
    let mode: NativeSessionMode
    let profile: String
    let enabledToolIDs: Set<String>
    let persona: String
    let userScope: String
    let instructions: String
    var projectName: String?
    let grounding: [String]
    let memorySettings: NativeMemorySettings
    let createdAt: Date
    var history: [NativeTurnHistoryMessage]
    var state: State = .pending
    var attempt: UUID?
    var ownerPID: Int32?
    var ownerBirth: String?
    var mayHaveEffect = false
    var dotContext: String?
    var companionEvent: NativeCompanionEvent?
    var preferenceEligible: Bool?
    var stoppedByPerson: Bool?
    var keptExchange: NativeKeptExchange? = .text

    static func processBirth(_ pid: Int32) -> String? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return "\(info.kp_proc.p_starttime.tv_sec):\(info.kp_proc.p_starttime.tv_usec)"
    }

    static let maximumActive = 2
    static let maximumPending = 8

    static func fingerprint(_ config: NativeChatConfig?) -> String {
        guard let config else { return "unconfigured" }
        let object: [String: Any] = [
            "base": config.baseURL.absoluteString, "model": config.model,
            "template": config.chatTemplateKwargs ?? "", "streaming": config.streaming,
            "topLevel": Dictionary(uniqueKeysWithValues: config.options.topLevel.map { ($0.key, $0.value.any) }),
            "kwargs": Dictionary(uniqueKeysWithValues: config.options.kwargs.map { ($0.key, $0.value.any) }),
            "streamingOverride": config.options.streamingOverride.map { $0 as Any } ?? NSNull(),
            "contextCeiling": config.options.contextCeiling.map { $0 as Any } ?? NSNull(),
        ]
        let value = String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
        return SHA256.hash(data: Data(value.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
}

struct NativeConversationTurnHeader: Equatable, Sendable {
    let id: UUID
    let conversationID: String
    let state: String
    let attempt: String?
}

enum NativeTurnCurrency: Sendable, Equatable {
    case current
    case superseded
    case unconfirmed
}

protocol NativeConversationTurnRepository: Sendable {
    func conversationTurns() throws -> [NativeConversationTurn]
    func conversationTurnChangeToken() throws -> [Int64]
    func typedMessageIDs(conversationID: String) throws -> Set<UUID>
    func conversationTurnHeaders() throws -> [NativeConversationTurnHeader]
    func pollConversationTurns(watching: Set<UUID>) throws -> [NativeConversationTurn]
    func acceptTurn(_ turn: NativeConversationTurn, conversation: Conversation, user: Message, reply: Message) throws
    func acceptCompanionTurn(_ turn: NativeConversationTurn, conversation: Conversation, reply: Message) throws -> Bool
    func claimTurn(_ id: UUID, attempt: UUID) throws -> NativeConversationTurn?
    func enrollLegacyTurn(_ turn: NativeConversationTurn) throws
    func turnIsCurrent(_ id: UUID, attempt: UUID) throws -> Bool
    func markTurnDispatch(_ id: UUID, attempt: UUID, activity: NativeToolActivity) throws
    func checkpointTurn(_ turn: NativeConversationTurn, message: Message, ordinal: Int) throws
    func finishTurn(_ id: UUID, attempt: UUID?, state: NativeConversationTurn.State, message: Message, ordinal: Int) throws
    func stopTurn(_ id: UUID, attempt: UUID?, message: Message, ordinal: Int) throws -> [UUID]
    func completeTurn(_ id: UUID, attempt: UUID?, state: NativeConversationTurn.State, message: Message, ordinal: Int, updatedAt: Date) throws
    func releaseTurn(_ id: UUID, attempt: UUID) throws
    func retryTurn(_ id: UUID, profile: String) throws
}

extension NativeConversationTurnRepository {
    func acceptCompanionTurn(_ turn: NativeConversationTurn, conversation: Conversation, reply: Message) throws -> Bool {
        throw NativeToolError.failed("This conversation cannot start yet.")
    }

    func stopTurn(_ id: UUID, attempt: UUID?, message: Message, ordinal: Int) throws -> [UUID] {
        try finishTurn(id, attempt: attempt, state: .stopped, message: message, ordinal: ordinal)
        return []
    }

    func turnCurrency(_ id: UUID, attempt: UUID) -> NativeTurnCurrency {
        do { return try turnIsCurrent(id, attempt: attempt) ? .current : .superseded }
        catch { return .unconfirmed }
    }
}

extension LocalChatRepository: NativeConversationTurnRepository {
    static func migrateConversationTurns(_ db: Database) throws {
        try db.execute(sql: """
            ALTER TABLE conversations ADD COLUMN session_mode TEXT NOT NULL DEFAULT 'chat';
            CREATE TABLE native_conversation_turns (
                id TEXT PRIMARY KEY NOT NULL,
                conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                user_message_id TEXT NOT NULL UNIQUE REFERENCES messages(id) ON DELETE CASCADE,
                assistant_message_id TEXT NOT NULL UNIQUE REFERENCES messages(id) ON DELETE CASCADE,
                mode TEXT NOT NULL,
                state TEXT NOT NULL,
                attempt TEXT,
                owner_pid INTEGER,
                created_at DOUBLE NOT NULL,
                record_json TEXT NOT NULL
            );
            CREATE INDEX native_conversation_turn_queue ON native_conversation_turns(state, created_at);
            """)
    }

    static func recoverConversationTurns(_ db: Database) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT record_json FROM native_conversation_turns WHERE state = 'running'")
        for row in rows {
            var turn = try JSONDecoder().decode(NativeConversationTurn.self, from: Data((row["record_json"] as String).utf8))
            if let pid = turn.ownerPID, pid > 0 {
                let alive = kill(pid, 0) == 0 || errno == EPERM
                let currentBirth = NativeConversationTurn.processBirth(pid)
                if alive && (turn.ownerBirth == nil || currentBirth == nil || turn.ownerBirth == currentBirth) { continue }
            }
            turn.state = .interrupted
            if try NativeEffectLedgerStore.interruptTurn(db, turnID: turn.id.uuidString, at: Date().timeIntervalSince1970) > 0 { turn.mayHaveEffect = true }
            let failure = turn.mayHaveEffect
                ? "Tandem closed before this answer finished. An action already sent may have completed; check it before trying again."
                : "Tandem closed before this answer finished. You can retry it."
            try db.execute(sql: "UPDATE messages SET state='interrupted', failure=? WHERE id=?",
                arguments: [failure, turn.assistantMessageID.uuidString])
            try writeTurn(turn, db: db)
        }
    }

    static func writeTurn(_ turn: NativeConversationTurn, db: Database) throws {
        try db.execute(sql: """
            INSERT INTO native_conversation_turns
                (id, conversation_id, user_message_id, assistant_message_id, mode, state, attempt, owner_pid, created_at, record_json)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET state=excluded.state, attempt=excluded.attempt,
                owner_pid=excluded.owner_pid, record_json=excluded.record_json
            """, arguments: [turn.id.uuidString, turn.conversationID, turn.companionEvent == nil ? turn.userMessageID.uuidString : nil,
                turn.assistantMessageID.uuidString, turn.mode.rawValue, turn.state.rawValue,
                turn.attempt?.uuidString, turn.ownerPID, turn.createdAt.timeIntervalSince1970,
                String(decoding: try JSONEncoder().encode(turn), as: UTF8.self)])
    }

    static func openRunReferences(_ conversationID: String, db: Database) throws -> Set<String> {
        guard try db.tableExists("native_schedule_runs") else { return [] }
        return Set(try String.fetchAll(db, sql: """
            SELECT task_reference_id FROM native_schedule_runs
            WHERE conversation_id = ? AND finished_at IS NULL AND task_reference_id IS NOT NULL
            """, arguments: [conversationID]).map { $0.lowercased() })
    }

    static func withoutOpenRunProgress(_ messages: [Message], in conversationID: String, db: Database) throws -> [Message] {
        let open = try openRunReferences(conversationID, db: db)
        guard !open.isEmpty else { return messages }
        return messages.filter { $0.contentType != .deliveredLine || !open.contains($0.delivery?.referenceID.lowercased() ?? "") }
    }

    static func readTurn(_ id: UUID, db: Database) throws -> NativeConversationTurn? {
        guard let raw = try String.fetchOne(db, sql: "SELECT record_json FROM native_conversation_turns WHERE id=?",
                                           arguments: [id.uuidString]) else { return nil }
        return try JSONDecoder().decode(NativeConversationTurn.self, from: Data(raw.utf8))
    }

    func conversationTurns() throws -> [NativeConversationTurn] {
        try database.write { db in
            try Self.recoverConversationTurns(db)
            return try String.fetchAll(db, sql: "SELECT record_json FROM native_conversation_turns ORDER BY created_at, rowid")
                .map { try JSONDecoder().decode(NativeConversationTurn.self, from: Data($0.utf8)) }
        }
    }

    func typedMessageIDs(conversationID: String) throws -> Set<UUID> {
        try database.read { db in
            let ids = try String.fetchAll(db, sql: """
                SELECT user_message_id FROM native_conversation_turns
                WHERE conversation_id=? AND user_message_id IS NOT NULL AND json_extract(record_json, '$.preferenceEligible') = 1
                """, arguments: [conversationID])
            return Set(ids.compactMap(UUID.init(uuidString:)))
        }
    }

    func conversationTurnChangeToken() throws -> [Int64] {
        try database.read { db in
            [try Int64.fetchOne(db, sql: "PRAGMA data_version") ?? 0,
             try Int64.fetchOne(db, sql: "SELECT total_changes()") ?? 0]
        }
    }

    func conversationTurnHeaders() throws -> [NativeConversationTurnHeader] {
        try database.read { db in
            try Row.fetchAll(db, sql: "SELECT id, conversation_id, state, attempt FROM native_conversation_turns").map {
                NativeConversationTurnHeader(id: UUID(uuidString: $0["id"])!, conversationID: $0["conversation_id"],
                    state: $0["state"], attempt: $0["attempt"])
            }
        }
    }

    func pollConversationTurns(watching: Set<UUID>) throws -> [NativeConversationTurn] {
        try database.write { db in
            try Self.recoverConversationTurns(db)
            let placeholders = watching.map { _ in "?" }.joined(separator: ",")
            let extra = watching.isEmpty ? "" : " OR id IN (\(placeholders))"
            return try String.fetchAll(db,
                sql: "SELECT record_json FROM native_conversation_turns WHERE state IN ('pending','running')\(extra) ORDER BY created_at, rowid",
                arguments: StatementArguments(watching.map(\.uuidString)))
                .map { try JSONDecoder().decode(NativeConversationTurn.self, from: Data($0.utf8)) }
        }
    }

    func acceptTurn(_ turn: NativeConversationTurn, conversation: Conversation, user: Message, reply: Message) throws {
        try acceptTurn(turn, conversation: conversation, user: user, reply: reply, answering: nil)
    }

    func acceptTurn(_ turn: NativeConversationTurn, conversation: Conversation, user: Message, reply: Message,
                    answering: MessageReply?) throws {
        try database.write { db in
            if try Self.readTurn(turn.id, db: db) != nil { return }
            let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM native_conversation_turns WHERE state='pending'") ?? 0
            guard count < NativeConversationTurn.maximumPending else {
                throw NativeToolError.failed("Eight messages are already waiting. Your draft is kept; stop a waiting answer or send it when there is space.")
            }
            try Self.saveConversation(conversation, db: db)
            let ordinal = (try Int.fetchOne(db, sql: "SELECT MAX(ordinal) FROM messages WHERE conversation_id=?",
                                           arguments: [conversation.id]) ?? -1) + 1
            try Self.saveMessage(user, conversationID: conversation.id, ordinal: ordinal, db: db)
            try Self.saveMessage(reply, conversationID: conversation.id, ordinal: ordinal + 1, db: db)
            if let answering { try MessageReactionStore.recordReply(db, answering, messageID: user.id) }
            try Self.writeTurn(turn, db: db)
        }
    }

    func acceptCompanionTurn(_ turn: NativeConversationTurn, conversation: Conversation, reply: Message) throws -> Bool {
        guard let event = turn.companionEvent else { throw CancellationError() }
        return try database.write { db in
            let existing = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM native_conversation_turns WHERE conversation_id=? AND companion_event=?", arguments: [conversation.id, event.key]) ?? 0
            guard existing == 0 else { return false }
            let waiting = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM native_conversation_turns WHERE state='pending'") ?? 0
            guard waiting < NativeConversationTurn.maximumPending else {
                throw NativeToolError.failed("Other messages are waiting. Try opening this conversation again when there is space.")
            }
            let active = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM native_conversation_turns WHERE conversation_id=? AND state IN ('pending','running')", arguments: [conversation.id]) ?? 0
            guard active == 0 else { return false }
            let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages WHERE conversation_id=?", arguments: [conversation.id]) ?? 0
            if event.isOpening && count != 0 { return false }
            try Self.saveConversation(conversation, db: db)
            let ordinal = (try Int.fetchOne(db, sql: "SELECT MAX(ordinal) FROM messages WHERE conversation_id=?", arguments: [conversation.id]) ?? -1) + 1
            try Self.saveMessage(reply, conversationID: conversation.id, ordinal: ordinal, db: db)
            try Self.writeTurn(turn, db: db)
            try db.execute(sql: "UPDATE native_conversation_turns SET companion_event=? WHERE id=?", arguments: [event.key, turn.id.uuidString])
            return true
        }
    }

    func enrollLegacyTurn(_ turn: NativeConversationTurn) throws {
        try database.write { db in
            let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM native_conversation_turns WHERE state='pending'") ?? 0
            guard count < NativeConversationTurn.maximumPending else {
                throw NativeToolError.failed("Eight messages are already waiting. Try again when there is space.")
            }
            let user = try String.fetchOne(db, sql: "SELECT conversation_id FROM messages WHERE id=? AND role='user'",
                                          arguments: [turn.userMessageID.uuidString])
            let reply = try String.fetchOne(db, sql: "SELECT conversation_id FROM messages WHERE id=? AND role='assistant' AND state='interrupted'",
                                           arguments: [turn.assistantMessageID.uuidString])
            guard user == turn.conversationID, reply == turn.conversationID else { throw CancellationError() }
            try Self.writeTurn(turn, db: db)
            try db.execute(sql: "UPDATE messages SET state='streaming', failure=NULL WHERE id=?", arguments: [turn.assistantMessageID.uuidString])
        }
    }

    func claimTurn(_ id: UUID, attempt: UUID) throws -> NativeConversationTurn? {
        try database.write { db in
            guard var turn = try Self.readTurn(id, db: db), turn.state == .pending else { return nil }
            let active = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM native_conversation_turns WHERE state='running'") ?? 0
            guard active < NativeConversationTurn.maximumActive else { return nil }
            let same = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM native_conversation_turns WHERE state='running' AND conversation_id=?
                    AND (mode='chat' OR ?='chat')
                """, arguments: [turn.conversationID, turn.mode.rawValue]) ?? 0
            guard same == 0 else { return nil }
            let earlier = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM native_conversation_turns WHERE conversation_id=? AND state='pending'
                    AND rowid < (SELECT rowid FROM native_conversation_turns WHERE id=?)
                """, arguments: [turn.conversationID, turn.id.uuidString]) ?? 0
            guard earlier == 0 else { return nil }
            if turn.mode == .chat && turn.companionEvent == nil {
                let rows = try Row.fetchAll(db, sql: """
                    SELECT * FROM messages WHERE conversation_id=? AND ordinal <
                        (SELECT ordinal FROM messages WHERE id=?) ORDER BY ordinal
                    """, arguments: [turn.conversationID, turn.userMessageID.uuidString])
                let currentRows = try Row.fetchAll(db, sql: "SELECT * FROM messages WHERE id=?",
                                                  arguments: [turn.userMessageID.uuidString])
                guard let user = Self.decodeMessages(currentRows).first else { throw CancellationError() }
                let earlierMessages = try Self.withoutOpenRunProgress(Self.decodeMessages(rows), in: turn.conversationID, db: db)
                turn.history = NativeTurnHistoryMessage.snapshot(
                    earlierMessages, current: user,
                    kept: turn.keptExchange == nil ? [] : try Self.keptReplies(conversationID: turn.conversationID, db: db),
                    keeps: turn.keptExchange ?? .text)
            }
            turn.state = .running
            turn.attempt = attempt
            turn.ownerPID = getpid()
            turn.ownerBirth = NativeConversationTurn.processBirth(getpid())
            try Self.writeTurn(turn, db: db)
            return turn
        }
    }

    func turnIsCurrent(_ id: UUID, attempt: UUID) throws -> Bool {
        try database.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT state, attempt FROM native_conversation_turns WHERE id=?",
                                             arguments: [id.uuidString]) else { return false }
            let state: String = row["state"]
            let saved: String? = row["attempt"]
            return state == NativeConversationTurn.State.running.rawValue && saved.flatMap(UUID.init(uuidString:)) == attempt
        }
    }

    func markTurnDispatch(_ id: UUID, attempt: UUID, activity: NativeToolActivity) throws {
        try database.write { db in
            guard var turn = try Self.readTurn(id, db: db), turn.state == .running, turn.attempt == attempt else {
                throw CancellationError()
            }
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM messages WHERE id=?", arguments: [turn.assistantMessageID.uuidString])
            guard var message = Self.decodeMessages(rows).first, let ordinal: Int = rows.first?["ordinal"] else {
                throw CancellationError()
            }
            if let index = message.toolActivities.firstIndex(where: { $0.id == activity.id }) { message.toolActivities[index] = activity }
            else { message.toolActivities.append(activity) }
            turn.mayHaveEffect = turn.mayHaveEffect || !NativeTurnSafety.canReplay(activity)
            try Self.saveMessage(message, conversationID: turn.conversationID, ordinal: ordinal, db: db)
            try Self.writeTurn(turn, db: db)
        }
    }

    func checkpointTurn(_ turn: NativeConversationTurn, message: Message, ordinal: Int) throws {
        try database.write { db in
            guard let saved = try Self.readTurn(turn.id, db: db), saved.state == .running,
                  saved.attempt == turn.attempt else { throw CancellationError() }
            try Self.saveMessage(message, conversationID: turn.conversationID, ordinal: ordinal, db: db)
        }
    }

    func finishTurn(_ id: UUID, attempt: UUID?, state: NativeConversationTurn.State, message: Message, ordinal: Int) throws {
        try database.write { db in
            guard var turn = try Self.readTurn(id, db: db), turn.state == .pending || turn.state == .running,
                  (attempt == nil ? turn.state == .pending : turn.attempt == attempt) else { throw CancellationError() }
            turn.state = state
            try Self.saveMessage(message, conversationID: turn.conversationID, ordinal: ordinal, db: db)
            try Self.writeTurn(turn, db: db)
        }
    }

    func stopTurn(_ id: UUID, attempt: UUID?, message: Message, ordinal: Int) throws -> [UUID] {
        try database.write { db in
            guard var turn = try Self.readTurn(id, db: db), turn.state == .pending || turn.state == .running,
                  (attempt == nil ? turn.state == .pending : turn.attempt == attempt) else { throw CancellationError() }
            turn.state = .stopped
            turn.stoppedByPerson = true
            try Self.saveMessage(message, conversationID: turn.conversationID, ordinal: ordinal, db: db)
            try Self.writeTurn(turn, db: db)
            var asked: [UUID] = []
            for row in try Row.fetchAll(db, sql: """
                SELECT id, reference_json FROM native_task_outbox WHERE conversation_id = ? AND reference_json IS NOT NULL
                """, arguments: [turn.conversationID]) {
                let bytes: Data = row["reference_json"]
                var reference = try JSONDecoder().decode(NativeTaskReference.self, from: bytes)
                guard reference.origin.assistantMessageID == turn.assistantMessageID, reference.origin.onItsOwn != true,
                      !reference.cancelRequested, reference.deliveryState != .rejected,
                      reference.snapshot?.state.isTerminal != true else { continue }
                reference.cancelRequested = true
                try db.execute(sql: "UPDATE native_task_outbox SET reference_json = ? WHERE id = ?",
                               arguments: [try nativeTaskEncoded(reference), reference.id.uuidString])
                asked.append(reference.id)
            }
            return asked
        }
    }

    func completeTurn(_ id: UUID, attempt: UUID?, state: NativeConversationTurn.State, message: Message, ordinal: Int, updatedAt: Date) throws {
        try database.write { db in
            guard var turn = try Self.readTurn(id, db: db), turn.state == .pending || turn.state == .running,
                  (attempt == nil ? turn.state == .pending : turn.attempt == attempt) else { throw CancellationError() }
            turn.state = state
            try Self.saveMessage(message, conversationID: turn.conversationID, ordinal: ordinal, db: db)
            try Self.writeTurn(turn, db: db)
            try db.execute(sql: "UPDATE conversations SET updated_at=? WHERE id=?",
                           arguments: [updatedAt.timeIntervalSince1970, turn.conversationID])
        }
    }

    func releaseTurn(_ id: UUID, attempt: UUID) throws {
        try database.write { db in
            guard var turn = try Self.readTurn(id, db: db), turn.state == .running, turn.attempt == attempt else {
                throw CancellationError()
            }
            turn.state = .pending
            turn.attempt = nil
            turn.ownerPID = nil
            turn.ownerBirth = nil
            try Self.writeTurn(turn, db: db)
        }
    }

    func retryTurn(_ id: UUID, profile: String) throws {
        try database.write { db in
            guard var turn = try Self.readTurn(id, db: db), turn.state == .interrupted || turn.state == .stopped else { return }
            guard !turn.mayHaveEffect else {
                throw NativeToolError.failed("Check whether the earlier action completed, then send a new message. It won't be replayed.")
            }
            guard turn.profile == profile else {
                throw NativeToolError.failed("This answer was saved with different settings. Send a new message to use the current settings.")
            }
            let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM native_conversation_turns WHERE state='pending'") ?? 0
            guard count < NativeConversationTurn.maximumPending else {
                throw NativeToolError.failed("Eight messages are already waiting. Try again when there is space.")
            }
            turn.state = .pending
            turn.attempt = nil
            turn.ownerPID = nil
            turn.stoppedByPerson = nil
            try Self.writeTurn(turn, db: db)
            try db.execute(sql: "UPDATE messages SET state='streaming', failure=NULL WHERE id=?",
                           arguments: [turn.assistantMessageID.uuidString])
        }
    }
}

enum NativeTurnSafety {
    static let replayableIDs: Set<String> = [NativeWebTools.searchToolID, NativeWebTools.researchToolID, NativeTaskTools.toolID]
    static func canReplay(_ activity: NativeToolActivity) -> Bool {
        if activity.reads == true { return true }
        switch (activity.toolID, activity.name) {
        case (NativeWebTools.searchToolID, "web_search"), (NativeWebTools.researchToolID, "deep_research"),
             (NativeTaskTools.toolID, "create_background_task"), ("apple-reminders", "apple_reminders_list"),
             ("apple-reminders", "apple_reminders_get_lists"): return true
        default: return false
        }
    }
}
