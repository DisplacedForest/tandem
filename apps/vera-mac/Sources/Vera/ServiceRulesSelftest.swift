import Foundation
import GRDB

@MainActor
enum ServiceRulesSelftest {
    nonisolated static let start = Date(timeIntervalSince1970: 1_800_000_000)
    nonisolated static let endpoint = URL(string: "https://fixture-hub.example/mcp")!
    nonisolated static let pluginBinding = NativeMCPStandingPermission.binding(id: "Fixture-Hub", endpoint: endpoint)
    nonisolated static let binding = NativeServiceRuleTag.make(id: "Fixture-Hub", endpoint: endpoint)
    static let otherBinding = NativeServiceRuleTag.make(id: "Fixture-Hub", endpoint: URL(string: "https://fixture-hub.example/other")!)
    static let toolA = "fixture-tool-set"
    static let toolB = "fixture-tool-clear"
    static let sample: [String: NativeJSONValue] = ["category": .string("beacon"), "label": .string("Porch")]

    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NativeToolError.failed(message) }
    }

    static func run() async throws {
        try bindingPin()
        try tableShapes()
        try migration()
        try olderReader()
        try conditionsKind()
        try closedMatching()
        try valueTypes()
        try order()
        try plugins()
        try sendGuards()
        try otherClasses()
        try await liveService()
        try await scheduled()
        print("SERVICE RULES SELFTEST OK")
    }

    static func tag(_ value: String = binding) throws -> NativeRuleTarget {
        guard let made = NativeRuleTarget.make(.service, value) else { throw NativeToolError.failed("The fixture tag is a target") }
        return made
    }

    static func conditions(_ pinned: [String: NativeJSONValue], free: [String] = [], binding value: String = binding) throws -> NativeRuleTarget {
        guard let text = NativeServiceConditions.rule(binding: value, pinned: pinned, free: free),
              let made = NativeRuleTarget.make(.conditions, text) else { throw NativeToolError.failed("The fixture conditions are a target") }
        return made
    }

    static func subject(_ arguments: [String: NativeJSONValue] = sample, binding value: String = binding) -> [[NativeRuleTarget]] {
        [NativeRuleTarget.serviceSubject(tag: value, arguments: arguments)]
    }

    static func record(_ effect: NativeRuleEffect, tool: String? = toolA, target: NativeRuleTarget? = nil, action: NativeActionClass? = .serviceChanges,
                       scope: NativeRuleScope = .everywhere, updated: Date = start, id: String = UUID().uuidString.lowercased()) -> NativeRuleRecord {
        NativeRuleRecord(id: id, scope: scope, action: action, toolID: tool, target: target, effect: effect, statement: "A fixture rule",
                         createdAt: start, updatedAt: updated)
    }

    static func global(_ choice: NativeRuleChoice = .ask) -> NativeRules {
        var made = NativeRules.defaults
        made.set(choice, for: .serviceChanges)
        return made
    }

    static func resolver(_ records: [NativeRuleRecord], tool: String = toolA, subjects: [[NativeRuleTarget]]? = nil,
                         choice: NativeRuleChoice = .ask, chat: NativeRuleChoice? = nil, plugins: Bool = false) -> NativeRuleResolver {
        var conversation = NativeConversationRules()
        if let chat { conversation.choices[.serviceChanges] = chat }
        var made = NativeRuleResolver(global: global(choice), conversation: conversation, requestText: "", records: records,
                                      context: NativeRuleContext(conversationID: "fixture-chat"), now: start.addingTimeInterval(10))
        made.connectionPermission = plugins
        return made.tool(tool, subjects: subjects ?? subject())
    }

    static func decided(_ records: [NativeRuleRecord], tool: String = toolA, arguments: [String: NativeJSONValue] = sample,
                        binding value: String = binding, choice: NativeRuleChoice = .ask, chat: NativeRuleChoice? = nil,
                        plugins: Bool = false) -> NativeRuleDecision {
        resolver(records, tool: tool, subjects: subject(arguments, binding: value), choice: choice, chat: chat, plugins: plugins)
            .decision(for: .serviceChanges)
    }

    static func bindingPin() throws {
        try require(pluginBinding.count == 64 && pluginBinding.hasPrefix("df2d8592858ba72146d6c3e8"), "The binding of a fixed id and address is a fixed value")
        let spelled = "fixture-hub" + "\n" + "https://fixture-hub.example/mcp"
        try require(pluginBinding == piHash(Data(spelled.utf8)), "The binding hashes the lowercased id, a newline and the address as written")
        try require(pluginBinding == NativeMCPStandingPermission.binding(id: "fixture-hub", endpoint: endpoint), "The id's case makes no difference")
        try require(binding == "fixture-hub:" + pluginBinding, "A rule tag is the lowercased service id, a colon and the binding")
        try require(NativeServiceRuleTag.serviceID(binding) == "fixture-hub", "The service id reads back from a tag")
        let other = NativeServiceRuleTag.make(id: "Other-Hub", endpoint: endpoint)
        try require(other != binding && binding != otherBinding, "Another id or another address makes another tag")
        try require(NativeServiceRuleTag.serviceID(otherBinding) == "fixture-hub", "Another address of the same service keeps its id")
        try require(NativeServiceRuleTag.serviceID("a:b:" + pluginBinding) == "a:b", "An id holding a colon reads back up to the last colon")
        try require(NativeServiceRuleTag.serviceID(pluginBinding) == nil && NativeServiceRuleTag.serviceID(":" + pluginBinding) == nil,
                    "A tag without an id gives none")
        try require(NativeServiceRuleTag.make(id: "FIXTURE-HUB", endpoint: endpoint) == binding, "Ids differing only by case make one tag")
        try require(try tag().value == binding && tag().kind == .service, "The service tag holds the tag unchanged")
        let pair = NativeRuleTarget.serviceSubject(tag: binding, arguments: sample)
        try require(pair.count == 2 && pair[0] == (try tag()) && pair[1].kind == .conditions, "A service call's subject is its tag and its arguments together")
    }

    static func tableShapes() throws {
        let original = NativeRuleRecordStore.tableSQL(name: "native_rule_records", actions: NativeRuleRecordStore.originalActions)
        let actions = NativeRuleRecordStore.tableSQL(name: "native_rule_records_next", actions: NativeRuleRecordStore.earlierActions)
        let cards = NativeRuleRecordStore.tableSQL(name: "native_rule_records_next", actions: NativeRuleRecordStore.earlierActions, cards: true)
        try require(piHash(Data(original.utf8)).hasPrefix("549b268ce54ec536f671e22a"),
                    "The first rules table is created exactly as before")
        try require(piHash(Data(actions.utf8)).hasPrefix("135481b00ace5766de5e48ff"),
                    "The table for more kinds of action is created exactly as before")
        try require(piHash(Data(cards.utf8)).hasPrefix("2bce9939b420a78144a9e4a4"),
                    "The table for card rules is created exactly as before")
        let services = NativeRuleRecordStore.tableSQL(name: "native_rule_records_next", actions: NativeRuleRecordStore.earlierActions,
                                                      cards: true, services: true)
        try require(services.contains("'conditions'") && !cards.contains("conditions"), "Only the new table knows the conditions kind")
    }

    static let insertSQL = """
        INSERT INTO native_rule_records(id, scope_kind, scope_id, action, tool_id, target_kind, target_value, effect, statement, origin,
            origin_conversation_id, origin_message_id, origin_tool_call_id, quote, reason, remaining_uses, expires_at, status,
            created_at, updated_at, revoked_at)
        VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """

    struct Row: Sendable {
        var id: String
        var scope = "everywhere"
        var scopeID: String? = nil
        var action: String?
        var tool: String? = nil
        var kind: String? = nil
        var value: String? = nil
        var effect: String
        var origin = "settings"
        var conversation: String? = nil
        var message: String? = nil
        var call: String? = nil
        var uses: Int? = nil
        var expires: Double? = nil
        var status = "active"
        var revoked: Double? = nil

        var arguments: StatementArguments {
            var list: StatementArguments = [id, scope, scopeID, action, tool, kind, value, effect, "Rule " + id, origin]
            list += [conversation, message, call, "a quote", "a reason", uses, expires, status]
            list += [1_800_000_000.25, 1_800_000_100.5, revoked]
            return list
        }
    }

    static var everyKind: [Row] {
        var rows: [Row] = []
        rows.append(Row(id: "send-recipient", action: "network_sends", tool: "fixture-mail", kind: "recipient", value: "ana@fixture.example",
                        effect: "allow", origin: "chat", conversation: "c1", message: "m1", call: "call-1", uses: 3, expires: 1_800_003_600.75))
        rows.append(Row(id: "send-service", action: "network_sends", kind: "service", value: "fixture-relay", effect: "forbid"))
        rows.append(Row(id: "command-prefix", scope: "conversation", scopeID: "c1", action: "commands", tool: "fixture-shell",
                        kind: "command_prefix", value: "swift build", effect: "allow", origin: "migration"))
        rows.append(Row(id: "folder-edits", scope: "project", scopeID: "p1", action: "file_edits", kind: "folder",
                        value: "/Volumes/Fixture/Locked", effect: "forbid"))
        rows.append(Row(id: "folder-trash", scope: NativeRuleScope.task("t1").kind, scopeID: "t1", action: "trash", kind: "folder", value: "/Volumes/Fixture/Old", effect: "ask"))
        rows.append(Row(id: "kind-wide", scope: "schedule", scopeID: "s1", action: "service_changes", effect: "allow", status: "disabled"))
        rows.append(Row(id: "service-tool", action: "service_changes", tool: "mcp_fixture", effect: "allow", origin: "confirm_card",
                        conversation: "c1", message: "m2", call: "call-2"))
        rows.append(Row(id: "tool-never", action: nil, tool: "mcp_fixture", effect: "forbid", origin: "confirm_card"))
        rows.append(Row(id: "text-only", action: nil, effect: "ask", origin: "chat"))
        rows.append(Row(id: "revoked", action: "payments", effect: "hand_off", origin: "model_card", status: "revoked", revoked: 1_800_000_200))
        return rows
    }

    static func snapshot(_ db: Database) throws -> [String: [String: DatabaseValue]] {
        var rows: [String: [String: DatabaseValue]] = [:]
        for found in try GRDB.Row.fetchAll(db, sql: "SELECT * FROM native_rule_records") {
            let values = Dictionary(uniqueKeysWithValues: found.columnNames.map { ($0, found[$0] as DatabaseValue) })
            rows[found["id"] as String] = values
        }
        return rows
    }

    static func wordsTable(_ db: Database) throws -> String {
        try String.fetchOne(db, sql: "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'native_preference_captures'") ?? ""
    }

    static func indexes(_ db: Database) throws -> Set<String> {
        let sql = "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'native_rule_records' AND sql IS NOT NULL"
        return Set(try String.fetchAll(db, sql: sql))
    }

    static func rejects(_ queue: DatabaseQueue, _ row: Row) -> Bool {
        do {
            try queue.write { try $0.execute(sql: insertSQL, arguments: row.arguments) }
            return false
        } catch {
            return true
        }
    }

    static func migration() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("service-rules-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("fixture.sqlite")
        let artifacts = directory.appendingPathComponent("artifacts")
        let projects = directory.appendingPathComponent("projects")
        let tagged = Row(id: "tagged-early", action: "service_changes", tool: "mcp_fixture", kind: "service", value: binding, effect: "forbid")
        let before: [String: [String: DatabaseValue]]
        let version: Int
        let words: String
        do {
            let repository = try LocalChatRepository(url: url, artifactDirectory: artifacts, projectsDirectory: projects)
            try repository.database.write { db in
                try db.execute(sql: "DROP TABLE native_rule_records")
                try db.execute(sql: "DROP TABLE native_service_rule_departures")
                let old = NativeRuleRecordStore.tableSQL(name: "native_rule_records", actions: NativeRuleRecordStore.earlierActions, cards: true)
                try db.execute(sql: old)
                try db.execute(sql: NativeRuleRecordStore.cardIndexSQL)
                try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = ?", arguments: [NativeRuleRecordStore.serviceRulesMigration])
                try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = ?", arguments: [NativeRuleRecordStore.toolNamesMigration])
                for row in everyKind { try db.execute(sql: insertSQL, arguments: row.arguments) }
            }
            try require(rejects(repository.database, tagged), "Before the migration the table refuses a service tag on a service change")
            let state = try repository.database.read { db in
                (try snapshot(db), try NativeRuleRecordStore.version(db), try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations"))
            }
            try require(state.0.count == everyKind.count && !state.2.contains(NativeRuleRecordStore.serviceRulesMigration),
                        "The fixture file holds every existing kind of rule row and stops before the migration")
            before = state.0
            version = state.1
            try require(state.2.contains(NativePreferenceStore.wordsMigration), "The fixture file already ran the migration registered after this one")
            words = try repository.database.read { try wordsTable($0) }
        }
        let reopened = try LocalChatRepository(url: url, artifactDirectory: artifacts, projectsDirectory: projects)
        let after = try reopened.database.read { db in
            (try snapshot(db), try NativeRuleRecordStore.version(db), try indexes(db),
             try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations"),
             try String.fetchOne(db, sql: "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'native_rule_records'") ?? "")
        }
        try require(after.3.contains(NativeRuleRecordStore.serviceRulesMigration), "Opening the file runs the migration")
        var original = after.0
        for key in original.keys { original[key]?.removeValue(forKey: "service_tool_name") }
        try require(original == before && after.0.values.allSatisfy { $0["service_tool_name"] == .some(.null) },
                    "Every existing field survives the migrations and older rules have no remembered tool name")
        try require(after.3.contains(NativeRuleRecordStore.toolNamesMigration), "Opening the file also adds remembered tool names")
        try require(after.1 == version, "The migration leaves the rules version alone")
        try require(after.2 == ["native_rule_records_status_action", "native_rule_records_origin_message"], "Both indexes exist after the migration")
        try require(after.4.contains("'conditions'"), "The rebuilt table knows the conditions kind")
        try require(try reopened.database.read { try $0.tableExists("native_service_rule_departures") }, "The migration adds the record of services leaving")
        let store = NativeRuleRecordStore(database: reopened.database)
        try require(try store.all().count == everyKind.count, "Every migrated row still reads back")
        let later = try reopened.database.read { db in
            (try wordsTable(db), try db.columns(in: "native_preference_captures").map(\.name))
        }
        try require(after.3.filter { $0 == NativePreferenceStore.wordsMigration }.count == 1, "The later migration stays recorded once and isn't run again")
        try require(later.0 == words && !words.isEmpty, "Running this migration after the later one leaves the later one's table as it was")
        let added = ["before_statement", "after_statement", "held_json"]
        try require(added.allSatisfy { later.1.contains($0) }, "The later migration's columns are still there")

        let queue = reopened.database
        try require(!rejects(queue, tagged), "After the migration a service tag on a service change with its tool is stored")
        let rule = try conditions(["category": .string("beacon")], free: ["label"])
        let conditional = Row(id: "conditional", action: "service_changes", tool: "mcp_fixture", kind: "conditions", value: rule.value, effect: "allow")
        try require(!rejects(queue, conditional), "A conditional allow is stored")
        var invalid: [(Row, String)] = []
        invalid.append((Row(id: "c-never", action: "service_changes", tool: "mcp_fixture", kind: "conditions", value: rule.value, effect: "forbid"),
                        "a conditional never"))
        invalid.append((Row(id: "c-ask", action: "service_changes", tool: "mcp_fixture", kind: "conditions", value: rule.value, effect: "ask"),
                        "a conditional ask"))
        invalid.append((Row(id: "c-toolless", action: "service_changes", kind: "conditions", value: rule.value, effect: "allow"),
                        "a conditional allow with no tool"))
        invalid.append((Row(id: "c-sends", action: "network_sends", tool: "mcp_fixture", kind: "conditions", value: rule.value, effect: "allow"),
                        "conditions on sends"))
        invalid.append((Row(id: "c-nokind", action: nil, tool: "mcp_fixture", kind: "conditions", value: rule.value, effect: "allow"),
                        "conditions with no kind"))
        invalid.append((Row(id: "s-toolless", action: "service_changes", kind: "service", value: binding, effect: "forbid"),
                        "a service tag with no tool"))
        invalid.append((Row(id: "s-trash", action: "trash", tool: "mcp_fixture", kind: "service", value: binding, effect: "forbid"),
                        "a service tag on the Trash"))
        invalid.append((Row(id: "unknown", action: "service_changes", tool: "mcp_fixture", kind: "later_kind", value: "x", effect: "allow"),
                        "an unknown kind"))
        invalid.append((Row(id: "p-forbid", action: "commands", kind: "command_prefix", value: "rm", effect: "forbid"),
                        "a command prefix never"))
        invalid.append((Row(id: "dup", action: "trash", effect: "ask", message: "m2", call: "call-2"), "a second rule from one card"))
        for (row, name) in invalid {
            try require(rejects(queue, row), "The rebuilt table rejects \(name)")
        }
        try require(!rejects(queue, Row(id: "send-tag", action: "network_sends", kind: "service", value: "fixture-relay-two", effect: "allow")),
                    "A service on sends is still stored")
    }

    static func olderReader() throws {
        let queue = try DatabaseQueue()
        try queue.write { db in
            try db.execute(sql: """
                CREATE TABLE native_rule_records (
                    id TEXT PRIMARY KEY NOT NULL, scope_kind TEXT NOT NULL, scope_id TEXT, action TEXT, tool_id TEXT, target_kind TEXT,
                    target_value TEXT, effect TEXT NOT NULL, statement TEXT NOT NULL, origin TEXT NOT NULL, origin_conversation_id TEXT,
                    origin_message_id TEXT, origin_tool_call_id TEXT, quote TEXT, reason TEXT, remaining_uses INTEGER, expires_at DOUBLE,
                    status TEXT NOT NULL, created_at DOUBLE NOT NULL, updated_at DOUBLE NOT NULL, revoked_at DOUBLE
                );
                CREATE TABLE native_rule_version (id INTEGER PRIMARY KEY, value INTEGER NOT NULL);
                INSERT INTO native_rule_version(id, value) VALUES(1, 0);
                """)
            try NativeRuleRecordStore.migrateToolNames(db)
            try db.execute(sql: insertSQL, arguments: Row(id: "kept", action: "service_changes", tool: toolA, effect: "forbid").arguments)
            try db.execute(sql: insertSQL, arguments: Row(id: "later", action: "service_changes", tool: toolA, kind: "later_kind",
                                                          value: "{\"pinned\":{}}", effect: "allow").arguments)
        }
        let read = try NativeRuleRecordStore(database: queue).all()
        try require(read.map(\.id) == ["kept"], "A reader drops a row whose kind it doesn't know, as an older build drops a conditional allow")
        try require(decided([]) == .ask, "With the row dropped the change asks")

        let never = record(.forbid, target: try tag())
        let allow = record(.allow, tool: toolA, action: .serviceChanges)
        let older = resolver([never, allow], subjects: []).decision(for: .serviceChanges)
        try require(older == .ask, "A reader whose calls carry no tag asks rather than running past a tagged never")
        let olderPlugins = resolver([never], subjects: [], plugins: true).decision(for: .serviceChanges)
        try require(olderPlugins == .ask, "A reader whose calls carry no tag asks rather than letting Plugins run past a tagged never")
    }

    static func conditionsKind() throws {
        let made = try conditions(["category": .string("Beacon"), "zone": .string("Café ✓")], free: ["label", "area"])
        try require(made.value.contains("Beacon") && made.value.contains("Café ✓"), "Conditions keep their values' case and characters")
        try require(made.value.contains(binding), "Conditions carry the binding")
        let parsed = NativeServiceConditions.rule(made.value)
        try require(parsed?.free == ["area", "label"] && parsed?.pinned["category"] == .string("Beacon"), "Conditions read back as written")
        let shuffled = "  {\"pinned\":{\"zone\":\"Café ✓\",\"category\":\"Beacon\"},\"free\":[\"label\",\"area\"],\"binding\":\"\(binding)\"} "
        try require(NativeRuleTarget.make(.conditions, shuffled) == nil, "Conditions in another key order or spacing are refused")
        try require(NativeRuleTarget.make(.conditions, made.value) == made, "Conditions in their own canonical form are kept")
        try canonicalOnly()
        let empty = NativeServiceConditions.rule(binding: binding, pinned: [:], free: ["label"])
        let overlap = NativeServiceConditions.rule(binding: binding, pinned: ["label": .string("x")], free: ["label"])
        let doubled = NativeServiceConditions.rule(binding: binding, pinned: ["category": .null], free: ["label", "label"])
        let nameless = NativeServiceConditions.rule(binding: "", pinned: ["category": .null], free: [])
        try require(empty == nil && overlap == nil && doubled == nil && nameless == nil,
                    "Conditions need a binding and at least one pinned value, and free names are distinct from pinned ones")
        let extra = "{\"binding\":\"\(binding)\",\"pinned\":{\"category\":\"beacon\"},\"free\":[],\"except\":[]}"
        try require(NativeRuleTarget.make(.conditions, extra) == nil, "Conditions with a field this build doesn't know are refused")
        let callShape = NativeServiceConditions.call(binding: binding, arguments: sample) ?? ""
        try require(NativeRuleTarget.make(.conditions, callShape) == nil && NativeRuleTarget.make(.conditions, "not json") == nil,
                    "A call's arguments and stray text are not conditions")

        try require((try? NativeRuleRecord.validated(record(.allow, target: made), creating: true)) != nil, "A conditional allow on a tool is valid")
        let refusedRecords: [(NativeRuleRecord, String)] = [
            (record(.forbid, target: made), "a conditional never"),
            (record(.ask, target: made), "a conditional ask"),
            (record(.allow, tool: nil, target: made), "a conditional allow with no tool"),
            (record(.allow, target: made, action: .networkSends), "conditions on sends"),
            (record(.forbid, tool: nil, target: try tag()), "a service tag with no tool"),
        ]
        for (candidate, name) in refusedRecords {
            var caught: NativeRuleRecordError?
            do { _ = try NativeRuleRecord.validated(candidate, creating: true) } catch let error as NativeRuleRecordError { caught = error }
            try require(caught == .invalidTarget, "Validation refuses \(name)")
        }
        let repository = try LocalChatRepository(inMemory: true)
        let store = NativeRuleRecordStore(database: repository.database, now: { start })
        let saved = try store.add(record(.allow, target: made))
        let savedTag = try store.add(record(.forbid, target: try tag()))
        try require(try store.record(id: saved.id) == saved && saved.target == made, "A conditional allow reads back unchanged")
        try require(try store.record(id: savedTag.id)?.target == (try tag()), "A tagged never reads back unchanged")
        let encoded = try JSONEncoder().encode(saved)
        try require(try JSONDecoder().decode(NativeRuleRecord.self, from: encoded) == saved, "A conditional allow round-trips through Codable")
    }

    static func closedMatching() throws {
        let rule = record(.allow, target: try conditions(["category": .string("beacon")], free: ["label"]))
        func runs(_ arguments: [String: NativeJSONValue], binding value: String = binding) -> Bool {
            decided([rule], arguments: arguments, binding: value) == .act(.grant)
        }
        try require(runs(["category": .string("beacon"), "label": .string("Porch")]), "The pinned value with any free value runs")
        try require(runs(["category": .string("beacon"), "label": .string("Shed")]), "Another free value runs")
        try require(runs(["category": .string("beacon")]), "A free argument that's left out runs")
        try require(!runs(["category": .string("siren"), "label": .string("Porch")]), "Another pinned value asks")
        try require(!runs(["label": .string("Porch")]), "A pinned argument that's missing asks")
        try require(!runs(["category": .array([.string("beacon"), .string("siren")]), "label": .string("Porch")]), "A list holding more asks")
        try require(!runs(["category": .string("beacon"), "zone": .string("north")]), "An argument the rule doesn't name asks")
        try require(!runs(["category": .string("Beacon")]), "A value in another case asks")
        try require(!runs(sample, binding: otherBinding), "The same call on another service's binding asks")
        try require(decided([rule], arguments: ["category": .string("siren")]) == .ask, "A call outside the conditions falls back to the setting")
        let other = record(.allow, tool: toolB, target: try conditions(["category": .string("beacon")], free: ["label"]))
        try require(decided([other]) == .ask, "Conditions saved on one tool don't cover another")
    }

    static func canonicalOnly() throws {
        let prefix = "{\"binding\":\"" + binding + "\","
        func refused(_ text: String) -> Bool {
            NativeRuleTarget.make(.conditions, text) == nil && NativeServiceConditions.rule(text) == nil
        }
        let valid = prefix + "\"free\":[],\"pinned\":{\"mode\":\"safe\"}}"
        try require(!refused(valid), "A canonical conditions value is accepted")
        try require(refused(prefix + "\"free\":[],\"pinned\":{\"mode\":\"safe\",\"mode\":\"danger\"}}"), "A pinned name given twice is refused")
        try require(refused(prefix + "\"free\":[],\"free\":[],\"pinned\":{\"mode\":\"safe\"}}"), "A top-level field given twice is refused")
        try require(refused(prefix + "\"free\":[],\"pinned\":{\"mode\":{\"a\":1,\"a\":2}}}"), "A nested name given twice is refused")
        try require(refused(prefix + "\"free\":[],\"pinned\":{\"mode\": \"safe\"}}"), "Extra spacing is refused")
        try require(refused(prefix + "\"free\":[],\"pinned\":{\"id\":9007199254740993}}"), "A number that can't be held exactly is refused")
        try require(NativeServiceConditions.rule(binding: binding, pinned: ["id": .number(9_007_199_254_740_992)], free: []) == nil
                    && NativeServiceConditions.rule(binding: binding, pinned: ["id": .number(.infinity)], free: []) == nil
                    && NativeServiceConditions.rule(binding: binding, pinned: ["id": .array([.number(-9_007_199_254_740_992)])], free: []) == nil,
                    "A pin at 2^53 or beyond, or not finite, is refused")
        let largest = try conditions(["id": .number(9_007_199_254_740_991)])
        try require(decided([record(.allow, target: largest)], arguments: ["id": .number(9_007_199_254_740_991)]) == .act(.grant),
                    "The largest exact number still matches itself")
        try require(decided([record(.allow, target: largest)], arguments: ["id": .number(9_007_199_254_740_992)]) == .ask,
                    "A call number at 2^53 matches nothing")
        try require(!NativeServiceConditions.same(.number(9_007_199_254_740_992), .number(9_007_199_254_740_992))
                    && !NativeServiceConditions.same(.number(.infinity), .number(.infinity)), "A number past exact range never matches, even itself")
    }

    static func valueTypes() throws {
        func runs(_ pinned: NativeJSONValue, _ given: NativeJSONValue?) throws -> Bool {
            let rule = record(.allow, target: try conditions(["value": pinned]))
            var arguments: [String: NativeJSONValue] = [:]
            if let given { arguments["value"] = given }
            return decided([rule], arguments: arguments) == .act(.grant)
        }
        try require(try runs(.number(3), .number(3)) && runs(.number(3), .number(3.0)), "Numbers compare by value")
        try require(try !runs(.number(3), .number(3.5)) && !runs(.number(3), .string("3")), "Another number or a number written as text asks")
        try require(try runs(.bool(true), .bool(true)) && runs(.bool(false), .bool(false)), "True and false match themselves")
        try require(try !runs(.bool(true), .bool(false)) && !runs(.bool(true), .number(1)) && !runs(.bool(false), .null), "True and false match nothing else")
        try require(try runs(.null, .null), "Null matches null")
        try require(try !runs(.null, nil) && !runs(.null, .string("")), "Null matches neither a missing value nor empty text")
        let nested: NativeJSONValue = .object(["where": .object(["level": .number(2), "names": .array([.string("a"), .string("b")])])])
        let reordered: NativeJSONValue = .object(["where": .object(["level": .number(2), "names": .array([.string("b"), .string("a")])])])
        let changed: NativeJSONValue = .object(["where": .object(["level": .number(3), "names": .array([.string("a"), .string("b")])])])
        let widened: NativeJSONValue = .object(["where": .object(["level": .number(2), "names": .array([.string("a"), .string("b")])]),
                                                "more": .bool(true)])
        try require(try runs(nested, nested), "A nested value matches itself")
        try require(try !runs(nested, changed) && !runs(nested, widened), "A nested value that differs or holds more asks")
        try require(try !runs(nested, reordered), "A list inside a value keeps its order")
        try require(try runs(.string("Ünïcödé ✓ 日本"), .string("Ünïcödé ✓ 日本")), "Unicode text matches itself")
        try require(try !runs(.string("Café"), .string("Cafe\u{301}")), "Text matches only in the same characters")
        try require(try !runs(.string("beacon"), .string("BEACON")) && !runs(.string("beacon"), .string("beacon ")), "Text keeps its case and spaces")
        let pair: NativeJSONValue = .array([.string("beacon"), .string("siren")])
        try require(try runs(pair, .array([.string("siren"), .string("beacon")])), "A list matches as a whole in any order")
        try require(try !runs(pair, .array([.string("beacon")])) && !runs(.array([.string("beacon")]), pair), "A list matches only as a whole")
        try require(try !runs(pair, .array([.string("beacon"), .string("siren"), .string("siren")])), "A list with a repeat asks")
        try require(try !runs(.array([.string("beacon")]), .string("beacon")), "A list of one is not the same as its value")
    }

    static func order() throws {
        let narrow = try conditions(["category": .string("beacon")], free: ["label"])
        for (first, second) in [(start, start.addingTimeInterval(60)), (start.addingTimeInterval(60), start)] {
            let never = record(.forbid, updated: first)
            let tagged = record(.forbid, target: try tag(), updated: first)
            let allow = record(.allow, target: narrow, updated: second)
            try require(decided([never, allow]) == .handOff && decided([allow, never]) == .handOff,
                        "A never on a tool beats a conditional allow in either save order")
            try require(decided([tagged, allow]) == .handOff, "A tagged never beats a conditional allow in either save order")
            let kindNever = record(.forbid, tool: nil, updated: first)
            try require(decided([kindNever, allow]) == .handOff, "A never for every service change beats a conditional allow")
            let leave = record(.handOff, updated: first)
            try require(decided([leave, allow]) == .handOff, "A rule that stops beats a conditional allow")
            let wholeTool = record(.allow, scope: .conversation("fixture-chat"), updated: second)
            try require(decided([never, wholeTool]) == .handOff, "A never beats a whole tool allow in either save order")
            let toolLess = record(.forbid, action: nil, updated: first)
            try require(decided([toolLess, allow]) == .handOff, "A never on the tool with no kind beats a conditional allow")
        }
        let never = record(.forbid)
        try require(decided([never], tool: toolB) == .ask && decided([never, record(.allow, tool: toolB)], tool: toolB) == .act(.grant),
                    "A never on one tool leaves another tool's allow alone")
        let whole = record(.allow)
        let narrowAllow = record(.allow, target: narrow)
        let both = resolver([whole, narrowAllow]).decide(for: .serviceChanges)
        try require(both.decision == .act(.grant) && both.authorizedBy == [narrowAllow.id], "Conditions rank above a whole tool allow")
        let outside = resolver([whole, narrowAllow], subjects: subject(["category": .string("siren")])).decide(for: .serviceChanges)
        try require(outside.decision == .act(.grant) && outside.authorizedBy == [whole.id], "Outside the conditions the whole tool allow decides")
        let ask = record(.ask)
        try require(decided([ask, narrowAllow]) == .act(.grant), "A conditional allow outranks an ask on the whole tool")
        let tagged = record(.allow, target: try tag())
        let untagged = record(.allow, id: "untagged-allow")
        try require(decided([tagged]) == .act(.grant) && decided([untagged]) == .act(.grant), "A tool allow matches with or without the tag")
        try require(decided([tagged, untagged]) == .act(.grant), "A tagged and an untagged allow on the same tool both match")
        try require(decided([record(.allow, target: try tag(otherBinding))]) == .ask, "A tag for another service's binding doesn't match")
        try require(decided([record(.forbid, target: try tag(otherBinding))], plugins: true) == .act(.grant),
                    "A never tagged for another binding leaves this call alone")
        let resolution = NativeRuleMatcher.resolve([never, narrowAllow, whole], query: resolver([]).query(for: .serviceChanges),
                                                   context: NativeRuleContext(conversationID: "fixture-chat"), at: start.addingTimeInterval(10),
                                                   honoringLimitedUse: false)
        try require(resolution?.decidedBy.id == never.id && Set(resolution?.overridden.map(\.id) ?? []) == [narrowAllow.id, whole.id],
                    "Both allows a never beat are listed as overridden")
    }

    static func plugins() throws {
        try require(decided([], plugins: true) == .act(.grant), "What Plugins allows runs when nothing is saved")
        try require(decided([record(.forbid)], plugins: true) == .handOff, "A never beats what Plugins allows")
        try require(decided([record(.forbid, target: try tag())], plugins: true) == .handOff, "A tagged never beats what Plugins allows")
        try require(decided([record(.forbid)], tool: toolB, plugins: true) == .act(.grant),
                    "A never on one tool leaves another tool's Plugins permission acting")
        try require(decided([record(.forbid, target: try tag())], tool: toolB, plugins: true) == .act(.grant),
                    "A tagged never on one tool leaves another tool's Plugins permission acting")
        try require(decided([], chat: .ask, plugins: true) == .ask, "A chat set to ask still makes the Plugins permission ask")
        try require(decided([], choice: .handOff, plugins: true) == .handOff, "Don't allow for service changes stops the Plugins permission")
        try require(decided([record(.ask)], plugins: true) == .ask, "A saved ask on the tool beats the Plugins permission")
        let narrow = record(.allow, target: try conditions(["category": .string("beacon")], free: ["label"]))
        try require(decided([narrow], arguments: ["category": .string("siren")], plugins: true) == .act(.grant),
                    "A call outside a conditional allow still falls back to the Plugins permission")
        let tagged = record(.forbid, target: try tag())
        let untargeted = NativeRuleMatcher.restrictsUntargeted([tagged], query: resolver([], tool: toolB).query(for: .serviceChanges),
                                                               context: NativeRuleContext(conversationID: "fixture-chat"), at: start)
        try require(!untargeted, "A tagged never on one tool doesn't restrict another tool's call")
    }

    static func sendGuards() throws {
        let definition = NativeToolDefinition(id: toolA, name: toolA, title: "Fixture hub: set_widget", description: "Fixture",
                                              parameters: .object(["type": .string("object")]), confirmation: .none, effect: .write,
                                              action: .serviceChanges, isAvailable: { true }, execute: { _ in .null },
                                              service: NativeServiceTool(tool: "set_widget", service: "Fixture hub", detail: "Fixture", host: "fixture-hub.example"))
        var tagged = definition
        tagged.ruleSubjects = { arguments in [NativeRuleTarget.serviceSubject(tag: binding, arguments: arguments)] }
        let worded = NativeActionDescription.describe(tagged, arguments: sample)
        try require(worded == NativeActionDescription.describe(definition, arguments: sample), "A tagged service change is worded as before")
        try require(!worded.contains("Send through") && !worded.contains(binding) && !worded.contains("Porch"),
                    "A service change is never worded as a send and shows no binding or argument")

        var typed = resolver([])
        typed.asked = NativeInstructionClaim()
        typed.typed = NativeTypedWords(typed: "Set the beacon on the porch " + binding)
        try require(typed.instructed(typed.query(for: .serviceChanges), honoringLimitedUse: false) == nil,
                    "A service change never takes the you-asked-for-this path")
        try require(typed.decision(for: .serviceChanges) == .ask, "A service change with a claim still asks")
        try require(!tagged.authorizable && NativeCompanionWorker.instructionClaim(tagged, sample, action: .serviceChanges) == nil,
                    "A service change can't claim it was asked for")

        let narrow = record(.allow, target: try conditions(["category": .string("beacon")], free: ["label"]))
        let outside = resolver([narrow], subjects: subject(["category": .string("siren"), "label": .string("Porch")]))
        let why = outside.explain(for: .serviceChanges)
        let shown = why.map { RefusalCopy.plain($0) } ?? ""
        try require(why?.kind == .outside && why?.subject == nil, "A call outside a conditional allow names no subject")
        try require(!shown.contains(binding) && !shown.contains("siren") && !shown.contains("{"), "The reason shows no binding or argument")
        let never = record(.forbid, target: try tag())
        let neverShown = resolver([never]).explain(for: .serviceChanges).map { RefusalCopy.plain($0) } ?? ""
        try require(!neverShown.isEmpty && !neverShown.contains(binding) && !neverShown.contains("sending to"),
                    "A tagged never's reason shows no binding and doesn't say sending")
        let rows = [RuleRows.sentence(never), RuleRows.sentence(narrow), RuleRows.sentence(record(.allow, target: try tag()))]
        try require(rows.allSatisfy { !$0.contains(binding) && !$0.contains("sending to") && !$0.contains("{") },
                    "A rule sentence for a tagged or conditional rule shows no binding or argument")
    }

    static func otherClasses() throws {
        let recipient = NativeRuleTarget.make(.recipient, "ana@fixture.example")
        let folder = NativeRuleTarget.make(.folder, "/Volumes/Fixture/Notes")
        let prefix = NativeRuleTarget.make(.commandPrefix, "swift build")
        let pairs: [(NativeActionClass, NativeRuleTarget?)] = [(.networkSends, recipient), (.fileEdits, folder), (.commands, prefix), (.trash, folder)]
        for (action, target) in pairs {
            let samples = [record(.allow, tool: "t", target: target, action: action), record(.allow, tool: nil, target: target, action: action),
                           record(.forbid, tool: "t", action: action), record(.forbid, tool: nil, action: action)]
            try require(samples.map { $0.rank(for: action) } == [3, 2, 1, 0] && samples.map(\.specificity) == [3, 2, 1, 0],
                        "Specificity is unchanged for \(action.rawValue)")
            for lhs in samples {
                for rhs in samples where lhs.id != rhs.id {
                    try require(NativeRuleMatcher.precedes(lhs, rhs, action: action) == NativeRuleMatcher.precedes(lhs, rhs),
                                "Precedence is unchanged for \(action.rawValue)")
                }
            }
        }
        let context = NativeRuleContext(conversationID: "fixture-chat")
        func settle(_ records: [NativeRuleRecord], _ action: NativeActionClass, _ target: NativeRuleTarget?) -> NativeRuleDecision {
            let made = NativeRuleResolver(global: .defaults, conversation: NativeConversationRules(), requestText: "", records: records,
                                          context: context, now: start.addingTimeInterval(10))
            let scoped = made.tool("t", targets: target.map { [$0] } ?? [])
            return scoped.settle(scoped.query(for: action), honoringLimitedUse: false).decision
        }
        try require(settle([record(.forbid, tool: nil, action: .networkSends), record(.allow, tool: nil, target: recipient, action: .networkSends)],
                           .networkSends, recipient) == .act(.grant), "For sends a narrower allow still beats a never on the kind")
        try require(settle([record(.forbid, tool: nil, action: .fileEdits), record(.allow, tool: nil, target: folder, action: .fileEdits)],
                           .fileEdits, NativeRuleTarget.make(.folder, "/Volumes/Fixture/Notes/a.txt")) == .act(.grant),
                    "For folders a narrower allow still beats a never on the kind")
        try require(settle([record(.forbid, tool: "t", action: nil), record(.allow, tool: "t", target: prefix, action: .commands)],
                           .commands, NativeRuleTarget.candidate(.commandPrefix, "swift build -c release")) == .act(.grant),
                    "For commands a prefix allow still beats a never on the tool")
    }

    static let schema: NativeJSONValue = .object([
        "type": .string("object"),
        "properties": .object(["category": .object([:]), "label": .object(["type": .string("string")]), "zone": .object(["type": .string("string")])]),
        "additionalProperties": .bool(false),
    ])

    static func tool(_ name: String, readOnly: Bool) -> NativeMCPDiscoveredTool {
        NativeMCPDiscoveredTool(name: name, description: "Fixture " + name, inputSchema: schema,
                                hints: NativeMCPToolHints(readOnly: readOnly, destructive: nil, idempotent: nil, openWorld: nil))
    }

    static func service(permissions: NativeMCPStandingPermission) async throws
        -> (NativeMCPManager, NativeMCPChangesConnection, NativeMCPServerConfiguration) {
        let tools = [tool("peek_widget", readOnly: true), tool("set_widget", readOnly: false), tool("clear_widget", readOnly: false)]
        let scopes: Set<String> = ["focused", "assistant", IntegrationsText.ownWorkScope]
        let server = try NativeMCPServerConfiguration(id: UUID().uuidString, name: "Fixture hub", endpoint: endpoint, readTools: ["peek_widget"],
                                                      actTools: ["set_widget", "clear_widget"], scopes: scopes, permissions: permissions)
        let connection = NativeMCPChangesConnection(tools)
        let manager = NativeMCPManager(servers: [server], enabled: Set(tools.map { server.toolID($0.name) }), factory: { _ in connection })
        await manager.connect(server.id)
        try require(manager.servers.first?.connected == true, "The fixture service connects")
        return (manager, connection, server)
    }

    static func liveService() async throws {
        let (manager, _, server) = try await service(permissions: NativeMCPStandingPermission(tools: ["set_widget"]))
        let definitions = manager.authority.definitions(scope: "focused")
        guard let set = definitions.first(where: { $0.id == server.toolID("set_widget") }),
              let clear = definitions.first(where: { $0.id == server.toolID("clear_widget") }),
              let peek = definitions.first(where: { $0.id == server.toolID("peek_widget") }) else {
            throw NativeToolError.failed("The fixture tools are offered")
        }
        let live = server.ruleTag
        let subjects = set.ruleSubjects?(sample) ?? []
        try require(subjects.count == 1 && subjects[0].count == 2, "A change call carries one subject")
        try require(subjects[0][0].kind == .service && subjects[0][0].value == live, "The subject's tag is the service's binding")
        let call = NativeServiceConditions.parsedCall(subjects[0][1].value)
        try require(call?.binding == live && call?.arguments == sample, "The subject holds the call's arguments")
        try require(peek.ruleSubjects == nil, "A read carries no subject")
        let shown = NativeActionDescription.describe(set, arguments: sample)
        try require(!shown.contains("Send through") && !shown.contains(live) && !shown.contains("Porch"), "A live service change isn't worded as a send")

        let rules = NativeRuleSource()
        func chat(_ definition: NativeToolDefinition, _ arguments: [String: NativeJSONValue] = sample) -> NativeRuleDecision? {
            ChatStore.ruled(definition, rules: rules, store: nil, conversationID: "fixture-chat", requestText: "Set the widget")
                .chatDecision?(arguments).decision
        }
        func handed(_ definition: NativeToolDefinition, _ arguments: [String: NativeJSONValue] = sample) -> NativeRuleDecision {
            NativeCompanionWorker.ruleDecision(definition, arguments, resolver: rules.resolver(for: "fixture-chat", requestText: ""),
                                               honoringLimitedUse: false).decision
        }
        try require(chat(set) == .act(.grant) && handed(set) == .act(.grant), "The Plugins permission acts in chat and in handed-off work")
        try require(chat(clear) == .ask && handed(clear) == .ask, "A tool Plugins doesn't allow asks")
        let liveTag = try tag(live)
        rules.setRecords([record(.forbid, tool: set.id, target: liveTag)])
        try require(chat(set) == .handOff && handed(set) == .handOff, "A tagged never beats Plugins in chat and in handed-off work")
        rules.setRecords([record(.forbid, tool: clear.id, target: liveTag)])
        try require(chat(set) == .act(.grant) && handed(set) == .act(.grant), "A never on another tool leaves the Plugins permission acting")
        let narrow = try conditions(["category": .string("beacon")], free: ["label"], binding: live)
        rules.setRecords([record(.allow, tool: clear.id, target: narrow)])
        try require(chat(clear) == .act(.grant) && handed(clear) == .act(.grant), "A matching conditional allow runs in chat and in handed-off work")
        let siren: [String: NativeJSONValue] = ["category": .string("siren")]
        try require(chat(clear, siren) == .ask && handed(clear, siren) == .ask, "A call outside it asks in chat and in handed-off work")
        rules.setRecords([record(.allow, tool: clear.id, target: narrow), record(.forbid, tool: clear.id, target: liveTag)])
        try require(chat(clear) == .handOff && handed(clear) == .handOff, "A never beats the conditional allow on a live service")

        let withTargets = NativeCardSubject(action: .serviceChanges, toolID: clear.id, toolTitle: clear.title,
                                            targets: subjects.flatMap { $0 }, service: clear.service)
        let without = NativeCardSubject(action: .serviceChanges, toolID: clear.id, toolTitle: clear.title, service: clear.service)
        try require(NativeCardChoices.coverage(withTargets) == .wholeTool && NativeCardChoices.signature(withTargets) == NativeCardChoices.signature(without),
                    "The subject doesn't change what a card covers")
        let place = NativeCardPlace.chat(conversationID: "fixture-chat")
        let fuller = NativeCardChoices.offered(withTargets, place: place)
        try require(fuller.filter { $0.kind != .allowWhen } == NativeCardChoices.offered(without, place: place) && fuller.contains { $0.kind == .allowWhen },
                    "The call in the subject adds only allow when to a card's choices")
        let saved = NativeCardChoices.records(.never, subject: withTargets, place: place, originMessageID: nil)
        try require(saved.count == 1 && saved[0].target == liveTag && saved[0].toolID == clear.id, "A card's never carries the service's binding")
    }

    static func scheduled() async throws {
        let (manager, connection, server) = try await service(permissions: NativeMCPStandingPermission(all: true))
        let id = server.toolID("set_widget")
        let offered = manager.authority.offeredName(id, scope: IntegrationsText.ownWorkScope)
        let live = server.ruleTag
        var harness = try NativeCompanionHarness(rules: [.serviceChanges: .act]) { messages in
            NativeCompanionScriptedModel.toolResults(messages).isEmpty
                ? NativeCompanionScriptedModel.call(offered, "{\"category\":\"beacon\",\"label\":\"Porch\"}")
                : NativeCompanionScriptedModel.text("Finished.")
        }
        let tools = manager.authority.definitions(scope: IntegrationsText.ownWorkScope)
        let thread = harness.thread
        harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread.current, tools: tools) }
        let narrow = try conditions(["category": .string("beacon")], free: ["label"], binding: live)
        try harness.saveRecords([
            record(.allow, tool: id),
            record(.allow, tool: id, target: try tag(live)),
            record(.allow, tool: id, target: narrow),
            record(.allow, tool: nil),
            record(.allow, tool: id, scope: .schedule("fixture-schedule")),
        ])
        let run = try harness.create("Set the widget", mode: "scheduled", scheduleID: "fixture-schedule")
        let done = try await harness.runUntilSettled()
        try require(done.state == .completed && connection.count("set_widget") == 0 && (try harness.effects(run)).isEmpty,
                    "A scheduled run changes nothing with every kind of rule saved and Plugins allowing the whole service")
    }
}
