import Foundation
import GRDB

struct NativeDocumentHold: Equatable, Identifiable, Sendable {
    enum State: String, Codable, CaseIterable, Sendable {
        case waiting
        case allowed
        case declined
    }

    enum AnsweredBy: String, Codable, CaseIterable, Sendable {
        case card
        case typed
    }

    var id: String
    var conversationID: String
    var taskID: String?
    var scheduleID: String?
    var messageID: String?
    var title: String
    var ruleID: String
    var state: State
    var answeredBy: AnsweredBy?
    var createdAt: Date
    var answeredAt: Date?

    init(id: String = UUID().uuidString.lowercased(), conversationID: String, taskID: String? = nil, scheduleID: String? = nil,
         messageID: String? = nil, title: String, ruleID: String, state: State = .waiting, answeredBy: AnsweredBy? = nil,
         createdAt: Date = Date(), answeredAt: Date? = nil) {
        self.id = id
        self.conversationID = conversationID
        self.taskID = taskID
        self.scheduleID = scheduleID
        self.messageID = messageID
        self.title = title
        self.ruleID = ruleID
        self.state = state
        self.answeredBy = answeredBy
        self.createdAt = createdAt
        self.answeredAt = answeredAt
    }
}

struct NativeDocumentHoldStore: Sendable {
    let database: DatabaseQueue
    let now: @Sendable () -> Date

    init(database: DatabaseQueue, now: @escaping @Sendable () -> Date = { Date() }) {
        self.database = database
        self.now = now
    }

    static let migration = "nativeDocumentHoldsV54"

    static func migrate(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE native_document_holds (
                id TEXT PRIMARY KEY NOT NULL,
                conversation_id TEXT NOT NULL,
                task_id TEXT,
                schedule_id TEXT,
                message_id TEXT,
                title TEXT NOT NULL,
                rule_id TEXT NOT NULL,
                state TEXT NOT NULL CHECK(state IN ('waiting', 'allowed', 'declined')),
                answered_by TEXT CHECK(answered_by IS NULL OR answered_by IN ('card', 'typed')),
                created_at DOUBLE NOT NULL,
                answered_at DOUBLE,
                CHECK((state = 'waiting') = (answered_by IS NULL)),
                CHECK((answered_by IS NULL) = (answered_at IS NULL))
            );
            CREATE UNIQUE INDEX native_document_holds_task ON native_document_holds(task_id) WHERE task_id IS NOT NULL;
            CREATE UNIQUE INDEX native_document_holds_message ON native_document_holds(message_id) WHERE message_id IS NOT NULL;
            CREATE INDEX native_document_holds_state ON native_document_holds(state, created_at);
            """)
    }

    private static let columns = "id, conversation_id, task_id, schedule_id, message_id, title, rule_id, state, answered_by, created_at, answered_at"

    private static func decode(_ row: Row) -> NativeDocumentHold? {
        guard let id: String = row["id"], let conversationID: String = row["conversation_id"], let title: String = row["title"],
              let ruleID: String = row["rule_id"], let state = NativeDocumentHold.State(rawValue: row["state"] ?? "") else { return nil }
        let rawBy: String? = row["answered_by"]
        let answeredBy = rawBy.flatMap(NativeDocumentHold.AnsweredBy.init(rawValue:))
        if rawBy != nil && answeredBy == nil { return nil }
        let created: Double = row["created_at"] ?? 0
        let answered: Double? = row["answered_at"]
        return NativeDocumentHold(id: id, conversationID: conversationID, taskID: row["task_id"], scheduleID: row["schedule_id"],
                                  messageID: row["message_id"], title: title, ruleID: ruleID, state: state, answeredBy: answeredBy,
                                  createdAt: Date(timeIntervalSince1970: created), answeredAt: answered.map(Date.init(timeIntervalSince1970:)))
    }

    private static func existing(_ db: Database, for hold: NativeDocumentHold) throws -> NativeDocumentHold? {
        if let taskID = hold.taskID,
           let found = try Row.fetchOne(db, sql: "SELECT \(columns) FROM native_document_holds WHERE task_id = ?", arguments: [taskID]).flatMap(decode) {
            return found
        }
        if let messageID = hold.messageID,
           let found = try Row.fetchOne(db, sql: "SELECT \(columns) FROM native_document_holds WHERE message_id = ?", arguments: [messageID]).flatMap(decode) {
            return found
        }
        return nil
    }

    @discardableResult
    func open(_ hold: NativeDocumentHold) throws -> NativeDocumentHold {
        let stamp = now()
        return try database.write { db in
            if let found = try Self.existing(db, for: hold) { return found }
            try db.execute(sql: """
                INSERT INTO native_document_holds(\(Self.columns))
                VALUES(?, ?, ?, ?, ?, ?, ?, 'waiting', NULL, ?, NULL)
                """, arguments: [hold.id, hold.conversationID, hold.taskID, hold.scheduleID, hold.messageID, hold.title, hold.ruleID,
                                 stamp.timeIntervalSince1970])
            guard let stored = try Row.fetchOne(db, sql: "SELECT \(Self.columns) FROM native_document_holds WHERE id = ?", arguments: [hold.id])
                .flatMap(Self.decode) else { throw NativeRuleRecordError.notFound }
            return stored
        }
    }

    func hold(id: String) throws -> NativeDocumentHold? {
        try database.read { db in
            try Row.fetchOne(db, sql: "SELECT \(Self.columns) FROM native_document_holds WHERE id = ?", arguments: [id]).flatMap(Self.decode)
        }
    }

    func waiting() throws -> [NativeDocumentHold] {
        try database.read { db in
            try Row.fetchAll(db, sql: "SELECT \(Self.columns) FROM native_document_holds WHERE state = 'waiting' ORDER BY created_at, id")
                .compactMap(Self.decode)
        }
    }

    @discardableResult
    func answer(id: String, allow: Bool, by answeredBy: NativeDocumentHold.AnsweredBy) throws -> Bool {
        let stamp = now().timeIntervalSince1970
        let state: NativeDocumentHold.State = allow ? .allowed : .declined
        return try database.write { db in
            try db.execute(sql: """
                UPDATE native_document_holds SET state = ?, answered_by = ?, answered_at = ?
                WHERE id = ? AND state = 'waiting'
                """, arguments: [state.rawValue, answeredBy.rawValue, stamp, id])
            return db.changesCount == 1
        }
    }

    @discardableResult
    func remove(conversationID: String) throws -> Int {
        try database.write { db in
            try db.execute(sql: "DELETE FROM native_document_holds WHERE conversation_id = ?", arguments: [conversationID])
            return db.changesCount
        }
    }
}
