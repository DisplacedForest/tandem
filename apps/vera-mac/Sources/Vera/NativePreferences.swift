import Foundation
import GRDB

enum NativePreferenceKind: String, Codable, CaseIterable, Sendable {
    case style
    case action
    case other
}

enum NativePreferenceStrength: String, Codable, CaseIterable, Sendable {
    case hard
    case standing
}

enum NativePreferenceStatus: String, Codable, Sendable {
    case active
    case removed
}

struct NativePreferenceCheck: Codable, Equatable, Sendable {
    var forbidChars: [String]?
    var forbidPhrases: [String]?
    var forbidEmoji: Bool?
    var maxCharacters: Int?

    static let allowedKeys: Set<String> = ["forbidChars", "forbidPhrases", "forbidEmoji", "maxCharacters"]
    static let maximumItems = 20
    static let maximumPhraseCharacters = 120
    static let characterLimitRange = 1...100_000

    var isEmpty: Bool {
        (forbidChars ?? []).isEmpty && (forbidPhrases ?? []).isEmpty && forbidEmoji != true && maxCharacters == nil
    }

    var isValid: Bool {
        if let chars = forbidChars {
            guard !chars.isEmpty, chars.count <= Self.maximumItems,
                  chars.allSatisfy({ $0.count == 1 && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return false }
        }
        if let phrases = forbidPhrases {
            guard !phrases.isEmpty, phrases.count <= Self.maximumItems,
                  phrases.allSatisfy({ phrase in
                      let trimmed = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
                      return !trimmed.isEmpty && trimmed == phrase && phrase.count <= Self.maximumPhraseCharacters
                          && !phrase.contains(where: \.isNewline)
                  }) else { return false }
        }
        if let limit = maxCharacters, !Self.characterLimitRange.contains(limit) { return false }
        return true
    }

    static func validated(_ value: Any?) -> NativePreferenceCheck?? {
        guard let value, !(value is NSNull) else { return .some(nil) }
        guard let object = value as? [String: Any], Set(object.keys).isSubset(of: allowedKeys) else { return nil }
        var check = NativePreferenceCheck()
        if let raw = object["forbidChars"], !(raw is NSNull) {
            guard let list = raw as? [Any] else { return nil }
            let strings = list.compactMap { $0 as? String }
            guard strings.count == list.count else { return nil }
            check.forbidChars = strings
        }
        if let raw = object["forbidPhrases"], !(raw is NSNull) {
            guard let list = raw as? [Any] else { return nil }
            let strings = list.compactMap { $0 as? String }
            guard strings.count == list.count else { return nil }
            check.forbidPhrases = strings
        }
        if let raw = object["forbidEmoji"], !(raw is NSNull) {
            guard let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            check.forbidEmoji = number.boolValue
        }
        if let raw = object["maxCharacters"], !(raw is NSNull) {
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let exact = Int(exactly: number.doubleValue) else { return nil }
            check.maxCharacters = exact
        }
        guard check.isValid else { return nil }
        return .some(check.isEmpty ? nil : check)
    }

    static func merge(deterministic: NativePreferenceCheck?, classifier: NativePreferenceCheck?) -> NativePreferenceCheck? {
        guard let deterministic else { return classifier }
        guard let classifier else { return deterministic }
        var merged = classifier
        func union(_ base: [String]?, _ extra: [String]?) -> [String]? {
            let combined = (base ?? []) + (extra ?? []).filter { !(base ?? []).contains($0) }
            return combined.isEmpty ? nil : Array(combined.prefix(maximumItems))
        }
        merged.forbidChars = union(classifier.forbidChars, deterministic.forbidChars)
        merged.forbidPhrases = union(classifier.forbidPhrases, deterministic.forbidPhrases)
        if deterministic.forbidEmoji == true { merged.forbidEmoji = true }
        if merged.maxCharacters == nil { merged.maxCharacters = deterministic.maxCharacters }
        return merged.isValid ? merged : classifier
    }

    func encodedJSON() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) }
    }

    static func decodedJSON(_ raw: String?) -> NativePreferenceCheck? {
        guard let raw, let check = try? JSONDecoder().decode(NativePreferenceCheck.self, from: Data(raw.utf8)), check.isValid else { return nil }
        return check
    }
}

struct NativePreference: Identifiable, Equatable, Sendable {
    let id: String
    var quote: String?
    var sourceTurnID: String?
    var statement: String
    var kind: NativePreferenceKind
    var strength: NativePreferenceStrength
    var check: NativePreferenceCheck?
    var status: NativePreferenceStatus
    var createdAt: Date
    var updatedAt: Date
    var checkedCount: Int
    var caughtCount: Int
}

struct NativePreferenceProposal: Equatable, Sendable {
    var statement: String
    var kind: NativePreferenceKind
    var strength: NativePreferenceStrength
    var check: NativePreferenceCheck?
}

enum NativePreferenceCaptureOutcomeKind: String, Sendable {
    case none
    case saved
    case removed
}

struct NativePreferenceCaptureRecord: Equatable, Sendable {
    let turnID: String
    let conversationID: String
    let userMessageID: String
    let outcome: NativePreferenceCaptureOutcomeKind
    let preferenceID: String?
    var before: String? = nil
    var after: String? = nil
    var held: NativePreferenceHeld? = nil
}

struct NativePreferenceHeld: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case declined
        case ask
    }

    var kind: Kind
    var candidates: [String] = []
    var saved: [String] = []

    func encodedJSON() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) }
    }

    static func decodedJSON(_ raw: String?) -> NativePreferenceHeld? {
        guard let raw else { return nil }
        return try? JSONDecoder().decode(NativePreferenceHeld.self, from: Data(raw.utf8))
    }
}

struct NativePreferenceStoreError: Error, LocalizedError, Equatable {
    enum Reason: Equatable, Sendable { case empty, tooLong, full, missing, changed, stopped, failed }
    let reason: Reason

    var errorDescription: String? {
        switch reason {
        case .empty: return "Write the preference first."
        case .tooLong: return "Keep a preference under \(NativePreferenceStore.maximumStatementCharacters) characters."
        case .full: return "You have \(NativePreferenceStore.maximumActive) preferences. Remove one to add another."
        case .missing: return "That preference is no longer saved."
        case .changed: return "That preference changed before it could be removed."
        case .stopped: return "The answer stopped before the preference saved."
        case .failed: return "The preference did not save."
        }
    }
}

struct NativePreferenceStore: Sendable {
    static let maximumStatementCharacters = 300
    static let maximumActive = 40
    static let maximumQuoteCharacters = 2_000
    static let wordsMigration = "nativePreferenceCaptureWordsV47"

    let database: DatabaseQueue

    static func migrate(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE native_preferences (
                id TEXT PRIMARY KEY NOT NULL,
                quote TEXT,
                source_turn_id TEXT UNIQUE,
                statement TEXT NOT NULL,
                kind TEXT NOT NULL CHECK (kind IN ('style', 'action', 'other')),
                strength TEXT NOT NULL CHECK (strength IN ('hard', 'standing')),
                check_spec TEXT,
                status TEXT NOT NULL CHECK (status IN ('active', 'removed')),
                created_at DOUBLE NOT NULL,
                updated_at DOUBLE NOT NULL,
                checked_count INTEGER NOT NULL DEFAULT 0,
                caught_count INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX native_preferences_status ON native_preferences(status, created_at);
            CREATE TABLE native_preference_captures (
                turn_id TEXT PRIMARY KEY NOT NULL,
                conversation_id TEXT NOT NULL,
                user_message_id TEXT NOT NULL UNIQUE,
                outcome TEXT NOT NULL CHECK (outcome IN ('none', 'saved', 'removed')),
                preference_id TEXT,
                created_new INTEGER NOT NULL DEFAULT 0,
                prior_json TEXT,
                written_at DOUBLE,
                created_at DOUBLE NOT NULL
            );
            CREATE INDEX native_preference_captures_conversation ON native_preference_captures(conversation_id, created_at);
            """)
    }

    static func migrateWords(_ db: Database) throws {
        try db.execute(sql: """
            ALTER TABLE native_preference_captures ADD COLUMN before_statement TEXT;
            ALTER TABLE native_preference_captures ADD COLUMN after_statement TEXT;
            ALTER TABLE native_preference_captures ADD COLUMN held_json TEXT;
            """)
    }

    static func normalized(_ statement: String) -> String {
        let scalars = statement.lowercased().unicodeScalars.map { CharacterSet.punctuationCharacters.contains($0) ? " " : Character($0) }
        return String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func collapsed(_ statement: String) -> String {
        statement.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    static func cleanStatement(_ statement: String) -> String? {
        let value = collapsed(NativePreferenceRecognizer.named(statement))
        guard !value.isEmpty, value.count <= maximumStatementCharacters, !normalized(value).isEmpty else { return nil }
        return value
    }

    static func settingsStatement(_ statement: String) throws -> String {
        let value = collapsed(NativePreferenceRecognizer.named(statement))
        guard !value.isEmpty, !normalized(value).isEmpty else { throw NativePreferenceStoreError(reason: .empty) }
        guard value.count <= maximumStatementCharacters else { throw NativePreferenceStoreError(reason: .tooLong) }
        return value
    }

    private static func decode(_ row: Row) -> NativePreference? {
        guard let id: String = row["id"], let statement: String = row["statement"],
              let kind = NativePreferenceKind(rawValue: row["kind"] ?? ""),
              let strength = NativePreferenceStrength(rawValue: row["strength"] ?? ""),
              let status = NativePreferenceStatus(rawValue: row["status"] ?? "") else { return nil }
        let created: Double = row["created_at"] ?? 0
        let updated: Double = row["updated_at"] ?? 0
        return NativePreference(id: id, quote: row["quote"], sourceTurnID: row["source_turn_id"], statement: statement,
                                kind: kind, strength: strength, check: NativePreferenceCheck.decodedJSON(row["check_spec"]),
                                status: status, createdAt: Date(timeIntervalSince1970: created),
                                updatedAt: Date(timeIntervalSince1970: updated),
                                checkedCount: row["checked_count"] ?? 0, caughtCount: row["caught_count"] ?? 0)
    }

    private static let columns = "id, quote, source_turn_id, statement, kind, strength, check_spec, status, created_at, updated_at, checked_count, caught_count"

    func active() throws -> [NativePreference] {
        try database.read { db in
            try Row.fetchAll(db, sql: "SELECT \(Self.columns) FROM native_preferences WHERE status = 'active' ORDER BY created_at, id")
                .compactMap(Self.decode)
        }
    }

    func activeStatements() -> [String] {
        ((try? active()) ?? []).map(\.statement)
    }

    func preference(id: String) throws -> NativePreference? {
        try database.read { db in
            try Row.fetchOne(db, sql: "SELECT \(Self.columns) FROM native_preferences WHERE id = ?", arguments: [id]).flatMap(Self.decode)
        }
    }

    func preference(sourceTurnID: String) throws -> NativePreference? {
        try database.read { db in
            try Row.fetchOne(db, sql: "SELECT \(Self.columns) FROM native_preferences WHERE source_turn_id = ?", arguments: [sourceTurnID])
                .flatMap(Self.decode)
        }
    }

    func readBack(id: String, statement: String) -> NativePreference? {
        guard let stored = try? preference(id: id), stored.status == .active,
              Self.normalized(stored.statement) == Self.normalized(statement) else { return nil }
        return stored
    }

    @discardableResult
    func add(statement: String, kind: NativePreferenceKind = .other, strength: NativePreferenceStrength = .standing,
             check: NativePreferenceCheck? = nil, recognize: Bool = false, quote: String? = nil, sourceTurnID: String? = nil,
             now: Date = Date()) throws -> NativePreference {
        let clean = try Self.settingsStatement(statement)
        let resolved = recognize ? NativePreferenceCheck.merge(deterministic: NativePreferenceRecognizer.check(for: clean, settings: true), classifier: check) : check
        let id = try database.write { db in
            try Self.upsert(db, statement: clean, kind: kind, strength: strength, check: resolved, quote: quote, sourceTurnID: sourceTurnID, now: now).id
        }
        guard let stored = try preference(id: id) else { throw NativePreferenceStoreError(reason: .failed) }
        return stored
    }

    private static func prior(_ existing: Row) throws -> String {
        let fields: [String: Any] = ["statement": existing["statement"] as String? ?? "", "kind": existing["kind"] as String? ?? "other",
                                     "strength": existing["strength"] as String? ?? "standing",
                                     "check_spec": (existing["check_spec"] as String?) ?? NSNull(), "quote": (existing["quote"] as String?) ?? NSNull()]
        return String(decoding: try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]), as: UTF8.self)
    }

    private static func upsert(_ db: Database, statement: String, kind: NativePreferenceKind, strength: NativePreferenceStrength,
                               check: NativePreferenceCheck?, quote: String?, sourceTurnID: String?, now: Date) throws -> (id: String, prior: String?) {
        let key = normalized(statement)
        let boundedQuote = quote.map { String($0.prefix(maximumQuoteCharacters)) }
        let spec = check.flatMap { $0.isValid ? $0.encodedJSON() : nil }
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, statement, kind, strength, check_spec, quote FROM native_preferences WHERE status = 'active' ORDER BY created_at, id
            """)
        if let existing = rows.first(where: { normalized($0["statement"] ?? "") == key }), let id: String = existing["id"] {
            let prior = try Self.prior(existing)
            try db.execute(sql: """
                UPDATE native_preferences
                SET statement = ?, kind = ?, strength = ?, check_spec = COALESCE(?, check_spec), quote = COALESCE(?, quote), updated_at = ?
                WHERE id = ?
                """, arguments: [statement, kind.rawValue, strength.rawValue, spec, boundedQuote, now.timeIntervalSince1970, id])
            return (id, prior)
        }
        guard rows.count < maximumActive else { throw NativePreferenceStoreError(reason: .full) }
        let id = UUID().uuidString
        try db.execute(sql: """
            INSERT INTO native_preferences(id, quote, source_turn_id, statement, kind, strength, check_spec, status, created_at, updated_at)
            VALUES(?, ?, ?, ?, ?, ?, ?, 'active', ?, ?)
            """, arguments: [id, boundedQuote, sourceTurnID, statement, kind.rawValue, strength.rawValue, spec,
                             now.timeIntervalSince1970, now.timeIntervalSince1970])
        return (id, nil)
    }

    @discardableResult
    func updateStatement(id: String, statement: String, now: Date = Date()) throws -> NativePreference {
        let clean = try Self.settingsStatement(statement)
        let recomputed = NativePreferenceRecognizer.check(for: clean, settings: true)?.encodedJSON()
        try database.write { db in
            let key = Self.normalized(clean)
            guard let current = try String.fetchOne(db, sql: "SELECT statement FROM native_preferences WHERE id = ? AND status = 'active'",
                                                    arguments: [id]) else { throw NativePreferenceStoreError(reason: .missing) }
            let unchanged = Self.normalized(current) == key
            let rows = try Row.fetchAll(db, sql: "SELECT id, statement FROM native_preferences WHERE status = 'active' AND id != ?", arguments: [id])
            if let duplicate = rows.first(where: { Self.normalized($0["statement"] ?? "") == key }), let other: String = duplicate["id"] {
                try db.execute(sql: "UPDATE native_preferences SET status = 'removed', updated_at = ? WHERE id = ?",
                               arguments: [now.timeIntervalSince1970, other])
            }
            if unchanged {
                try db.execute(sql: "UPDATE native_preferences SET statement = ?, updated_at = ? WHERE id = ? AND status = 'active'",
                               arguments: [clean, now.timeIntervalSince1970, id])
            } else {
                try db.execute(sql: "UPDATE native_preferences SET statement = ?, check_spec = ?, updated_at = ? WHERE id = ? AND status = 'active'",
                               arguments: [clean, recomputed, now.timeIntervalSince1970, id])
            }
            guard db.changesCount == 1 else { throw NativePreferenceStoreError(reason: .missing) }
        }
        guard let stored = try preference(id: id) else { throw NativePreferenceStoreError(reason: .missing) }
        return stored
    }

    func remove(id: String, now: Date = Date()) throws {
        try database.write { db in
            try db.execute(sql: "UPDATE native_preferences SET status = 'removed', updated_at = ? WHERE id = ?",
                           arguments: [now.timeIntervalSince1970, id])
        }
    }

    func capture(turnID: String, userMessageID: String) throws -> NativePreferenceCaptureRecord? {
        try database.read { db in
            try Row.fetchOne(db, sql: """
                SELECT turn_id, conversation_id, user_message_id, outcome, preference_id, before_statement, after_statement, held_json
                FROM native_preference_captures WHERE turn_id = ? OR user_message_id = ?
                """, arguments: [turnID, userMessageID]).flatMap(Self.decodeCapture)
        }
    }

    func capture(conversationID: String, userMessageID: String) throws -> NativePreferenceCaptureRecord? {
        try database.read { db in
            try Row.fetchOne(db, sql: """
                SELECT turn_id, conversation_id, user_message_id, outcome, preference_id, before_statement, after_statement, held_json
                FROM native_preference_captures WHERE conversation_id = ? AND user_message_id = ?
                """, arguments: [conversationID, userMessageID]).flatMap(Self.decodeCapture)
        }
    }

    func captureMarkers(conversationID: String) throws -> [UUID: TranscriptMarker] {
        try database.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT user_message_id, outcome, before_statement, after_statement FROM native_preference_captures
                WHERE conversation_id = ? AND outcome IN ('saved', 'removed')
                """, arguments: [conversationID])
            var markers: [UUID: TranscriptMarker] = [:]
            for row in rows {
                guard let raw: String = row["user_message_id"], let id = UUID(uuidString: raw),
                      let outcome = NativePreferenceCaptureOutcomeKind(rawValue: row["outcome"] ?? "") else { continue }
                let before: String? = row["before_statement"]
                let after: String? = row["after_statement"]
                switch outcome {
                case .saved:
                    guard let words = after else {
                        markers[id] = .preferencesUpdated
                        continue
                    }
                    if let before, before != words {
                        markers[id] = .preferenceChanged(before, words)
                    } else {
                        markers[id] = .preferenceSaved(words)
                    }
                case .removed:
                    markers[id] = before.map(TranscriptMarker.preferenceRemoved) ?? .preferenceRemovedUnnamed
                case .none: break
                }
            }
            return markers
        }
    }

    private static func decodeCapture(_ row: Row) -> NativePreferenceCaptureRecord? {
        guard let turn: String = row["turn_id"], let conversation: String = row["conversation_id"],
              let message: String = row["user_message_id"],
              let outcome = NativePreferenceCaptureOutcomeKind(rawValue: row["outcome"] ?? "") else { return nil }
        return NativePreferenceCaptureRecord(turnID: turn, conversationID: conversation, userMessageID: message,
                                             outcome: outcome, preferenceID: row["preference_id"], before: row["before_statement"],
                                             after: row["after_statement"], held: NativePreferenceHeld.decodedJSON(row["held_json"]))
    }

    private static func insertCapture(_ db: Database, _ key: NativePreferenceCaptureKey, outcome: NativePreferenceCaptureOutcomeKind,
                                      preferenceID: String?, createdNew: Bool = false, prior: String? = nil, written: Bool = true,
                                      before: String? = nil, after: String? = nil, held: NativePreferenceHeld? = nil, now: Date) throws {
        try db.execute(sql: """
            INSERT INTO native_preference_captures(turn_id, conversation_id, user_message_id, outcome, preference_id, created_new, prior_json,
                                                   written_at, created_at, before_statement, after_statement, held_json)
            VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [key.turnID, key.conversationID, key.userMessageID, outcome.rawValue, preferenceID, createdNew, prior,
                             preferenceID == nil || !written ? nil : now.timeIntervalSince1970, now.timeIntervalSince1970, before, after,
                             held?.encodedJSON()])
    }

    @discardableResult
    func revertCapture(turnID: String, now: Date = Date()) throws -> Bool {
        try database.write { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT outcome, preference_id, created_new, prior_json, written_at FROM native_preference_captures WHERE turn_id = ?
                """, arguments: [turnID]),
                  let outcome = NativePreferenceCaptureOutcomeKind(rawValue: row["outcome"] ?? ""), outcome != .none,
                  let id: String = row["preference_id"], let written: Double = row["written_at"],
                  let current = try Row.fetchOne(db, sql: "SELECT status, updated_at FROM native_preferences WHERE id = ?", arguments: [id]),
                  (current["updated_at"] as Double?) == written,
                  (current["status"] as String?) == (outcome == .saved ? "active" : "removed") else { return false }
            let stamp = now.timeIntervalSince1970
            switch outcome {
            case .saved:
                if (row["created_new"] as Bool?) == true {
                    try db.execute(sql: "UPDATE native_preferences SET status = 'removed', updated_at = ? WHERE id = ?", arguments: [stamp, id])
                } else if let raw: String = row["prior_json"],
                          let prior = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] {
                    try db.execute(sql: """
                        UPDATE native_preferences SET statement = ?, kind = ?, strength = ?, check_spec = ?, quote = ?, updated_at = ? WHERE id = ?
                        """, arguments: [prior["statement"] as? String ?? "", prior["kind"] as? String ?? "other",
                                         prior["strength"] as? String ?? "standing", prior["check_spec"] as? String,
                                         prior["quote"] as? String, stamp, id])
                }
            case .removed:
                let statement = try String.fetchOne(db, sql: "SELECT statement FROM native_preferences WHERE id = ?", arguments: [id]) ?? ""
                let active = try String.fetchAll(db, sql: "SELECT statement FROM native_preferences WHERE status = 'active'")
                guard active.count < Self.maximumActive, !active.contains(where: { Self.normalized($0) == Self.normalized(statement) }) else {
                    return false
                }
                try db.execute(sql: "UPDATE native_preferences SET status = 'active', updated_at = ? WHERE id = ? AND status = 'removed'",
                               arguments: [stamp, id])
            case .none:
                return false
            }
            try db.execute(sql: "UPDATE native_preference_captures SET outcome = 'none' WHERE turn_id = ?", arguments: [turnID])
            return true
        }
    }

    func recordNoCapture(_ key: NativePreferenceCaptureKey, held: NativePreferenceHeld? = nil, now: Date = Date(),
                         stillCurrent: (Database) throws -> Bool = { _ in true }) throws {
        try database.write { db in
            guard try stillCurrent(db) else { throw NativePreferenceStoreError(reason: .stopped) }
            try Self.insertCapture(db, key, outcome: .none, preferenceID: nil, held: held, now: now)
        }
    }

    func saveCaptured(_ proposal: NativePreferenceProposal, quote: String, key: NativePreferenceCaptureKey, now: Date = Date(),
                      stillCurrent: (Database) throws -> Bool = { _ in true }) throws -> String {
        guard let clean = Self.cleanStatement(proposal.statement) else { throw NativePreferenceStoreError(reason: .empty) }
        return try database.write { db in
            guard try stillCurrent(db) else { throw NativePreferenceStoreError(reason: .stopped) }
            let saved = try Self.upsert(db, statement: clean, kind: proposal.kind, strength: proposal.strength, check: proposal.check,
                                        quote: quote, sourceTurnID: key.turnID, now: now)
            try Self.insertCapture(db, key, outcome: .saved, preferenceID: saved.id, createdNew: saved.prior == nil, prior: saved.prior,
                                   after: clean, now: now)
            return saved.id
        }
    }

    func changeCaptured(preferenceID: String, statement: String, to proposal: NativePreferenceProposal, quote: String,
                        key: NativePreferenceCaptureKey, now: Date = Date(),
                        stillCurrent: (Database) throws -> Bool = { _ in true }) throws -> String {
        guard let clean = Self.cleanStatement(proposal.statement) else { throw NativePreferenceStoreError(reason: .empty) }
        let spec = proposal.check.flatMap { $0.isValid ? $0.encodedJSON() : nil }
        return try database.write { db in
            guard try stillCurrent(db) else { throw NativePreferenceStoreError(reason: .stopped) }
            guard let row = try Row.fetchOne(db, sql: "SELECT id, statement, kind, strength, check_spec, quote, status FROM native_preferences WHERE id = ?",
                                             arguments: [preferenceID]) else { throw NativePreferenceStoreError(reason: .missing) }
            guard (row["status"] as String?) == NativePreferenceStatus.active.rawValue, (row["statement"] as String?) == statement else {
                throw NativePreferenceStoreError(reason: .changed)
            }
            let others = try String.fetchAll(db, sql: "SELECT statement FROM native_preferences WHERE status = 'active' AND id != ?",
                                             arguments: [preferenceID])
            guard !others.contains(where: { Self.normalized($0) == Self.normalized(clean) }) else {
                throw NativePreferenceStoreError(reason: .failed)
            }
            let prior = try Self.prior(row)
            try db.execute(sql: """
                UPDATE native_preferences SET statement = ?, kind = ?, strength = ?, check_spec = ?, quote = ?, updated_at = ?
                WHERE id = ? AND status = 'active'
                """, arguments: [clean, proposal.kind.rawValue, proposal.strength.rawValue, spec, String(quote.prefix(Self.maximumQuoteCharacters)),
                                 now.timeIntervalSince1970, preferenceID])
            guard db.changesCount == 1 else { throw NativePreferenceStoreError(reason: .missing) }
            try Self.insertCapture(db, key, outcome: .saved, preferenceID: preferenceID, prior: prior, before: statement, after: clean, now: now)
            return clean
        }
    }

    func removeCaptured(preferenceID: String, statement: String, key: NativePreferenceCaptureKey, now: Date = Date(),
                        stillCurrent: (Database) throws -> Bool = { _ in true }) throws {
        try database.write { db in
            guard try stillCurrent(db) else { throw NativePreferenceStoreError(reason: .stopped) }
            guard let row = try Row.fetchOne(db, sql: "SELECT statement, status FROM native_preferences WHERE id = ?", arguments: [preferenceID])
            else { throw NativePreferenceStoreError(reason: .missing) }
            guard (row["statement"] as String?) == statement else { throw NativePreferenceStoreError(reason: .changed) }
            if (row["status"] as String?) == NativePreferenceStatus.removed.rawValue {
                let active = try String.fetchAll(db, sql: "SELECT statement FROM native_preferences WHERE status = 'active'")
                guard !active.contains(where: { Self.normalized($0) == Self.normalized(statement) }) else {
                    throw NativePreferenceStoreError(reason: .changed)
                }
                try Self.insertCapture(db, key, outcome: .removed, preferenceID: preferenceID, written: false, before: statement, now: now)
                return
            }
            try db.execute(sql: "UPDATE native_preferences SET status = 'removed', updated_at = ? WHERE id = ? AND status = 'active'",
                           arguments: [now.timeIntervalSince1970, preferenceID])
            guard db.changesCount == 1 else { throw NativePreferenceStoreError(reason: .missing) }
            try Self.insertCapture(db, key, outcome: .removed, preferenceID: preferenceID, before: statement, now: now)
        }
    }
}

struct NativePreferenceCaptureKey: Equatable, Sendable {
    let turnID: String
    let conversationID: String
    let userMessageID: String
}

enum NativePreferenceRecognizer {
    static let emDash = "\u{2014}"
    static let enDash = "\u{2013}"
    private static let chatNegators = ["never", "don't", "dont", "do not", "stop", "no more", "quit"]
    private static let settingsNegators = chatNegators + ["no", "avoid", "without"]
    private static let verbs = ["respond with", "responding with", "reply with", "replying with", "answer with", "use", "using", "say",
                                "saying", "add", "adding", "put", "putting", "write", "writing", "include", "including", "type", "typing", "with"]
    private static let phraseVerbs: Set<String> = ["say", "saying", "use", "using", "write", "writing", "type", "typing"]

    private static let instructionStarts = [
        "always", "never", "don't", "dont", "do not", "use", "using", "please", "stop", "no more", "quit", "also", "avoid", "keep",
        "write", "say", "add", "make", "be", "try", "give", "answer", "reply", "respond", "call", "put", "include", "start", "end",
        "from now on", "only", "skip", "leave", "stick", "instead", "rather", "otherwise",
    ]

    static func named(_ statement: String) -> String {
        var value = statement
        let context = "(?i)(\\b(?:use|using|avoid|avoiding|no|without|with|the|any|add|adding|put|putting|write|writing|type|typing|include|including)\\s+)"
        let open = "[\"'\u{201C}\u{2018}]"
        let close = "[\"'\u{201D}\u{2019}]"
        for (character, name) in [(emDash, "em dashes"), (enDash, "en dashes"), ("!", "exclamation marks")] {
            let escaped = NSRegularExpression.escapedPattern(for: character)
            value = value.replacingOccurrences(of: context + open + "?" + escaped + "+" + close + "?", with: "$1" + name, options: .regularExpression)
            value = value.replacingOccurrences(of: open + escaped + "+" + close, with: name, options: .regularExpression)
            if character != "!" {
                value = value.replacingOccurrences(of: "(?i)(\\b(?:never|stop|don't|dont|not|quit|ban|more)\\s+)" + escaped + "+(\\s*[.!?]?\\s*)$",
                                                   with: "$1" + name + "$2", options: .regularExpression)
            }
        }
        value = value.replacingOccurrences(of: "(?<=[0-9])" + enDash + "(?=[0-9])", with: "-", options: .regularExpression)
        for character in [emDash, enDash] {
            value = value.replacingOccurrences(of: "\\s*" + character + "+\\s*", with: ", ", options: .regularExpression)
        }
        value = value.replacingOccurrences(of: "(,\\s*){2,}", with: ", ", options: .regularExpression)
        value = value.replacingOccurrences(of: ",\\s*([.!?;:)])", with: "$1", options: .regularExpression)
        value = value.replacingOccurrences(of: "^\\s*,\\s*|\\s*,\\s*$", with: "", options: .regularExpression)
        return value.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
    }

    struct Prohibition: Equatable, Sendable {
        let negator: String
        let verb: String?
        let object: String
    }

    static func clauses(_ text: String) -> [String] {
        let normalized = text.replacingOccurrences(of: "(?<=[A-Za-z])\u{2019}(?=[A-Za-z])", with: "'", options: .regularExpression)
        var result: [String] = []
        func keep(_ clause: String) {
            let trimmed = clause.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { result.append(trimmed) }
        }
        let joiners: [(match: String, drop: Int)] = [(" but ", 5), (" and always ", 5), (" and use ", 5), (" and instead ", 5),
                                                     (" and rather ", 5), (" and otherwise ", 5)]
        func startsInstruction(_ characters: [Character], from index: Int) -> Bool {
            guard index < characters.count else { return false }
            let rest = String(characters[index...]).trimmingCharacters(in: .whitespaces).lowercased()
            return instructionStarts.contains { start in
                rest.hasPrefix(start) && (rest.count == start.count || !rest[rest.index(rest.startIndex, offsetBy: start.count)].isLetter)
            }
        }
        for line in normalized.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            let characters = Array(line.trimmingCharacters(in: .whitespaces))
            if characters.first == ">" { continue }
            var current = ""
            var closing: Character?
            var skip = 0
            for (index, character) in characters.enumerated() {
                if skip > 0 {
                    skip -= 1
                    continue
                }
                let previous: Character = index > 0 ? characters[index - 1] : " "
                let next: Character = index + 1 < characters.count ? characters[index + 1] : " "
                if let close = closing {
                    current.append(character)
                    if character == close && (close != "'" || !next.isLetter) { closing = nil }
                    continue
                }
                switch character {
                case "\"": closing = "\""
                case "\u{201C}": closing = "\u{201D}"
                case "\u{2018}": closing = "\u{2019}"
                case "'" where !previous.isLetter: closing = "'"
                case ".", "?", "!" where next.isWhitespace || index + 1 == characters.count:
                    if character != "?" { keep(current) }
                    current = ""
                    continue
                case "," where startsInstruction(characters, from: index + 1) || String(characters[(index + 1)...]).lowercased().hasPrefix(" but "),
                     ";" where startsInstruction(characters, from: index + 1):
                    keep(current)
                    current = ""
                    continue
                case " ":
                    let ahead = String(characters[index...].prefix(16)).lowercased()
                    if let joiner = joiners.first(where: { ahead.hasPrefix($0.match) }),
                       joiner.match == " but " || startsInstruction(characters, from: index + joiner.drop) {
                        keep(current)
                        current = ""
                        skip = joiner.drop - 1
                        continue
                    }
                default: break
                }
                current.append(character)
            }
            keep(current)
        }
        return result
    }

    static func prohibitions(in text: String, settings: Bool = false) -> [Prohibition] {
        let negators = (settings ? settingsNegators : chatNegators).sorted { $0.count > $1.count }
            .map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        let lead = "^(?:(?:please|and|also|ok|okay|so|now|from now on)[\\s,]+)*(" + negators + ")(?:\\s+(?:ever|again|please))*\\s+(.+)$"
        guard let expression = try? NSRegularExpression(pattern: lead, options: [.caseInsensitive]) else { return [] }
        var found: [Prohibition] = []
        for clause in clauses(text) {
            guard let match = expression.firstMatch(in: clause, range: NSRange(clause.startIndex..., in: clause)),
                  let negatorRange = Range(match.range(at: 1), in: clause), let restRange = Range(match.range(at: 2), in: clause) else { continue }
            let negator = clause[negatorRange].lowercased()
            let rest = String(clause[restRange])
            if let (verb, object) = splitVerb(rest) {
                found.append(Prohibition(negator: negator, verb: verb, object: object))
            } else {
                found.append(Prohibition(negator: negator, verb: nil, object: rest))
            }
        }
        return found
    }

    private static func splitVerb(_ rest: String) -> (String, String)? {
        for verb in verbs.sorted(by: { $0.count > $1.count }) {
            let pattern = "^" + NSRegularExpression.escapedPattern(for: verb) + "(?![A-Za-z'])\\s*(.*)$"
            guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = expression.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
                  let range = Range(match.range(at: 1), in: rest) else { continue }
            return (verb, String(rest[range]))
        }
        return nil
    }

    private static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static let quotedSpan = "(?:^|(?<=[\\s(]))[\"\u{201C}\u{2018}']([^\"\u{201C}\u{201D}\\n]{1,120}?)[\"\u{201D}\u{2019}'](?=$|[\\s.,;:!?)])"

    private static func quotedSpans(_ object: String) -> [(Range<String.Index>, String)] {
        guard let expression = try? NSRegularExpression(pattern: quotedSpan) else { return [] }
        return expression.matches(in: object, range: NSRange(object.startIndex..., in: object)).compactMap { match in
            guard let whole = Range(match.range, in: object), let inner = Range(match.range(at: 1), in: object) else { return nil }
            return (whole, object[inner].trimmingCharacters(in: .whitespaces))
        }
    }

    private static let itemStart = "^(?:the |any |those |these |all |more |your )?(?:em[- ]?dash|en[- ]?dash|long dash|dashes|exclamation|emoji|emoticon|[\"\u{201C}\u{2018}']|\u{2014}|\u{2013}|!)"
    private static let singles: Set<String> = [emDash, enDash, "!"]

    static func check(for text: String, settings: Bool = false) -> NativePreferenceCheck? {
        var chars: [String] = []
        var emoji = false
        var phrases: [String] = []
        func addChar(_ value: String) { if !chars.contains(value) { chars.append(value) } }
        for prohibition in prohibitions(in: text, settings: settings) {
            if prohibition.verb == nil, !matches(prohibition.object, itemStart) { continue }
            let spans = quotedSpans(prohibition.object)
            var bare = prohibition.object
            for (range, inner) in spans.reversed() where !singles.contains(inner) { bare.replaceSubrange(range, with: " ") }
            let genericDashes = matches(bare, "(?<!em )(?<!en )(?<!em-)(?<!en-)(?<!long )\\bdashes\\b")
            if genericDashes || matches(bare, "\\b(?:em[- ]?|long )dash(?:es)?\\b") || bare.contains(emDash) { addChar(emDash) }
            if genericDashes || matches(bare, "\\ben[- ]?dash(?:es)?\\b") || bare.contains(enDash) { addChar(enDash) }
            if matches(bare, "\\bexclamation") || bare.contains("!") { addChar("!") }
            if matches(bare, "\\bemojis?\\b|\\bemoticons?\\b") { emoji = true }
            if let verb = prohibition.verb, phraseVerbs.contains(verb.lowercased()) {
                for (_, inner) in spans where !inner.isEmpty && !singles.contains(inner) && !phrases.contains(inner)
                    && phrases.count < NativePreferenceCheck.maximumItems && inner.count <= NativePreferenceCheck.maximumPhraseCharacters {
                    phrases.append(inner)
                }
            }
        }
        var check = NativePreferenceCheck()
        if !chars.isEmpty { check.forbidChars = chars }
        if emoji { check.forbidEmoji = true }
        if !phrases.isEmpty { check.forbidPhrases = phrases }
        return check.isEmpty || !check.isValid ? nil : check
    }
}

enum NativePreferenceClassifier {
    static let marker = "standing preference classifier"
    static let excerptLimit = 2_000

    static let instructions = """
        You are a \(marker). You read one message a person typed to their assistant, together with the standing preferences they have already saved, and decide whether the message adds to, changes or removes those preferences.
        A standing preference is how the person wants the assistant to write or behave with them in general, from now on: tone, length, formatting, wording, characters, how to address them, how to structure answers. The person can put it any way at all: an instruction, a like or a dislike, a complaint about how the assistant has been answering, or a description of what suits them. Judge what they mean, not which words they use.
        It is not a standing preference when the wish only covers the current answer, request or moment, when the person is asking a question, when they are quoting or passing on what someone else said or wrote, or when they are describing themselves or the world rather than telling the assistant how to treat them. If the message could be read either way, prefer the reading a careful person would take, and when it is still unsure, do not save it.
        Reply with one JSON object and nothing else, in exactly one of these forms.
        {"preference": null} when the message neither sets, changes nor removes a standing preference.
        {"preference": {"statement": "...", "kind": "style", "strength": "standing", "check": null}} when the person sets a new standing preference.
        {"change": {"from": [N], "statement": "...", "kind": "style", "strength": "standing", "check": null}} when the person wants one of their saved preferences replaced by a different one, such as switching it back or to its opposite. statement, kind, strength and check describe the new preference.
        {"remove": [N]} when the person wants one of their saved preferences dropped.
        For change and remove, the list holds the number in the saved list of every saved preference the message could mean. Give one number only when it is clear which one. Give every number that could fit when more than one could, and an empty list when none of the saved ones clearly fits.
        {"permission": true} when the message asks to change what the assistant may do on the person's behalf, such as acting without asking first or being allowed to send, delete, pay for or connect something. Those are permissions, not preferences, and are never saved here.
        statement: one short sentence addressed to the assistant in plain words that keeps the person's meaning and makes clear it applies from now on.
        kind: "style" for tone, formatting, wording or characters. "action" for habits in how the assistant answers or works, such as always citing sources. "other" for anything else.
        strength: "hard" when the person insists it must always or never happen, or is repeating a correction. "standing" otherwise.
        check: null, or an object with any of "forbidChars" (a list of single characters never to write), "forbidPhrases" (a list of exact phrases never to write), "forbidEmoji" (true to never write emoji), "maxCharacters" (a whole number length limit for every reply). Only include a check the person clearly asked for.
        """

    struct Saved: Equatable, Sendable {
        let id: String
        let statement: String
        let fromPreviousMessage: Bool
    }

    static func body(text: String, saved: [Saved]) -> String {
        var lines = ["Saved preferences:"]
        if saved.isEmpty { lines.append("none") }
        for (index, item) in saved.enumerated() {
            lines.append("\(index + 1). " + item.statement + (item.fromPreviousMessage ? " (saved from the person's previous message)" : ""))
        }
        lines.append("")
        lines.append("Message:")
        lines.append(String(text.prefix(excerptLimit)))
        return lines.joined(separator: "\n")
    }

    static func messages(for body: String) -> [NativeChatMessage] {
        [NativeChatMessage(role: "system", content: instructions), NativeChatMessage(role: "user", content: body)]
    }

    enum Classification: Equatable, Sendable {
        case preference(NativePreferenceProposal)
        case rejected
        case remove([Int])
        case change([Int], NativePreferenceProposal)
        case permission
        case tooLong
        case invalid
    }

    static func numbers(_ value: Any?, savedCount: Int) -> [Int]? {
        guard let list = value as? [Any] else { return nil }
        var found: [Int] = []
        for item in list {
            guard let number = item as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let index = Int(exactly: number.doubleValue), index >= 1, index <= savedCount, !found.contains(index) else { return nil }
            found.append(index)
        }
        return found
    }

    static func classify(_ raw: String?, savedCount: Int = 0) -> Classification {
        guard let raw, let object = jsonObject(raw), object.count == 1, let key = object.keys.first,
              let value = object[key] else { return .invalid }
        switch key {
        case "remove":
            guard let found = numbers(value, savedCount: savedCount) else { return .invalid }
            return .remove(found)
        case "change":
            guard var change = value as? [String: Any], let found = numbers(change.removeValue(forKey: "from"), savedCount: savedCount) else {
                return .invalid
            }
            switch proposal(change) {
            case .preference(let proposal): return .change(found, proposal)
            case .tooLong: return .tooLong
            default: return .invalid
            }
        case "permission":
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID(), number.boolValue else { return .invalid }
            return .permission
        case "preference":
            break
        default:
            return .invalid
        }
        if value is NSNull { return .rejected }
        return proposal(value)
    }

    private static func proposal(_ value: Any) -> Classification {
        guard let fields = fields(value) else { return .invalid }
        guard let clean = NativePreferenceStore.cleanStatement(fields.statement) else {
            return NativePreferenceStore.collapsed(fields.statement).count > NativePreferenceStore.maximumStatementCharacters ? .tooLong : .invalid
        }
        return .preference(NativePreferenceProposal(statement: clean, kind: fields.kind, strength: fields.strength, check: fields.check))
    }

    static func parse(_ raw: String?) -> NativePreferenceProposal? {
        guard case .preference(let proposal) = classify(raw) else { return nil }
        return proposal
    }

    private static func fields(_ value: Any) -> NativePreferenceProposal? {
        guard let preference = value as? [String: Any],
              Set(preference.keys).isSubset(of: ["statement", "kind", "strength", "check"]),
              let statement = preference["statement"] as? String,
              let kindRaw = preference["kind"] as? String, let kind = NativePreferenceKind(rawValue: kindRaw),
              let strengthRaw = preference["strength"] as? String, let strength = NativePreferenceStrength(rawValue: strengthRaw),
              let check = NativePreferenceCheck.validated(preference["check"]) else { return nil }
        return NativePreferenceProposal(statement: NativePreferenceRecognizer.named(statement), kind: kind, strength: strength, check: check)
    }

    private static func jsonObject(_ raw: String) -> [String: Any]? {
        var text = raw
        if let close = text.range(of: "</think>", options: .backwards) { text = String(text[close.upperBound...]) }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        guard let data = String(text[start...end]).data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private enum Outcome: Sendable {
        case finished(String?)
        case timedOut
    }

    static func request(transport: any NativeChatTransport, model: String, body: String,
                        timeout: Duration = .seconds(30)) async -> String? {
        let prompt = messages(for: body)
        let outcome = await withTaskGroup(of: Outcome.self) { group -> Outcome in
            group.addTask {
                do {
                    var latest = ""
                    for try await snapshot in transport.stream(messages: prompt, model: model, tools: []) {
                        latest = snapshot.content
                    }
                    try Task.checkCancellation()
                    return .finished(latest)
                } catch {
                    return .finished(nil)
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return .timedOut
            }
            let first = await group.next() ?? .timedOut
            group.cancelAll()
            return first
        }
        guard case .finished(let content) = outcome else { return nil }
        return content
    }
}

enum NativePreferenceCaptureOutcome: Equatable, Sendable {
    case none
    case saved(String)
    case changed(from: String, to: String)
    case failed
    case full
    case tooLong
    case unavailable
    case declined
    case removed(String)
    case removalFailed
    case changeFailed
    case unclear(candidates: [String], saved: [String])
    case unchanged(saved: [String])
    case permission

    static func listed(_ statements: [String]) -> String {
        let quoted = statements.map(NativePreferencePrompt.quoted)
        guard let last = quoted.last else { return "" }
        return quoted.count == 1 ? last : quoted.dropLast().joined(separator: ", ") + " or " + last
    }

    var note: String? {
        switch self {
        case .none: return nil
        case .saved(let statement):
            return "The person just set a preference and it is saved: \(NativePreferencePrompt.sentence(statement)) Follow it from now on. Acknowledge it in a few words."
        case .changed(let before, let after):
            return "The person's preference \(NativePreferencePrompt.quoted(before)) was changed at their request and is now: \(NativePreferencePrompt.sentence(after)) Follow it from now on. Acknowledge it in a few words."
        case .failed:
            return "The person asked for a preference but it could not be saved. Tell them plainly it was not saved."
        case .full:
            return "The person asked for a preference but it was not saved because their preference list was full. Tell them it wasn't saved because the list was full and they can remove one in Settings."
        case .tooLong:
            return "The person asked for a preference but it was too long to save as one. Tell them it was not saved and suggest saying it more briefly or adding it in Settings."
        case .unavailable:
            return "The person's saved preferences were not changed by this message, because it couldn't be checked right now. Only if the message asked to set, change or remove a standing preference, tell them plainly it didn't go through and they can try again or change it in Settings. Otherwise don't mention it."
        case .declined:
            return "Nothing about the person's saved preferences changed with this message. Don't say that a preference was saved, changed or removed."
        case .removed(let statement):
            return "The preference \(NativePreferencePrompt.quoted(statement)) was removed at the person's request. Confirm briefly."
        case .removalFailed:
            return "The person asked to remove a preference but this message could not remove it. Tell them plainly it wasn't removed."
        case .changeFailed:
            return "The person asked to change a preference but this message could not change it. Tell them plainly it wasn't changed."
        case .unclear(let candidates, let saved):
            let opening = "The person seems to want a saved preference removed or changed, but "
            if candidates.count > 1 {
                return opening + "more than one fits, so nothing was changed. Ask which one they mean: \(Self.listed(candidates))."
            }
            if saved.isEmpty {
                return opening + "they have no saved preferences, so nothing was changed. Tell them plainly."
            }
            return opening + "none of their saved preferences clearly fits, so nothing was changed. Ask which one they mean. Their saved preferences are: \(Self.listed(saved))."
        case .unchanged(let saved):
            let opening = "The person seems to want a saved preference removed or changed, but nothing was changed. Tell them plainly nothing was changed."
            return saved.isEmpty ? opening + " They have no saved preferences now." : opening + " Their saved preferences are now: \(Self.listed(saved))."
        case .permission:
            return "The person asked to change what the assistant is allowed to do. That isn't a preference, and nothing was saved. Tell them plainly it wasn't saved and that what the assistant may do is set in Settings, Rules."
        }
    }
}

enum NativePreferenceDecision: Equatable, Sendable {
    case nothing
    case save(NativePreferenceProposal)
    case change(id: String, from: String, to: NativePreferenceProposal)
    case remove(id: String, statement: String)
    case ask(candidates: [String], saved: [String])
    case declined
    case permission
    case tooLong
    case unavailable
    case cancelled
}

enum NativePreferenceCheckState: String, Equatable, Sendable {
    case answered
    case failed
    case skipped
}

struct NativePreferenceCheckTrace: Equatable, Sendable {
    let state: NativePreferenceCheckState
    let reply: String?

    static let skipped = NativePreferenceCheckTrace(state: .skipped, reply: nil)
}

struct NativePreferenceGateResult: Equatable, Sendable {
    let decision: NativePreferenceDecision
    let first: NativePreferenceCheckTrace
    let second: NativePreferenceCheckTrace
}

enum NativePreferenceGate {
    typealias Classify = @Sendable (String) async -> String?

    static func saveAction(_ statement: String) -> String {
        "Keep " + NativeActionDescription.quoted(statement)
            + " as the person's own standing preference, a wish they stated about how the assistant replies to them, and follow it in every reply to this person from now on"
    }

    static func changeAction(from before: String, to after: String) -> String {
        "Stop following the person's standing preference " + NativeActionDescription.quoted(before) + " and follow "
            + NativeActionDescription.quoted(after) + " in every reply to this person from now on instead"
    }

    static func removeAction(_ statement: String) -> String {
        "Stop following the person's standing preference " + NativeActionDescription.quoted(statement) + " from now on"
    }

    static func decide(transport: any NativeChatTransport, model: String, message: String,
                       saved: [NativePreferenceClassifier.Saved]) async -> NativePreferenceGateResult {
        await decide(message: message, saved: saved,
                     classify: { body in await NativePreferenceClassifier.request(transport: transport, model: model, body: body) },
                     authorizer: NativeRequestAuthorizer(transport: NativeRequestAuthorizer.chat(transport: transport, model: model)))
    }

    static func decide(message: String, saved: [NativePreferenceClassifier.Saved], classify: Classify,
                       authorizer: NativeRequestAuthorizer) async -> NativePreferenceGateResult {
        let raw = await classify(NativePreferenceClassifier.body(text: message, saved: saved))
        let classification = NativePreferenceClassifier.classify(raw, savedCount: saved.count)
        let readable = classification != .invalid
        let first = NativePreferenceCheckTrace(state: readable ? .answered : .failed, reply: raw)
        func finished(_ decision: NativePreferenceDecision) -> NativePreferenceGateResult {
            NativePreferenceGateResult(decision: decision, first: first, second: .skipped)
        }
        func single(_ numbers: [Int]) -> NativePreferenceClassifier.Saved? {
            guard numbers.count == 1, let target = numbers.first.map({ saved[$0 - 1] }),
                  saved.filter({ $0.id == target.id }).count == 1 else { return nil }
            return target
        }
        if Task.isCancelled { return finished(.cancelled) }
        let action: String
        let proposed: NativePreferenceDecision
        switch classification {
        case .preference(let classified):
            let proposal = checked(classified)
            action = saveAction(proposal.statement)
            proposed = .save(proposal)
        case .change(let numbers, let classified):
            guard let target = single(numbers) else {
                return finished(.ask(candidates: numbers.map { saved[$0 - 1].statement }, saved: saved.map(\.statement)))
            }
            let proposal = checked(classified)
            action = changeAction(from: target.statement, to: proposal.statement)
            proposed = .change(id: target.id, from: target.statement, to: proposal)
        case .remove(let numbers):
            guard let target = single(numbers) else {
                return finished(.ask(candidates: numbers.map { saved[$0 - 1].statement }, saved: saved.map(\.statement)))
            }
            action = removeAction(target.statement)
            proposed = .remove(id: target.id, statement: target.statement)
        case .rejected:
            return finished(.nothing)
        case .permission:
            return finished(.permission)
        case .tooLong:
            return finished(.tooLong)
        case .invalid:
            return finished(.unavailable)
        }
        guard await CompanionTalkTools.checkable(message, action: action, earlier: nil, authorizer: authorizer) else {
            return NativePreferenceGateResult(decision: .unavailable, first: first, second: NativePreferenceCheckTrace(state: .failed, reply: nil))
        }
        let answer: NativeConfirmation
        do {
            answer = try await authorizer.confirmation(said: message, action: action, earlier: nil)
        } catch {
            return NativePreferenceGateResult(decision: .cancelled, first: first, second: NativePreferenceCheckTrace(state: .failed, reply: nil))
        }
        let second = NativePreferenceCheckTrace(state: answer.source == .model ? .answered : .failed, reply: answer.reply)
        let decision: NativePreferenceDecision = answer.authorizes ? proposed : (answer.refuses ? .declined : .unavailable)
        return NativePreferenceGateResult(decision: decision, first: first, second: second)
    }

    static func checked(_ classified: NativePreferenceProposal) -> NativePreferenceProposal {
        var proposal = classified
        proposal.check = NativePreferenceCheck.merge(
            deterministic: NativePreferenceRecognizer.check(for: classified.statement, settings: true), classifier: classified.check)
        return proposal
    }
}

struct NativePreferenceCaptureRequest: Sendable {
    let key: NativePreferenceCaptureKey
    let previousUserMessageID: String?
    let text: String
}

enum NativePreferenceCapture {
    static func saved(_ request: NativePreferenceCaptureRequest, store: NativePreferenceStore) -> [NativePreferenceClassifier.Saved]? {
        guard let active = try? store.active() else { return nil }
        var justSaved: String?
        if let previous = request.previousUserMessageID,
           let earlier = try? store.capture(conversationID: request.key.conversationID, userMessageID: previous), earlier.outcome == .saved {
            justSaved = earlier.preferenceID
        }
        return active.map { NativePreferenceClassifier.Saved(id: $0.id, statement: $0.statement, fromPreviousMessage: $0.id == justSaved) }
    }

    static func run(_ request: NativePreferenceCaptureRequest, store: NativePreferenceStore,
                    classify: NativePreferenceGate.Classify,
                    authorizer: NativeRequestAuthorizer,
                    isCurrent: @Sendable () async -> Bool = { true },
                    stillCurrent: @escaping @Sendable (Database) throws -> Bool = { _ in true }) async -> NativePreferenceCaptureOutcome {
        let key = request.key
        if let existing = try? store.capture(turnID: key.turnID, userMessageID: key.userMessageID) {
            return replayed(existing, store: store)
        }
        guard let saved = saved(request, store: store) else { return .unavailable }
        let result = await NativePreferenceGate.decide(message: request.text, saved: saved, classify: classify, authorizer: authorizer)
        guard !Task.isCancelled, await isCurrent() else { return .none }
        return apply(result.decision, request: request, store: store, stillCurrent: stillCurrent)
    }

    static func apply(_ decision: NativePreferenceDecision, request: NativePreferenceCaptureRequest, store: NativePreferenceStore,
                      stillCurrent: @escaping @Sendable (Database) throws -> Bool) -> NativePreferenceCaptureOutcome {
        let key = request.key
        switch decision {
        case .save(let proposal):
            return save(proposal, request: request, store: store, stillCurrent: stillCurrent)
        case .change(let id, let before, let proposal):
            return change(NativePreferenceClassifier.Saved(id: id, statement: before, fromPreviousMessage: false), to: proposal,
                          request: request, store: store, stillCurrent: stillCurrent)
        case .remove(let id, let statement):
            return remove(NativePreferenceClassifier.Saved(id: id, statement: statement, fromPreviousMessage: false), key: key,
                          store: store, stillCurrent: stillCurrent)
        case .ask(let candidates, let saved):
            guard (try? store.recordNoCapture(key, held: NativePreferenceHeld(kind: .ask, candidates: candidates, saved: saved),
                                              stillCurrent: stillCurrent)) != nil else { return .none }
            return .unclear(candidates: candidates, saved: saved)
        case .nothing:
            try? store.recordNoCapture(key, stillCurrent: stillCurrent)
            return .none
        case .declined:
            guard (try? store.recordNoCapture(key, held: NativePreferenceHeld(kind: .declined), stillCurrent: stillCurrent)) != nil else {
                return .none
            }
            return .declined
        case .permission:
            try? store.recordNoCapture(key, stillCurrent: stillCurrent)
            return .permission
        case .tooLong:
            return .tooLong
        case .unavailable:
            return .unavailable
        case .cancelled:
            return .none
        }
    }

    private static func save(_ proposal: NativePreferenceProposal, request: NativePreferenceCaptureRequest, store: NativePreferenceStore,
                             stillCurrent: @escaping @Sendable (Database) throws -> Bool) -> NativePreferenceCaptureOutcome {
        let key = request.key
        let id: String
        do {
            id = try store.saveCaptured(proposal, quote: request.text, key: key, stillCurrent: stillCurrent)
        } catch let error as NativePreferenceStoreError where error.reason == .stopped {
            return .none
        } catch let error as NativePreferenceStoreError where error.reason == .full {
            return .full
        } catch {
            if let existing = try? store.capture(turnID: key.turnID, userMessageID: key.userMessageID) {
                return replayed(existing, store: store)
            }
            return .failed
        }
        guard let stored = store.readBack(id: id, statement: proposal.statement) else { return .failed }
        return .saved(stored.statement)
    }

    private static func change(_ target: NativePreferenceClassifier.Saved, to proposal: NativePreferenceProposal,
                               request: NativePreferenceCaptureRequest, store: NativePreferenceStore,
                               stillCurrent: @escaping @Sendable (Database) throws -> Bool) -> NativePreferenceCaptureOutcome {
        let key = request.key
        let written: String
        do {
            written = try store.changeCaptured(preferenceID: target.id, statement: target.statement, to: proposal, quote: request.text,
                                               key: key, stillCurrent: stillCurrent)
        } catch let error as NativePreferenceStoreError where error.reason == .stopped {
            return .none
        } catch let error as NativePreferenceStoreError where error.reason == .changed {
            return .unclear(candidates: [], saved: store.activeStatements())
        } catch {
            if let existing = try? store.capture(turnID: key.turnID, userMessageID: key.userMessageID) {
                return replayed(existing, store: store)
            }
            return .changeFailed
        }
        guard let stored = store.readBack(id: target.id, statement: written) else { return .changeFailed }
        return .changed(from: target.statement, to: stored.statement)
    }

    private static func remove(_ target: NativePreferenceClassifier.Saved, key: NativePreferenceCaptureKey, store: NativePreferenceStore,
                               stillCurrent: @escaping @Sendable (Database) throws -> Bool) -> NativePreferenceCaptureOutcome {
        do {
            try store.removeCaptured(preferenceID: target.id, statement: target.statement, key: key, stillCurrent: stillCurrent)
        } catch let error as NativePreferenceStoreError where error.reason == .stopped {
            return .none
        } catch let error as NativePreferenceStoreError where error.reason == .changed {
            return .unclear(candidates: [], saved: store.activeStatements())
        } catch {
            if let existing = try? store.capture(turnID: key.turnID, userMessageID: key.userMessageID) {
                return replayed(existing, store: store)
            }
            return .removalFailed
        }
        guard let after = try? store.preference(id: target.id), after.status == .removed else { return .removalFailed }
        return .removed(after.statement)
    }

    static func replayed(_ record: NativePreferenceCaptureRecord, store: NativePreferenceStore) -> NativePreferenceCaptureOutcome {
        if record.outcome == .none, let held = record.held {
            switch held.kind {
            case .declined: return .declined
            case .ask: return refreshed(candidates: held.candidates, active: store.activeStatements())
            }
        }
        guard let id = record.preferenceID, let stored = try? store.preference(id: id) else { return .none }
        switch record.outcome {
        case .none: return .none
        case .saved:
            guard stored.status == .active else { return .none }
            guard let after = record.after else { return .saved(stored.statement) }
            guard stored.statement == after else { return .none }
            if let before = record.before, before != after {
                return .changed(from: before, to: after)
            }
            return .saved(after)
        case .removed:
            guard stored.status == .removed, record.before.map({ $0 == stored.statement }) ?? true,
                  !store.activeStatements().contains(stored.statement) else { return .none }
            return .removed(record.before ?? stored.statement)
        }
    }

    static func promptNote(_ outcome: NativePreferenceCaptureOutcome, record: NativePreferenceCaptureRecord?,
                           store: NativePreferenceStore) -> String? {
        switch outcome {
        case .saved, .changed, .removed:
            guard let record, record.outcome != .none else { return nil }
            let current = replayed(record, store: store)
            switch current {
            case .saved, .changed, .removed: return current.note
            case .none, .failed, .full, .tooLong, .unavailable, .declined, .removalFailed, .changeFailed, .unclear, .unchanged, .permission:
                return nil
            }
        case .unclear(let candidates, _):
            return refreshed(candidates: candidates, active: store.activeStatements()).note
        case .unchanged:
            return NativePreferenceCaptureOutcome.unchanged(saved: store.activeStatements()).note
        case .none, .failed, .full, .tooLong, .unavailable, .declined, .removalFailed, .changeFailed, .permission:
            return outcome.note
        }
    }

    static func refreshed(candidates: [String], active: [String]) -> NativePreferenceCaptureOutcome {
        guard !candidates.isEmpty else { return .unclear(candidates: [], saved: active) }
        let remaining = candidates.filter { active.contains($0) }
        return remaining.count > 1 ? .unclear(candidates: remaining, saved: active) : .unchanged(saved: active)
    }
}

enum NativePreferencePrompt {
    static let header = "The person's standing preferences. Follow every one in everything you write:"
    static let maximumCharacters = header.count
        + NativePreferenceStore.maximumActive * (NativePreferenceStore.maximumStatementCharacters + 3)

    static func section(_ statements: [String]) -> String? {
        let lines = statements.compactMap { NativePreferenceStore.cleanStatement($0) }
            .prefix(NativePreferenceStore.maximumActive)
        guard !lines.isEmpty else { return nil }
        return ([header] + lines.map { "- " + $0 }).joined(separator: "\n")
    }

    static func sentence(_ statement: String) -> String {
        var trimmed = statement.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = trimmed.last, ".!?;:,".contains(last) { trimmed.removeLast() }
        return trimmed + "."
    }

    static func quoted(_ statement: String) -> String {
        var trimmed = statement.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = trimmed.last, ".!?;:,".contains(last) { trimmed.removeLast() }
        return "\"" + trimmed + "\""
    }
}
