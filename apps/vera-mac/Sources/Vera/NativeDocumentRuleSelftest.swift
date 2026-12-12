import Foundation
import GRDB

@MainActor
enum NativeDocumentRuleSelftest {
    typealias Require = NativeSpokenAskSelftest.Require
    typealias Talk = CompanionAskedWorkTransport
    typealias Harness = CompanionAskedWorkFixture.Harness
    typealias Judged = NativeCompanionClaim.Verdict

    nonisolated static let askDocuments = "Ask me before you write documents."
    nonisolated static let asked = "Write me a short guide to saving seeds."
    nonisolated static let direct = "Make a document called Seed saving with my notes on drying seeds."
    nonisolated static let both = "Ask me before you write documents, and write me a short guide to saving seeds."
    nonisolated static let dontStart = "Don't start anything, just sort the seed packets by planting month."
    nonisolated static let noted = "I'll ask you first from now on."
    nonisolated static let onIt = "I'm on it."
    nonisolated static let promise = "I'll write you a short guide to saving seeds."
    nonisolated static let again = "I'll get that guide going for you now."
    nonisolated static let documentsAnswer = #"{"permission": {"ask_first": ["documents"]}}"#
    nonisolated static let nothing = #"{"preference": null}"#
    nonisolated static let title = "Seed saving"

    static func run() async throws {
        let counter = NativeRuleRecordsCounter()
        let require: Require = { condition, name in
            try NativeTaskFixture.require(condition, name)
            counter.bump()
        }
        try kind(require)
        try migration(require)
        try await allowedByDefault(require)
        try await saidToCompanion(require)
        try await asksWithRule(require)
        try await promisedStartDoesNotAsk(require)
        try await generalStartDoesNotAsk(require)
        try placeRead(require)
        try await promisedPlace(require)
        try await placeKeptAcrossCarryOn(require)
        try cardShowsNoArgumentNames(require)
        try await ordinaryChatAsks(require)
        try await ruleAndRequestTogether(require)
        try await settingsAskFirst(require)
        try await settingsNotAllowed(require)
        try await dontStartAnything(require)
        print("NATIVE DOCUMENT RULE SELFTEST OK (\(counter.value) checks)")
    }

    static func fail(_ message: String) -> NativeTaskFixture.Failure { NativeSpokenAskSelftest.fail(message) }

    nonisolated static func document() -> NativeChatToolCall {
        Talk.call(NativeTaskTools.toolName, ["worker_type": .string("document"), "objective": .string("A short guide to saving seeds"),
                                             "title": .string(title), NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)])
    }

    nonisolated static func claimed(_ messages: [NativeChatMessage]) -> NativeChatStreamSnapshot? {
        messages.first?.content == NativeReplyMatch.claimPrompt ? Talk.say(NativeRequestAuthorizer.plainClaim(messages)) : nil
    }

    static func harness() throws -> Harness {
        let harness = try CompanionAskedWorkFixture.harness { user, messages, _ in
            if let claim = claimed(messages) { return claim }
            if Talk.answered(messages) { return Talk.say(onIt) }
            if user == asked || user == direct || user == both { return Talk.hand([document()]) }
            return Talk.say(noted)
        }
        harness.store.prepareRuleRecords()
        return harness
    }

    static func capture(_ harness: Harness) {
        harness.store.capturesPreferences = true
        let rule = String(askDocuments.dropLast())
        let answer = documentsAnswer
        let none = nothing
        harness.store.preferenceClassifier = { body in body.contains(rule) ? answer : none }
    }

    static func plant(_ harness: Harness) throws -> NativeRuleRecord {
        guard let store = harness.store.nativeRuleRecordStore,
              let saved = try NativeSpokenAsk.save([.documents], conversationID: harness.threadID, messageID: UUID().uuidString,
                                                   quote: askDocuments, store: store).first else {
            throw fail("The rule said in conversation is saved")
        }
        harness.store.reloadRuleRecords()
        return saved
    }

    static func spoken(_ store: ChatStore) -> [NativeRuleRecord] {
        store.ruleRecords.filter { NativeSpokenAsk.isSpoken($0) && $0.action == .documents }
    }

    static func references(_ harness: Harness) throws -> [NativeTaskReference] {
        try harness.repository.taskReferences(conversationID: nil)
    }

    static func cardUp(_ harness: Harness, _ text: String, in id: String) async throws -> (UUID, NativeToolConfirmationRequest) {
        let accepted: Bool = harness.store.sendText(text, conversationID: id, fromComposer: true)
        try NativeTaskFixture.require(accepted, "The message is accepted: \(text)")
        try await CompanionTalkControlFixture.eventually("The card comes up") { !harness.store.turnConfirmations.isEmpty }
        guard let (reply, request) = harness.store.turnConfirmations.first else { throw fail("The card exists") }
        return (reply, request)
    }

    static func settled(_ harness: Harness) async throws {
        try await CompanionTalkControlFixture.eventually("The reply settles") {
            !harness.store.conversationTurns.contains { $0.state == .pending || $0.state == .running }
        }
    }

    static func expectedSentence(_ request: NativeToolConfirmationRequest) -> String? {
        guard let data = request.request.data(using: .utf8), let arguments = try? NativeJSONValue.piRead(data).piObject,
              let summary = NativeTaskTools.summary(arguments) else { return nil }
        let phrase: String = summary.prefix(1).lowercased() + String(summary.dropFirst())
        return "Sam wants to \(phrase)."
    }

    static func twoChoices(_ require: Require, _ request: NativeToolConfirmationRequest, _ label: String) throws {
        try require(request.subject?.action == .documents && request.subject?.spokenAsk == true, "\(label): the card is about creating documents")
        try require(request.choices.map(\.kind) == [.decline, .allowOnce] && request.choices.map(\.title) == ["Decline", "Allow"],
                    "\(label): the card offers exactly Decline and Allow: \(request.choices.map(\.title))")
        let sentence = NativeToolConfirmationBar.sentence(for: request, actor: "Sam")
        try require(sentence == expectedSentence(request), "\(label): the card asks in the start's own words: \(sentence)")
    }

    static func kind(_ require: Require) throws {
        try require(NativeActionClass.documents.rawValue == "documents" && NativeActionClass.documents.title == "Create documents"
                    && NativeActionClass.documents.detail == "Writing a document and saving it in your Library.",
                    "The kind has its name and its line")
        try require(NativeRules.defaults.choice(for: .documents) == .act && NativeRules(choices: [:]).choice(for: .documents) == .act,
                    "Creating documents is allowed by default")
        let older = try JSONDecoder().decode(NativeRules.self, from: Data(#"{"commands": "ask", "defaults_revision": "2"}"#.utf8))
        try require(older.choice(for: .documents) == .act, "Saved settings from before the kind existed still allow it")
        try require(NativeActionClass.configurable.contains(.documents) && NativeActionClass.documents.floorItem == nil,
                    "The kind is one the person can choose for")
        try require(RulesCopy.lineTemplate(.documents) == "Choose when \(CompanionSentence.placeholder) asks before creating a document"
                    && RulesCopy.screenStrings(name: nil).contains(NativeActionClass.documents.title),
                    "Settings shows the kind with its line")
        let C = NativePreferenceClassifier.self
        try require(C.askFirstForm.contains("\"documents\"") && C.askFirstForm.contains(NativeActionClass.documents.title)
                    && C.askFirstForm.contains(NativeActionClass.documents.detail), "The read with each message knows the kind")
        try require(C.classify(documentsAnswer) == .askFirst([.documents]), "The ask first form reads the kind")
        try require(RuleRows.chatSentence(.documents, .ask) == "Always ask before creating documents"
                    && RuleRows.chatSentence(.documents, .handOff) == "Not allowed: documents"
                    && RuleOfferCopy.words(.documents) == "creating documents" && NativeDotContext.headerNoun(.documents) == "documents",
                    "Each place words the kind its own way")
        let resolver = NativeRuleResolver(global: .defaults, conversation: NativeConversationRules(), requestText: "")
        try require(NativeDotContext.render(resolver: resolver).contains("Create documents: Allowed."), "The companion is told the setting")
    }

    nonisolated static let columns = "id, scope_kind, scope_id, action, tool_id, target_kind, target_value, effect, statement, origin, origin_conversation_id, origin_message_id, origin_tool_call_id, quote, reason, remaining_uses, expires_at, status, created_at, updated_at, revoked_at, service_tool_name"

    nonisolated static func insert(_ db: Database, _ values: StatementArguments) throws {
        let marks = Array(repeating: "?", count: 22).joined(separator: ", ")
        try db.execute(sql: "INSERT INTO native_rule_records(\(columns)) VALUES(\(marks))", arguments: values)
    }

    nonisolated static func documentRow(_ id: String, message: String) -> StatementArguments {
        [id, "everywhere", nil, "documents", nil, nil, nil, "ask", "Always ask before creating documents", "chat", "c1", message,
         NativeSpokenAsk.discriminator(.documents), "Ask me first.", nil, nil, nil, "active", 1_800_000_300.0, 1_800_000_300.0, nil, nil]
    }

    nonisolated static func rejects(_ queue: DatabaseQueue, _ values: StatementArguments) -> Bool {
        do {
            try queue.write { try insert($0, values) }
            return false
        } catch {
            return true
        }
    }

    nonisolated static func snapshot(_ db: Database) throws -> [String: [String: DatabaseValue]] {
        var rows: [String: [String: DatabaseValue]] = [:]
        for found in try Row.fetchAll(db, sql: "SELECT * FROM native_rule_records") {
            rows[found["id"] as String] = Dictionary(uniqueKeysWithValues: found.columnNames.map { ($0, found[$0] as DatabaseValue) })
        }
        return rows
    }

    static func migration(_ require: Require) throws {
        let queue = try DatabaseQueue()
        try queue.write { db in
            try db.execute(sql: NativeRuleRecordStore.tableSQL(name: "native_rule_records", actions: NativeRuleRecordStore.earlierActions,
                                                               cards: true, services: true))
            try db.execute(sql: "ALTER TABLE native_rule_records ADD COLUMN service_tool_name TEXT")
            try db.execute(sql: NativeRuleRecordStore.cardIndexSQL)
            try insert(db, ["kept-send", "everywhere", nil, "network_sends", "fixture-mail", "recipient", "ana@fixture.example", "allow", "Rule one",
                            "chat", "c1", "m1", "call-1", "a quote", "a reason", 3, 1_800_003_600.75, "active", 1_800_000_000.25, 1_800_000_100.5, nil, nil])
            try insert(db, ["kept-service", "conversation", "c1", "service_changes", "mcp_fixture", "service", "fixture-binding", "forbid", "Rule two",
                            "confirm_card", "c1", "m2", "call-2", nil, nil, nil, nil, "active", 1_800_000_001.0, 1_800_000_002.0, nil, "file_issue"])
            try insert(db, ["kept-revoked", "everywhere", nil, "payments", nil, nil, nil, "hand_off", "Rule three", "settings", nil, nil, nil,
                            nil, nil, nil, nil, "revoked", 1_800_000_003.0, 1_800_000_004.0, 1_800_000_005.0, nil])
            try insert(db, ["kept-tool", "everywhere", nil, nil, "mcp_fixture", nil, nil, "forbid", "Rule four", "confirm_card", nil, nil, nil,
                            nil, nil, nil, nil, "disabled", 1_800_000_006.0, 1_800_000_007.0, nil, nil])
        }
        try require(rejects(queue, documentRow("early", message: "m8")), "A table built with the earlier kinds refuses a documents rule")
        let before = try queue.read { try snapshot($0) }
        try require(before.count == 4, "The fixture table holds every earlier row")
        try queue.write { try NativeRuleRecordStore.migrateDocuments($0) }
        let after = try queue.read { db in
            (try snapshot(db),
             Set(try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'native_rule_records' AND sql IS NOT NULL")),
             try db.columns(in: "native_rule_records").map(\.name))
        }
        try require(after.0 == before, "Every earlier row survives the rebuild with every field, the remembered tool name included")
        try require(after.1 == ["native_rule_records_status_action", "native_rule_records_origin_message"], "Both indexes exist after the rebuild")
        try require(after.2 == columns.components(separatedBy: ", "), "The rebuilt table keeps the columns in their order")
        try require(!rejects(queue, documentRow("later", message: "m9")), "After the rebuild a documents rule is stored")
        try require(rejects(queue, ["bad", "everywhere", nil, "documents", nil, "folder", "/Volumes/Fixture", "forbid", "Rule", "settings", nil, "m10", nil,
                                    nil, nil, nil, nil, "active", 1.0, 1.0, nil, nil]), "A folder on documents is still refused")
        try require(NativeRuleRecordStore.earlierActions + ["documents"] == NativeRuleRecordStore.storedActions,
                    "The earlier list is frozen and the live list adds documents")
        let repository = try LocalChatRepository(inMemory: true)
        let ran = try repository.database.read { try String.fetchAll($0, sql: "SELECT identifier FROM grdb_migrations") }
        try require(ran.contains(NativeRuleRecordStore.documentsMigration) && NativeRuleRecordStore.documentsMigration.hasSuffix("V55"),
                    "A new file runs the rebuild")
        let fresh = repository.database
        try require(!rejects(fresh, documentRow("fresh", message: "m11")), "A new file stores a documents rule")
    }

    static func allowedByDefault(_ require: Require) async throws {
        let harness = try harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        let reply = try await CompanionAskedWorkFixture.send(harness, asked, typed: true)
        let start = reply.toolActivities.first { $0.toolID == NativeTaskTools.toolID }
        try require(start?.confirmationRequired == false && harness.store.turnConfirmations.isEmpty, "With the default a document start shows no card")
        try require(try references(harness).count == 1 && (start?.result ?? "").contains("\"started\":true"), "With the default the document starts")
    }

    static func saidToCompanion(_ require: Require) async throws {
        let harness = try harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        capture(harness)
        let reply = try await CompanionAskedWorkFixture.send(harness, askDocuments, typed: true)
        try require(reply.toolActivities.isEmpty, "The model called nothing")
        let saved = spoken(harness.store)
        guard let rule = saved.first, saved.count == 1 else { throw fail("Exactly one rule is saved: \(saved.count)") }
        try require(rule.scope == .everywhere && rule.effect == .ask && rule.status == .active && rule.quote == askDocuments,
                    "The rule asks first before creating documents, everywhere")
        guard let row = harness.store.ruleRows().first(where: { row in
            if case .saved(let id) = row.source { return id == rule.id }
            return false
        }) else { throw fail("The rule shows in the saved rules list") }
        try require(row.sentence == "Always ask before creating documents" && row.place == .literal(RuleRows.everywhere),
                    "The saved rule reads Always ask before creating documents, everywhere: \(row.sentence)")
        try require(try references(harness).isEmpty, "Nothing is started")
    }

    static func asksWithRule(_ require: Require) async throws {
        let harness = try harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        _ = try plant(harness)
        for text in [asked, direct] {
            let count = try references(harness).count
            let (declineReply, declineRequest) = try await cardUp(harness, text, in: harness.threadID)
            try twoChoices(require, declineRequest, text)
            try require(try references(harness).count == count, "Nothing starts while the card is up")
            harness.store.resolveTurnConfirmation(declineReply, approved: false, requestID: declineRequest.id)
            try await settled(harness)
            try require(try references(harness).count == count, "Decline starts nothing")
            let (allowReply, allowRequest) = try await cardUp(harness, text, in: harness.threadID)
            try twoChoices(require, allowRequest, text)
            harness.store.resolveTurnConfirmation(allowReply, approved: true, requestID: allowRequest.id)
            try await settled(harness)
            try require(try references(harness).count == count + 1, "Allow starts one document")
            try require(spoken(harness.store).count == 1, "Allow saves nothing and the rule still stands")
        }
        let (nextReply, nextRequest) = try await cardUp(harness, asked, in: harness.threadID)
        try twoChoices(require, nextRequest, "The next request")
        harness.store.resolveTurnConfirmation(nextReply, approved: false, requestID: nextRequest.id)
        try await settled(harness)
    }

    static func promisedStartDoesNotAsk(_ require: Require) async throws {
        let harness = try CompanionPromiseCarryOnFixture.scripted { _, messages, _ in
            if CompanionPromiseCarryOnFixture.judged(messages) { return CompanionPromiseCarryOnFixture.verdict(messages, promises: [promise, again]) }
            if let claim = claimed(messages) { return claim }
            if Talk.answered(messages) { return Talk.say(onIt) }
            return Talk.say(CompanionPromiseCarryOnFixture.carried(messages) ? again : promise)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        harness.store.prepareRuleRecords()
        _ = try plant(harness)
        let reply = try await CompanionAskedWorkFixture.send(harness, asked, typed: true)
        let start = reply.toolActivities.first { $0.toolID == NativeTaskTools.toolID }
        try require(start?.id.hasPrefix("app-start-") == true && start?.confirmationRequired == false && harness.store.turnConfirmations.isEmpty,
                    "The app's own start is general work, so the documents rule shows no card for it")
        try require(try references(harness).count == 1 && (start?.result ?? "").contains("\"started\":true"), "The app's own start starts once")
        try require(spoken(harness.store).count == 1, "The rule still stands")
    }

    nonisolated static let porch = "Turn on the porch light."

    static func generalStartDoesNotAsk(_ require: Require) async throws {
        let general: [String: NativeJSONValue] = ["worker_type": .string(NativeTaskTools.generalWorkerType), "objective": .string(porch),
                                                  NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)]
        let written: [String: NativeJSONValue] = ["worker_type": .string("document"), "objective": .string(asked),
                                                  NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)]
        var here = written
        here[NativeTaskTools.placeKey] = .string(NativeTaskTools.inReply)
        try require(!NativeTaskTools.createsDocument(general) && NativeTaskTools.createsDocument(written) && !NativeTaskTools.createsDocument(here),
                    "Only a start whose work is writing a document counts as creating one")
        let harness = try CompanionAskedWorkFixture.harness { user, messages, _ in
            if let claim = claimed(messages) { return claim }
            if Talk.answered(messages) { return Talk.say(onIt) }
            if user == porch { return Talk.hand([Talk.general(porch)]) }
            return Talk.say(noted)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        harness.store.prepareRuleRecords()
        _ = try plant(harness)
        let reply = try await CompanionAskedWorkFixture.send(harness, porch, typed: true)
        let start = reply.toolActivities.first { $0.toolID == NativeTaskTools.toolID }
        try require(start?.confirmationRequired == false && harness.store.turnConfirmations.isEmpty,
                    "With an ask before creating documents rule standing, a general start shows no card")
        try require(try references(harness).count == 1 && (start?.result ?? "").contains("\"started\":true"),
                    "With an ask before creating documents rule standing, a general start starts")
        try require(spoken(harness.store).count == 1, "The rule still stands after a general start")
    }

    nonisolated static let placeReply = #"{"kind": "promise", "asked_for_in": "reply"}"#
    nonisolated static let placeDocument = #"{"kind": "promise", "asked_for_in": "document"}"#
    nonisolated static let placeAbsent = #"{"kind": "promise"}"#
    nonisolated static let placeNull = #"{"kind": "promise", "asked_for_in": null}"#
    nonisolated static let placeUnknown = #"{"kind": "promise", "asked_for_in": "chat"}"#

    nonisolated static func appStart(_ place: String) -> String {
        #"{"asked_for_in":""# + place + #"","objective":""# + asked + #"","worker_type":"general"}"#
    }

    static func placeRead(_ require: Require) throws {
        let C = NativeCompanionClaim.self
        try require(C.judgePrompt.hasSuffix("trash\"}.\n" + C.placeLine) && C.placeKey == "asked_for_in",
                    "The judge is told about the place after every earlier line")
        try require(C.parse(placeReply) == Judged(kind: .promise, place: .reply), "In the reply is read")
        try require(C.parse(placeDocument) == Judged(kind: .promise, place: .document), "As a document is read")
        for text in [placeAbsent, placeNull, placeUnknown, #"{"kind": "promise", "asked_for_in": 3}"#] {
            try require(C.parse(text) == Judged(kind: .promise), "No usable place leaves the promise as it was: \(text)")
        }
        try require(C.parse(#"{"kind": "outcome", "asked_for_in": "reply"}"#) == Judged(kind: .outcome)
                    && C.parse(#"{"kind": "change", "rule": "trash", "asked_for_in": "reply"}"#) == Judged(kind: .change, rule: .trash),
                    "A place on any other answer is ignored")
        try require(C.parse(#"{"kind": "promise", "where": "reply"}"#) == nil, "Any other extra field still makes the answer unreadable")
    }

    static func promisedPlace(_ require: Require) async throws {
        for (judged, place) in [(placeReply, NativeTaskTools.inReply), (placeDocument, NativeTaskTools.asDocument),
                                (placeAbsent, NativeTaskTools.asDocument), (placeNull, NativeTaskTools.asDocument),
                                (placeUnknown, NativeTaskTools.asDocument)] {
            let harness = try CompanionPromiseCarryOnFixture.scripted { _, messages, _ in
                if CompanionPromiseCarryOnFixture.judged(messages) {
                    if let claim = claimed(messages) { return claim }
                    let said = messages.last?.content ?? ""
                    let promised = [promise, again].contains { said.hasSuffix("The reply:\n<<<\n" + $0 + "\n>>>") }
                    return Talk.say(promised ? judged : CompanionPromiseCarryOnFixture.finishedReply)
                }
                if let claim = claimed(messages) { return claim }
                if Talk.answered(messages) { return Talk.say(onIt) }
                return Talk.say(CompanionPromiseCarryOnFixture.carried(messages) ? again : promise)
            }
            defer { harness.store.conversationTurnLoop?.cancel() }
            let reply = try await CompanionAskedWorkFixture.send(harness, asked, typed: true)
            let starts = reply.toolActivities.filter { $0.toolID == NativeTaskTools.toolID }
            let saved = try references(harness)
            try require(starts.count == 1 && starts[0].id.hasPrefix("app-start-") && starts[0].request == appStart(place),
                        "With \(judged) the app's own start goes to \(place == NativeTaskTools.inReply ? "the reply" : "the same place as before"): \(starts.count)")
            let inReply = place == NativeTaskTools.inReply
            try require(saved.count == 1 && saved[0].request.dot?.inReply == inReply,
                        inReply ? "Asked for in the reply, the app's start writes in the reply and makes no document"
                            : "Otherwise the app's start is the same as before: \(judged)")
            let documentStarts = starts.filter { activity in
                guard let data = activity.request.data(using: .utf8), let arguments = try? NativeJSONValue.piRead(data).piObject else { return false }
                return NativeTaskTools.createsDocument(arguments) || arguments["worker_type"] == .string("document")
            }
            try require(documentStarts.isEmpty, "No document start is made: \(judged)")
        }
    }

    static func cardShowsNoArgumentNames(_ require: Require) throws {
        let request = NativeToolConfirmationRequest(activity: NativeToolActivity(
            id: "c1", toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: "Start work", round: 1,
            request: #"{"asked_for_in":"document","objective":"A short guide to saving seeds","title":"Seed saving","worker_type":"document"}"#,
            result: nil, state: .pending, confirmationRequired: true))
        let shown = NativeToolConfirmationBar.literal(for: request) ?? ""
        try require(shown == "A short guide to saving seeds", "The card for a start shows what was asked for and no argument names: \(shown)")
        let full = NativeToolConfirmationRequest(activity: NativeToolActivity(
            id: "c2", toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: "Start work", round: 1,
            request: #"{"asked_for_in":"document","deliverables":["Only cover tomatoes","Include my drying notes"],"length":"one page","objective":"A guide to saving seeds","title":"Seed saving","worker_type":"document"}"#,
            result: nil, state: .pending, confirmationRequired: true))
        let whole = NativeToolConfirmationBar.literal(for: full) ?? ""
        try require(whole == "A guide to saving seeds\nLength: one page\nOnly cover tomatoes\nInclude my drying notes",
                    "The card keeps the length and each requirement he gave, still with no argument names: \(whole)")
    }

    static func placeKeptAcrossCarryOn(_ require: Require) async throws {
        let harness = try CompanionPromiseCarryOnFixture.scripted { _, messages, _ in
            if CompanionPromiseCarryOnFixture.judged(messages) {
                if let claim = claimed(messages) { return claim }
                let said = messages.last?.content ?? ""
                if said.hasSuffix("The reply:\n<<<\n" + promise + "\n>>>") { return Talk.say(placeReply) }
                if said.hasSuffix("The reply:\n<<<\n" + again + "\n>>>") { return Talk.say(#"{"kind": "work"}"#) }
                return Talk.say(CompanionPromiseCarryOnFixture.finishedReply)
            }
            if let claim = claimed(messages) { return claim }
            if Talk.answered(messages) { return Talk.say(onIt) }
            return Talk.say(CompanionPromiseCarryOnFixture.carried(messages) ? again : promise)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let reply = try await CompanionAskedWorkFixture.send(harness, asked, typed: true)
        let starts = reply.toolActivities.filter { $0.toolID == NativeTaskTools.toolID }
        let saved = try references(harness)
        try require(starts.count == 1 && starts[0].request == appStart(NativeTaskTools.inReply),
                    "A place read from the first answer is kept when the next answer gives none: \(starts.map(\.request))")
        try require(saved.count == 1 && saved[0].request.dot?.inReply == true, "The app's start still writes in the reply and makes no document")
    }

    static func ordinaryChatAsks(_ require: Require) async throws {
        let harness = try harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        _ = try plant(harness)
        harness.store.newConversation()
        guard let focused = harness.store.selectedID, focused != harness.threadID else { throw fail("An ordinary chat opens") }
        let (declineReply, declineRequest) = try await cardUp(harness, asked, in: focused)
        try twoChoices(require, declineRequest, "An ordinary chat")
        harness.store.resolveTurnConfirmation(declineReply, approved: false, requestID: declineRequest.id)
        try await settled(harness)
        try require(try references(harness).isEmpty, "Decline starts nothing in an ordinary chat")
        let (allowReply, allowRequest) = try await cardUp(harness, asked, in: focused)
        try twoChoices(require, allowRequest, "An ordinary chat again")
        harness.store.resolveTurnConfirmation(allowReply, approved: true, requestID: allowRequest.id)
        try await settled(harness)
        let saved = try references(harness)
        try require(saved.count == 1 && saved.first?.origin.conversationID == focused, "Allow starts one document in the ordinary chat")
    }

    static func ruleAndRequestTogether(_ require: Require) async throws {
        let harness = try harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        capture(harness)
        let (reply, request) = try await cardUp(harness, both, in: harness.threadID)
        try require(spoken(harness.store).count == 1, "The rule in the message is saved")
        try twoChoices(require, request, "The rule and the request in one message")
        try require(try references(harness).isEmpty, "Nothing starts before the answer")
        harness.store.resolveTurnConfirmation(reply, approved: false, requestID: request.id)
        try await settled(harness)
        try require(try references(harness).isEmpty, "Decline starts nothing")
    }

    static func settingsAskFirst(_ require: Require) async throws {
        let harness = try harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        var rules = NativeRules.defaults
        rules.set(.ask, for: .documents)
        harness.store.updateNativeRules(rules)
        let (reply, request) = try await cardUp(harness, asked, in: harness.threadID)
        guard let subject = request.subject else { throw fail("The card names the kind") }
        let ordinary = NativeCardChoices.offered(subject, place: .chat(conversationID: harness.threadID))
        try require(subject.action == .documents && !subject.spokenAsk && request.choices == ordinary
                    && request.choices.map(\.kind).contains(.allowAlways) && request.choices.count > 2,
                    "With Ask first in Settings the card offers the ordinary choices for a kind: \(request.choices.map(\.title))")
        try require(NativeToolConfirmationBar.sentence(for: request, actor: "Sam") == expectedSentence(request), "The card asks in the start's own words")
        try require(try references(harness).isEmpty, "Nothing starts while the card is up")
        harness.store.resolveTurnConfirmation(reply, approved: false, requestID: request.id)
        try await settled(harness)
        try require(try references(harness).isEmpty, "Decline starts nothing")
    }

    static func settingsNotAllowed(_ require: Require) async throws {
        let harness = try harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        var rules = NativeRules.defaults
        rules.set(.handOff, for: .documents)
        harness.store.updateNativeRules(rules)
        let reply = try await CompanionAskedWorkFixture.send(harness, asked, typed: true)
        let start = reply.toolActivities.first { $0.toolID == NativeTaskTools.toolID }
        try require(start?.state == .failed && start?.confirmationRequired == false && harness.store.turnConfirmations.isEmpty,
                    "With Not allowed the start is refused without a card")
        try require(start?.why?.action == .documents && start?.why?.handsOff == true, "The refusal names the kind")
        try require(try references(harness).isEmpty, "Nothing is started")
    }

    static func dontStartAnything(_ require: Require) async throws {
        for listed in [true, false] {
            let lists = CompanionTalkBox(0)
            let checks = CompanionTalkBox(0)
            let harness = try CompanionAskedWorkFixture.harness { user, messages, _ in
                if let claim = claimed(messages) { return claim }
                if Talk.answered(messages) { return Talk.say(onIt) }
                return Talk.hand([Talk.general(user)])
            }
            defer { harness.store.conversationTurnLoop?.cancel() }
            let refused = listed ? ["start anything"] : []
            harness.store.requestAuthorization = { messages in
                if NativeRequestAuthorizer.asksRestrictions(messages) {
                    lists.value += 1
                    return NativeRequestAuthorizer.refusalsReply(refused)
                }
                if NativeRequestAuthorizer.asksRefusalCheck(messages) {
                    checks.value += 1
                    return NativeRequestAuthorizer.refusalCheckReply(.ruledOut)
                }
                return NativeAuthorizationScript.yes
            }
            let reply = try await CompanionAskedWorkFixture.send(harness, dontStart, typed: true)
            let start = reply.toolActivities.first { $0.toolID == NativeTaskTools.toolID }
            let saved = try references(harness)
            if listed {
                try require(saved.isEmpty && start?.state == .failed && (start?.result ?? "").contains(NativeRefusalList.ruledOutSentence),
                            "A message that rules out starting anything starts no work: \(start?.result ?? "none")")
                try require(checks.value == 1 && lists.value == 1, "The start is put to the check once: \(lists.value) \(checks.value)")
            } else {
                try require(saved.count == 1 && (start?.result ?? "").contains("\"started\":true"), "With nothing ruled out the work starts")
                try require(lists.value == 1 && checks.value == 0, "With nothing ruled out no extra question is asked: \(lists.value) \(checks.value)")
            }
        }
    }
}
