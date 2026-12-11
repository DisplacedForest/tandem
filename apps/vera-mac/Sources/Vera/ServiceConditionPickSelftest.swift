import Foundation
import GRDB

final class ServiceConditionTransport: NativeChatTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var arguments: String
    private let toolID: String

    init(toolID: String, arguments: String) {
        self.toolID = toolID
        self.arguments = arguments
    }

    var next: String {
        get { lock.withLock { arguments } }
        set { lock.withLock { arguments = newValue } }
    }

    func discoverModels() async throws -> [String] { ["local-model"] }

    func stream(messages: [NativeChatMessage], model: String, tools offered: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if NativeRequestAuthorizer.asksClaim(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.plainClaim(messages)) }
        if NativeRequestAuthorizer.asksRestrictions(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.noRestrictions) }
        let snapshot: NativeChatStreamSnapshot = lock.withLock {
            calls += 1
            guard messages.last?.role == "user" else { return NativeChatStreamSnapshot(content: "Done.", toolCalls: [], finishReason: "stop") }
            return NativeChatStreamSnapshot(content: "", toolCalls: [NativeChatToolCall(id: "condition-call-\(calls)", name: toolID, arguments: arguments)],
                                            finishReason: "tool_calls")
        }
        return AsyncThrowingStream { continuation in
            continuation.yield(snapshot)
            continuation.finish()
        }
    }
}

final class ServiceConditionSaves: @unchecked Sendable {
    private let lock = NSLock()
    private var held: [NativeRuleRecord] = []
    private var states: [NativeEffectState?] = []
    var all: [NativeRuleRecord] { lock.withLock { held } }
    var ledgerStates: [NativeEffectState?] { lock.withLock { states } }
    func add(_ records: [NativeRuleRecord], state: NativeEffectState?) {
        lock.withLock {
            held += records
            states.append(state)
        }
    }
}

@MainActor
enum ServiceConditionPickSelftest {
    static let require = NativeTaskFixture.require
    static let service = NativeServiceTool(tool: "post_update", service: "Synthetic tracker", detail: "Synthetic post_update")
    static let place = NativeCardPlace.chat(conversationID: "fixture-chat")
    static let work = NativeCardPlace.task(taskID: "t", conversationID: "c", scheduleID: nil)
    static let three: [String: NativeJSONValue] = ["name": .string("Porch light"), "area": .string("Porch"), "domain": .string("light")]
    static let when = "Always allow when\u{2026}"
    static let everywhere = "Always allow \u{201C}Post update\u{201D} everywhere"
    static let schema: NativeJSONValue = .object([
        "type": .string("object"),
        "properties": .object(["name": .object(["type": .string("string")]), "domain": .object([:]), "area": .object(["type": .string("string")])]),
        "additionalProperties": .bool(false),
    ])

    static func run() async throws {
        try offered()
        try misleading()
        try ordinary()
        try condition()
        try picker()
        try matching()
        try statements()
        try await unspoken()
        try valueTypes()
        try order()
        try await scheduled()
        try movable()
        try talk()
        try await chatStore()
        try await handedOff()
        try await misleadingChat()
        try await misleadingHandedOff()
        try storedPicker()
        try await olderPickedMisleading()
        try await olderWaitingCard()
        try await savedName()
        print("  service condition pick OK (offered only for a call with showable arguments, one pure check, picker keeps one ticked, saved conditions match only their call, a never wins, stricter settings treat it like a whole tool allow, chat and handed-off saves after admission, names the tool)")
    }

    static func subject(_ arguments: [String: NativeJSONValue], tool: NativeServiceTool = service, alwaysAsks: Bool = false,
                        binding: String = ServiceRulesSelftest.binding, toolID: String = ServiceRulesSelftest.toolA) -> NativeCardSubject {
        NativeCardSubject(action: .serviceChanges, toolID: toolID, toolTitle: "Synthetic tracker: post_update",
                          targets: NativeRuleTarget.serviceSubject(tag: binding, arguments: arguments), alwaysAsks: alwaysAsks, service: tool)
    }

    static func saved(_ arguments: [String: NativeJSONValue], free: [String], now: Date = ServiceRulesSelftest.start,
                      binding: String = ServiceRulesSelftest.binding, toolID: String = ServiceRulesSelftest.toolA) throws -> NativeRuleRecord {
        let made = NativeCardChoices.records(.allowWhen, subject: subject(arguments, binding: binding, toolID: toolID), place: place,
                                             originMessageID: nil, now: now, free: free)
        guard made.count == 1 else { throw NativeTaskFixture.Failure.assertion("The picked conditions save one record: \(made)") }
        return made[0]
    }

    static func tool() -> NativeMCPDiscoveredTool {
        NativeMCPDiscoveredTool(name: "post_update", description: "Synthetic post_update", inputSchema: schema,
                                hints: NativeMCPToolHints(readOnly: false, destructive: nil, idempotent: nil, openWorld: nil))
    }

    static func offered() throws {
        for at in [place, work] {
            for arguments in [["name": NativeJSONValue.string("Porch light")], three] {
                let kinds = NativeCardChoices.offered(subject(arguments), place: at).map(\.kind)
                try require(kinds == [.decline, .never, .allowWhen, .allowAlways, .allowOnce], "A service change with arguments offers allow when before everywhere: \(kinds)")
            }
            try require(NativeCardChoices.offered(subject([:]), place: at).map(\.kind) == [.decline, .never, .allowAlways, .allowOnce],
                        "A call with no arguments doesn't offer allow when")
            try require(NativeCardChoices.offered(subject(three, alwaysAsks: true), place: at).map(\.kind) == [.decline, .never, .allowOnce],
                        "A tool that always asks offers no allow when")
        }
        let inexact = NativeCardChoices.offered(subject(["count": .number(9_007_199_254_740_992), "name": .string("a")]), place: place).map(\.kind)
        try require(!inexact.contains(.allowWhen) && inexact.contains(.allowAlways), "A number past exact range doesn't offer allow when: \(inexact)")
        let wordy = Dictionary(uniqueKeysWithValues: (1...6).map { ("field_\($0)", NativeJSONValue.string(String(repeating: "x", count: 120))) })
        let long = NativeCardChoices.offered(subject(wordy), place: place).map(\.kind)
        try require(!long.contains(.allowWhen) && long.contains(.allowAlways), "Values too long to show in one sentence don't offer allow when: \(long)")
        let other = NativeCardSubject(action: .otherChanges, toolID: "notes", toolTitle: "Update a note")
        try require(!NativeCardChoices.offered(other, place: place).contains { $0.kind == .allowWhen }, "Another kind of action doesn't offer allow when")
        try require(!NativeCardChoices.offered(ServiceAllowSelftest.subject(), place: place).contains { $0.kind == .allowWhen },
                    "A service card with no call to read doesn't offer allow when")

        var request = NativeToolConfirmationRequest(activity: NativeToolActivity(id: "a", toolID: ServiceRulesSelftest.toolA, name: "post_update", title: "x", round: 1,
                                                                                 request: "{}", result: nil, state: .pending, confirmationRequired: true))
        request.subject = subject(three)
        request.choices = NativeCardChoices.offered(subject(three), place: place)
        let shown = CardAnswers.chat(request)
        try require(shown.allowMenu.map(\.title) == [when, everywhere], "The chat allow menu shows when above everywhere: \(shown.allowMenu)")
        guard case .pick(let id, let picking) = shown.route(NativeCardChoiceKind.allowWhen.rawValue) else {
            throw NativeTaskFixture.Failure.assertion("Allow when opens the picker")
        }
        try require(id == "allow_when" && picking.lines.count == 3 && shown.route("allow_always") == .confirm("allow_always", .tool(service)),
                    "Allow when opens the picker and everywhere keeps its confirm")
        try require(shown.withoutPicks().allowMenu.map(\.title) == [everywhere], "A card that can't take a pick hides the item")

        let wires = NativeCardChoices.offered(subject(three), place: work).map { NativeCardChoices.wire($0, subject: subject(three)) }
        try require(wires == ["decline", "never", "allow_when", NativeCardChoices.serviceAlways, "approve"], "Handed-off work offers allow_when: \(wires)")
        try require(NativeCardChoices.kind(wire: "allow_when") == .allowWhen && NativeCardChoices.wireTitle("allow_when") == when
                    && NativeTaskCardPresentation.choiceTitle("allow_when") == when, "The wire reads back and keeps its title")
        let json = NativeEffectProposal.canonicalArguments(.object(three))
        let task = CardAnswers.task(choices: wires, covers: NativeCardChoices.scope(subject(three)), neverTitle: "Never", service: service, arguments: json)
        try require(task.allowMenu.map(\.title) == [when, everywhere] && task.picks["allow_when"]?.lines.count == 3, "The handed-off menu holds the same two items: \(task.allowMenu)")
        let older = CardAnswers.task(choices: wires, covers: nil, neverTitle: "Never", service: service)
        try require(older.allowMenu.map(\.title) == [everywhere] && older.picks.isEmpty, "A card without the call's arguments offers no picker")
        try require(NativeCardChoices.confirmation(.allowWhen, subject: subject(three)) == nil && !NativeCardChoices.writesSetting(.allowWhen, subject: subject(three))
                    && NativeCardChoices.setting(.allowWhen, subject: subject(three)) == nil, "The picker is its own confirmation and writes no setting")
        try require(NativeCardChoiceKind.allowWhen.approves && NativeCardChoiceKind.allowWhen.saves, "Allow when approves and saves")
    }

    static func condition() throws {
        let made = subject(three)
        guard let one = NativeCardChoices.condition(made, free: ["name"]), let rule = NativeServiceConditions.rule(one.value) else {
            throw NativeTaskFixture.Failure.assertion("Freeing one name makes a rule")
        }
        try require(rule.pinned == ["area": .string("Porch"), "domain": .string("light")] && rule.free == ["name"] && rule.binding == ServiceRulesSelftest.binding,
                    "The pinned values come from the call: \(rule)")
        try require(NativeCardChoices.condition(made, free: []) != nil && NativeCardChoices.condition(made, free: ["name", "area"]) != nil,
                    "Pinning everything or freeing two of three is valid")
        try require(NativeCardChoices.condition(made, free: ["colour"]) == nil, "A name not in the call is refused")
        try require(NativeCardChoices.condition(made, free: ["name", "name"]) == nil, "A repeated name is refused")
        try require(NativeCardChoices.condition(made, free: ["name", "area", "domain"]) == nil, "Freeing everything is refused")
        try require(NativeCardChoices.condition(subject(["name": .string("Porch light")]), free: ["name"]) == nil, "A single argument can't be freed")
        try require(NativeCardChoices.condition(ServiceAllowSelftest.subject(), free: []) == nil, "A subject without a call has nothing to pin")
        let records = NativeCardChoices.records(.allowWhen, subject: made, place: place, originMessageID: nil, free: ["name"])
        try require(records.count == 1 && records[0].target == one && records[0].scope == .everywhere && records[0].effect == .allow
                    && records[0].action == .serviceChanges && records[0].toolID == ServiceRulesSelftest.toolA && records[0].origin == .confirmCard
                    && records[0].statement == "Always allow: post_update in Synthetic tracker when Area is Porch, Domain is light, with any Name", "Allow when saves one conditions record: \(records)")
        try require(NativeCardChoices.records(.allowWhen, subject: made, place: place, originMessageID: nil).isEmpty
                    && NativeCardChoices.records(.allowWhen, subject: made, place: place, originMessageID: nil, free: ["colour"]).isEmpty
                    && NativeCardChoices.records(.allowWhen, subject: subject(three, alwaysAsks: true), place: place, originMessageID: nil, free: ["name"]).isEmpty,
                    "Without valid names, or where it isn't offered, nothing saves")
        try require(RuleRows.conditions(one) == " when Area is Porch, Domain is light, with any Name", "The row reads the saved conditions: \(RuleRows.conditions(one))")
    }

    static func picker() throws {
        guard var picked = ServiceConditionPicker(service: service, arguments: three) else { throw NativeTaskFixture.Failure.assertion("The picker opens") }
        try require(picked.heading == "Always allow \u{201C}Post update\u{201D} in Synthetic tracker when", "The heading names the tool: \(picked.heading)")
        try require(picked.lines.map(\.key) == ["area", "domain", "name"] && picked.lines.allSatisfy(\.ticked) && picked.free.isEmpty,
                    "Every line starts ticked: \(picked.lines)")
        try require(picked.lines.map(\.text) == ["Area is Porch", "Domain is light", "Name is Porch light"], "Lines read plainly: \(picked.lines.map(\.text))")
        picked.toggle("name")
        try require(picked.free == ["name"] && picked.lines[2].text == "Any Name", "Unticking makes the argument free")
        picked.toggle("area")
        try require(picked.locked("domain") && !picked.locked("area"), "The last ticked line is locked")
        picked.toggle("domain")
        try require(picked.free == ["area", "name"] && picked.lines[1].ticked, "The last ticked line can't be unticked")
        picked.toggle("name")
        try require(picked.free == ["area"], "A free line can be ticked again")
        guard var single = ServiceConditionPicker(service: service, arguments: ["name": .string("Porch light")]) else {
            throw NativeTaskFixture.Failure.assertion("The one line picker opens")
        }
        single.toggle("name")
        try require(single.lines.count == 1 && single.lines[0].ticked && single.free.isEmpty && single.locked("name"), "A call with one argument shows one ticked line that stays ticked")
        try require(ServiceConditionPicker(service: service, arguments: [:]) == nil, "No arguments, no picker")
    }

    static func statements() throws {
        let words = "post_update in Synthetic tracker"
        let rule = try saved(["domain": .string("light"), "name": .string("Porch light")], free: ["name"])
        let said = "Always allow: \(words) when Domain is light, with any Name"
        try require(rule.statement == said, "The saved statement names the conditions: \(rule.statement)")
        let lines = NativeRulePrompt.statements([rule], context: NativeRuleContext(conversationID: "fixture-chat"), now: ServiceRulesSelftest.start.addingTimeInterval(10))
        try require(lines.isEmpty && rule.onlySkipsAsking, "A conditional allow adds no line to the model's rules: \(lines)")

        let expected = "Always allow \u{201C}Post update\u{201D} when Domain is light, with any Name"
        let places = RulePlaces()
        let unnamed = RuleRows.serviceToolSentence(rule, places: places)
        try require(unnamed == expected && unnamed.components(separatedBy: " when ").count == 2 && unnamed.components(separatedBy: "Post update").count == 2,
                    "With no saved tool name the row names the tool once and the conditions once: \(unnamed)")
        let settings = RuleRows.sentence(rule, services: ["Synthetic tracker"])
        try require(settings == "Always allow \u{201C}Post update\u{201D} in Synthetic tracker when Domain is light, with any Name",
                    "The Settings row names the tool and service once and the conditions once: \(settings)")
        var named = rule
        named.serviceToolName = "Post update"
        try require(RuleRows.serviceToolSentence(named, places: places) == expected, "With a saved tool name the sentence is unchanged")
        try require(RuleRows.toolName(rule) == words, "The saved tool words come back without the conditions: \(RuleRows.toolName(rule))")

        let back = try saved(["area": .string("Room in back"), "domain": .string("light"), "name": .string("Porch light")], free: ["name"])
        let backRow = RuleRows.serviceToolSentence(back, places: RulePlaces())
        try require(RuleRows.toolName(back) == words && backRow == "Always allow \u{201C}Post update\u{201D} when Area is Room in back, Domain is light, with any Name",
                    "A value holding in or when still leaves the right tool name: \(backRow)")
        let whenValue = try saved(["area": .string("Porch when dark"), "name": .string("Porch light")], free: ["name"])
        try require(RuleRows.toolName(whenValue) == words, "A value holding when still leaves the right tool name: \(RuleRows.toolName(whenValue))")

        let repository = try LocalChatRepository(inMemory: true)
        ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository).prepareRuleRecords()
        let ruleStore = NativeRuleRecordStore(database: repository.database)
        for blank in ["", "   "] {
            let made = try saved(["domain": .string("light"), "note": .string(blank), "name": .string("Porch light")], free: ["name"])
            let added = try ruleStore.add(made)
            guard let read = try ruleStore.all().first(where: { $0.id == added.id }) else { throw NativeTaskFixture.Failure.assertion("The blank-value rule reads back") }
            let sentence = RuleRows.serviceToolSentence(read, places: RulePlaces())
            try require(read.statement.hasSuffix("when Domain is light, Note is empty, with any Name") && RuleRows.toolName(read) == words
                        && sentence.components(separatedBy: "when").count == 2,
                        "A blank pinned value reads as empty after a save: \(read.statement) | \(RuleRows.toolName(read)) | \(sentence)")
        }

        let long = Dictionary(uniqueKeysWithValues: (1...3).map { ("field_\($0)", NativeJSONValue.string(String(repeating: "x", count: 80))) })
        let longCall = subject(long)
        guard let call = NativeCardChoices.call(longCall),
              let pinnedAll = NativeCardChoices.condition(binding: call.binding, arguments: call.arguments, free: []) else {
            throw NativeTaskFixture.Failure.assertion("The long call makes a rule")
        }
        try require(CardAnswers.shown(RuleRows.conditions(pinnedAll)) != nil
                    && ("Always allow: \(words)" + RuleRows.conditions(pinnedAll)).count > NativeRuleRecord.maximumStatementCharacters,
                    "The fixture fits on the card but not in a saved statement")
        try require(NativeCardChoices.condition(longCall, free: []) == nil && !NativeCardChoices.offered(longCall, place: place).contains { $0.kind == .allowWhen },
                    "A call whose statement can't be saved doesn't offer allow when")

        var found: (NativeCardSubject, String)?
        for length in 1...NativeRuleRecord.maximumStatementCharacters where found == nil {
            let key = String(repeating: "l", count: length)
            let made = subject(["a": .string("b"), key: .string("x")])
            if NativeCardChoices.condition(made, free: []) != nil, NativeCardChoices.condition(made, free: [key]) == nil { found = (made, key) }
        }
        guard let (edge, key) = found else { throw NativeTaskFixture.Failure.assertion("A call that fits only with everything pinned exists") }
        try require(NativeCardChoices.offered(edge, place: place).contains { $0.kind == .allowWhen },
                    "A call that fits with everything pinned is offered")
        try require(NativeCardChoices.records(.allowWhen, subject: edge, place: place, originMessageID: nil, free: [key]).isEmpty,
                    "Freeing an argument whose statement no longer fits saves nothing")
        try require(NativeCardChoices.records(.allowWhen, subject: edge, place: place, originMessageID: nil, free: []).first.map {
            $0.statement.count <= NativeRuleRecord.maximumStatementCharacters } == true, "Everything pinned still saves within the limit")
    }

    static func unspoken() async throws {
        let start = ServiceRulesSelftest.start
        let context = NativeRuleContext(conversationID: "fixture-chat")
        let repository = try LocalChatRepository(inMemory: true)
        ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository).prepareRuleRecords()
        let ruleStore = NativeRuleRecordStore(database: repository.database)
        let added = try ruleStore.add(try saved(["domain": .string("light"), "name": .string("Porch light")], free: ["name"]))
        let never = try ruleStore.add(NativeRuleRecord(scope: .everywhere, action: .serviceChanges, toolID: ServiceRulesSelftest.toolB, effect: .forbid,
                                                       statement: "Never allow: clear_widget in Fixture hub", origin: .confirmCard, createdAt: start.addingTimeInterval(1)))
        let other = try ruleStore.add(NativeRuleRecord(scope: .everywhere, action: .commands, toolID: NativeCommandTools.toolID,
                                                       target: NativeRuleTarget.make(.commandPrefix, "make pdf"), effect: .allow,
                                                       statement: "Always allow commands that start with make pdf", origin: .confirmCard, createdAt: start.addingTimeInterval(2)))
        let read = try ruleStore.all()
        guard let picked = read.first(where: { $0.id == added.id }) else { throw NativeTaskFixture.Failure.assertion("The conditional allow reads back") }
        let lines = NativeRulePrompt.statements(read, context: context, now: start.addingTimeInterval(10))
        try require(lines == [never.statement, other.statement], "The model's rules hold the never and the other rule, not the conditional allow: \(lines)")
        let alone = NativeRulePrompt.section(NativeRulePrompt.statements([picked], context: context, now: start.addingTimeInterval(10)))
        try require(alone == nil && NativeRulePrompt.section(NativeRulePrompt.statements([], context: context, now: start.addingTimeInterval(10))) == nil,
                    "With only the conditional allow saved, the rules section is left out as with nothing saved")

        let light: [String: NativeJSONValue] = ["domain": .string("light"), "name": .string("Hall lamp")]
        let fan: [String: NativeJSONValue] = ["domain": .string("fan"), "name": .string("Porch light")]
        try require(ServiceRulesSelftest.decided([picked], arguments: light) == .act(.grant) && ServiceRulesSelftest.decided([picked], arguments: fan) == .ask,
                    "The same saved record still lets the gate allow a matching call and ask for another")
        try require(RuleRows.serviceToolSentence(picked, places: RulePlaces()) == "Always allow \u{201C}Post update\u{201D} when Domain is light, with any Name",
                    "The row still shows the conditions")
        guard let why = ServiceRulesSelftest.resolver([picked], subjects: ServiceRulesSelftest.subject(fan)).explain(for: .serviceChanges) else {
            throw NativeTaskFixture.Failure.assertion("The call outside the conditions has a reason")
        }
        let refusal = RefusalCopy.line(why, places: RulePlaces()).plain(name: nil)
        try require(refusal.contains("when Domain is light, with any Name"), "The wording for a call outside the rule still shows the conditions: \(refusal)")

        let fresh = try saved(["domain": .string("light"), "name": .string("Porch light")], free: ["name"], now: Date().addingTimeInterval(-60))
        let source = NativeRuleSource()
        source.setRecords([fresh])
        try require(try NativeRulePrompt.section(source, conversationID: "fixture-chat") == nil, "A rule source holding only the conditional allow gives no rules section")

        func chatSystem(_ records: [NativeRuleRecord]) async throws -> String {
            let config = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
            let transport = ScriptedNativeToolTransport(rounds: [[NativeChatStreamSnapshot(content: "Done.", toolCalls: [], finishReason: "stop")]])
            let store = ChatStore(nativeConfig: config, nativeTransport: transport, repository: try LocalChatRepository(inMemory: true), artifactPersistenceEnabled: false)
            await store.connect()
            for record in records { guard store.addRuleRecord(record) != nil else { throw NativeTaskFixture.Failure.assertion("The rule saves") } }
            store.newConversation()
            guard store.sendText("Hello there") else { throw NativeTaskFixture.Failure.assertion("The message sends") }
            for _ in 0..<1000 where transport.histories.isEmpty || store.turnsUnsettled { try await Task.sleep(nanoseconds: 10_000_000) }
            guard let system = transport.histories.first?.first(where: { $0.role == "system" })?.content else {
                throw NativeTaskFixture.Failure.assertion("The chat request carries a system prompt")
            }
            return system.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.hasPrefix("Current date and time:") }.joined(separator: "\n")
        }
        let chatWithout = try await chatSystem([])
        let chatWith = try await chatSystem([fresh])
        try require(chatWith == chatWithout, "The chat request's full system text is the same with and without the conditional allow")

        func workSystem(_ records: [NativeRuleRecord]) async throws -> String {
            var harness = try NativeCompanionHarness(rules: [.serviceChanges: .ask]) { _ in NativeCompanionScriptedModel.text("Finished.") }
            if !records.isEmpty { try harness.saveRecords(records) }
            _ = try harness.create("Check the porch")
            _ = try await harness.runUntilSettled()
            guard let system = harness.model.allRequests.first?.first(where: { $0.role == "system" })?.content else {
                throw NativeTaskFixture.Failure.assertion("The handed-off request carries a system prompt")
            }
            return system
        }
        let workWithout = try await workSystem([])
        let workWith = try await workSystem([try saved(["domain": .string("light"), "name": .string("Porch light")], free: ["name"], now: start.addingTimeInterval(-60))])
        try require(workWith == workWithout, "The handed-off request's full system text is the same with and without the conditional allow")
    }

    static func matching() throws {
        let rule = try saved(["domain": .string("light"), "name": .string("Porch light")], free: ["name"])
        func runs(_ arguments: [String: NativeJSONValue]) -> Bool { ServiceRulesSelftest.decided([rule], arguments: arguments) == .act(.grant) }
        try require(runs(["domain": .string("light"), "name": .string("Hall lamp")]) && runs(["domain": .string("light"), "name": .string("Porch light")]),
                    "Domain light with any name is allowed")
        try require(!runs(["domain": .string("lock"), "name": .string("Porch light")]), "Domain lock asks")
        try require(!runs(["name": .string("Porch light")]), "No domain asks")
        try require(!runs(["domain": .array([.string("light"), .string("lock")]), "name": .string("Porch light")]), "A list of domains asks")
        try require(!runs(["domain": .string("light"), "name": .string("Porch light"), "area": .string("Porch")]), "An argument the rule doesn't name asks")
    }

    static func valueTypes() throws {
        func holds(_ pinned: NativeJSONValue, _ other: NativeJSONValue) throws -> (Bool, Bool) {
            let rule = try saved(["value": pinned, "label": .string("x")], free: ["label"])
            let same = ServiceRulesSelftest.decided([rule], arguments: ["value": pinned, "label": .string("y")]) == .act(.grant)
            let differs = ServiceRulesSelftest.decided([rule], arguments: ["value": other, "label": .string("y")]) == .act(.grant)
            return (same, differs)
        }
        let nested: NativeJSONValue = .object(["where": .object(["level": .number(2), "names": .array([.string("a"), .string("b")])])])
        let changed: NativeJSONValue = .object(["where": .object(["level": .number(3), "names": .array([.string("a"), .string("b")])])])
        let cases: [(String, NativeJSONValue, NativeJSONValue)] = [
            ("number", .number(3), .number(4)),
            ("true", .bool(true), .bool(false)),
            ("false", .bool(false), .bool(true)),
            ("nested object", nested, changed),
            ("null", .null, .string("")),
            ("unicode", .string("\u{DC}n\u{EF}c\u{F6}d\u{E9} \u{2713} \u{65E5}\u{672C}"), .string("Unicode \u{2713}")),
            ("composed text", .string("Caf\u{E9}"), .string("Cafe\u{301}")),
            ("case", .string("Porch"), .string("porch")),
        ]
        for (name, pinned, other) in cases {
            let (same, differs) = try holds(pinned, other)
            try require(same && !differs, "A pinned \(name) matches only itself through the picker path")
        }
        let (whole, _) = try holds(.number(3), .number(4))
        let rule = try saved(["value": .number(3), "label": .string("x")], free: ["label"])
        try require(whole && ServiceRulesSelftest.decided([rule], arguments: ["value": .number(3.0), "label": .string("y")]) == .act(.grant),
                    "A whole number matches its decimal form")
    }

    static func order() throws {
        let start = ServiceRulesSelftest.start
        for (first, second) in [(start, start.addingTimeInterval(60)), (start.addingTimeInterval(60), start)] {
            let never = ServiceRulesSelftest.record(.forbid, updated: first)
            let allow = try saved(ServiceRulesSelftest.sample, free: ["label"], now: second)
            try require(ServiceRulesSelftest.decided([never, allow]) == .handOff && ServiceRulesSelftest.decided([allow, never]) == .handOff,
                        "A never on the tool beats the picked allow in either save order")
            try require(ServiceRulesSelftest.decided([allow]) == .act(.grant), "The picked allow alone runs")
        }
        let allow = try saved(ServiceRulesSelftest.sample, free: ["label"])
        let whole = ServiceRulesSelftest.record(.allow)
        for chat in [NativeRuleChoice.ask, .handOff] {
            try require(ServiceRulesSelftest.decided([allow], chat: chat) == ServiceRulesSelftest.decided([whole], chat: chat),
                        "A stricter chat treats the picked allow the same as a saved allow for the whole tool")
            try require(ServiceRulesSelftest.decided([allow], choice: chat) == ServiceRulesSelftest.decided([whole], choice: chat),
                        "A stricter setting for service changes treats the picked allow the same as a saved allow for the whole tool")
        }
        try require(ServiceRulesSelftest.decided([], choice: .handOff) == .handOff && ServiceRulesSelftest.decided([], chat: .handOff) == .handOff,
                    "With nothing saved, service changes set to not allowed stop the change")
    }

    static func scheduled() async throws {
        let (manager, connection, server) = try await ServiceRulesSelftest.service(permissions: NativeMCPStandingPermission())
        let id = server.toolID("set_widget")
        let offered = manager.authority.offeredName(id, scope: IntegrationsText.ownWorkScope)
        var harness = try NativeCompanionHarness(rules: [.serviceChanges: .act]) { messages in
            NativeCompanionScriptedModel.toolResults(messages).isEmpty
                ? NativeCompanionScriptedModel.call(offered, "{\"category\":\"beacon\",\"label\":\"Porch\"}")
                : NativeCompanionScriptedModel.text("Finished.")
        }
        let tools = manager.authority.definitions(scope: IntegrationsText.ownWorkScope)
        let thread = harness.thread
        harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread.current, tools: tools) }
        try harness.saveRecords([try saved(ServiceRulesSelftest.sample, free: ["label"], binding: server.ruleTag, toolID: id)])
        let run = try harness.create("Set the widget", mode: "scheduled", scheduleID: "fixture-schedule")
        let done = try await harness.runUntilSettled()
        try require(done.state == .completed && connection.count("set_widget") == 0 && (try harness.effects(run)).isEmpty,
                    "A scheduled run still changes nothing with a picked allow saved")
    }

    static func movable() throws {
        let picked = try saved(ServiceRulesSelftest.sample, free: ["label"])
        var whole = picked
        whole.target = try ServiceRulesSelftest.tag()
        try require(!ChatStore.movable(picked) && ChatStore.movable(whole), "A picked allow is never moved into Plugins settings")
    }

    static func talk() throws {
        guard let shown = ChatStore.companionTalkChoice("allow_when") else { throw NativeTaskFixture.Failure.assertion("The wire has a title") }
        try require(shown.title == when && shown.buttonOnly, "Allow when can only be chosen with the button")
    }

    static func chatStore() async throws {
        let first = "{\"name\":\"Porch light\",\"domain\":\"light\"}"
        func card(_ arguments: String = first) async throws -> (ChatStore, ServiceConditionTransport, NativeMCPChangesConnection, String, UUID, NativeToolConfirmationRequest, String) {
            let (manager, connection, server) = try await NativeMCPChangesSelftest.connected([tool()], reads: [], acts: ["post_update"])
            let id = server.toolID("post_update")
            let config = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
            let transport = ServiceConditionTransport(toolID: manager.authority.offeredName(id), arguments: arguments)
            let store = ChatStore(nativeConfig: config, nativeTransport: transport, repository: try LocalChatRepository(inMemory: true),
                                  nativeEnabledToolIDs: [id], nativeMCP: manager, artifactPersistenceEnabled: false)
            await store.connect()
            _ = ServiceSettingSelftest.wire(store, manager, server)
            store.newConversation()
            guard store.sendText("Please post the update") else { throw NativeTaskFixture.Failure.assertion("The message sends") }
            for _ in 0..<1000 where store.turnConfirmations.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
            guard let (message, request) = store.turnConfirmations.first.map({ ($0.key, $0.value) }) else { throw NativeTaskFixture.Failure.assertion("The card waits") }
            return (store, transport, connection, id, message, request, server.ruleTag)
        }
        func conditions(_ store: ChatStore) -> [NativeRuleRecord] { store.ruleRecords.filter { $0.target?.kind == .conditions } }
        func settle(_ store: ChatStore) async throws {
            for _ in 0..<1000 where store.turnsUnsettled || !store.turnExecutions.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        }

        let (store, transport, connection, id, message, request, binding) = try await card()
        guard let subject = request.subject else { throw NativeTaskFixture.Failure.assertion("The card has a subject") }
        try require(request.choices.contains { $0.kind == .allowWhen } && CardAnswers.chat(request).picks["allow_when"]?.lines.count == 2,
                    "The chat card offers allow when with the call's two arguments")
        for free in [nil, ["colour"], ["name", "name"], ["name", "domain"]] as [[String]?] {
            store.resolveTurnConfirmation(message, decision: .allowWhen, requestID: request.id, token: store.turnConfirmationTokens[message], free: free)
            try require(store.turnConfirmations[message]?.id == request.id && conditions(store).isEmpty && connection.count("post_update") == 0,
                        "An answer that doesn't fit the call saves nothing and the card waits: \(String(describing: free))")
        }
        store.resolveTurnConfirmation(message, decision: .allowWhen, requestID: request.id, token: store.turnConfirmationTokens[message], free: ["name"])
        try require(store.turnConfirmations[message] == nil, "A fitting answer closes the card")
        if request.digest != nil { try require(conditions(store).isEmpty, "Nothing saves before the change is admitted") }
        try await settle(store)
        let made = conditions(store)
        try require(made.count == 1 && made[0].target == NativeCardChoices.condition(subject, free: ["name"]) && made[0].scope == .everywhere
                    && made[0].toolID == id && made[0].serviceToolName != nil && connection.count("post_update") == 1,
                    "The picked answer saves exactly one conditions record and runs once: \(made)")
        try require(NativeServiceConditions.rule(made[0].target?.value ?? "")?.binding == binding, "The saved conditions carry the service's binding")
        transport.next = "{\"name\":\"Hall lamp\",\"domain\":\"light\"}"
        guard store.sendText("Please post another") else { throw NativeTaskFixture.Failure.assertion("The second message sends") }
        for _ in 0..<1000 where store.turnConfirmations.isEmpty && connection.count("post_update") < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        try require(store.turnConfirmations.isEmpty && connection.count("post_update") == 2, "A call with the same domain and another name runs with no card")
        try await settle(store)
        transport.next = "{\"name\":\"Porch light\",\"domain\":\"lock\"}"
        guard store.sendText("Please post a third") else { throw NativeTaskFixture.Failure.assertion("The third message sends") }
        for _ in 0..<1000 where store.turnConfirmations.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        try require(!store.turnConfirmations.isEmpty && connection.count("post_update") == 2, "A call with another domain asks")

        let (stopped, _, stoppedConnection, _, stopMessage, stopRequest, _) = try await card()
        var notAllowed = NativeRules.defaults
        notAllowed.set(.handOff, for: .serviceChanges)
        stopped.nativeRuleSource.setGlobal(notAllowed)
        stopped.resolveTurnConfirmation(stopMessage, decision: .allowWhen, requestID: stopRequest.id, token: stopped.turnConfirmationTokens[stopMessage], free: ["name"])
        try await settle(stopped)
        try require(conditions(stopped).isEmpty && stoppedConnection.count("post_update") == 0, "While rules stop the change the answer saves nothing")
    }

    static func handedOff() async throws {
        func harness() async throws -> (NativeCompanionHarness, NativeMCPChangesConnection, String, String) {
            let (manager, connection, server) = try await NativeMCPChangesSelftest.connected([tool()], reads: [], acts: ["post_update"])
            let id = server.toolID("post_update")
            let offered = manager.authority.offeredName(id, scope: IntegrationsText.ownWorkScope)
            var harness = try NativeCompanionHarness(rules: [.serviceChanges: .ask]) { messages in
                NativeCompanionScriptedModel.toolResults(messages).isEmpty
                    ? NativeCompanionScriptedModel.call(offered, "{\"name\":\"Porch light\",\"domain\":\"light\"}") : NativeCompanionScriptedModel.text("Finished.")
            }
            let tools = manager.authority.definitions(scope: IntegrationsText.ownWorkScope)
            let thread = harness.thread
            harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread.current, tools: tools) }
            return (harness, connection, id, server.ruleTag)
        }
        let saves = ServiceConditionSaves()
        var (asked, connection, id, binding) = try await harness()
        let ledger = asked.ledger
        let held = ServiceConditionDigest()
        asked.environment.saveRules = { drafts in
            saves.add(drafts, state: held.value.flatMap { try? ledger.record(digest: $0)?.state })
            return true
        }
        _ = try asked.create("Post the update")
        let paused = try await asked.runUntilSettled()
        let decision = try asked.decision(paused)
        held.value = decision["digest"] as? String
        try require(decision["choices"] as? [String] == ["decline", "never", "allow_when", NativeCardChoices.serviceAlways, "approve"],
                    "The handed-off card offers allow when: \(decision)")
        let arguments = decision["arguments"] as? String
        try require(arguments == "{\"domain\":\"light\",\"name\":\"Porch light\"}", "The card carries the call's own arguments: \(String(describing: arguments))")
        let shown = try JSONDecoder().decode(NativeServiceTool.self, from: try JSONSerialization.data(withJSONObject: decision["service"] ?? [:]))
        let value = NativeTaskDecision(id: "d", prompt: "p", choices: decision["choices"] as? [String] ?? [], service: shown, arguments: arguments)
        try require(value.accepts(NativeCardChoices.whenWire(["name"])) && value.accepts(NativeCardChoices.whenWire(["domain"]))
                    && value.accepts(NativeCardChoices.whenWire([])), "A fitting answer is accepted")
        try require(!value.accepts("allow_when") && !value.accepts(NativeCardChoices.whenWire(["colour"])) && !value.accepts("allow_when:[\"name\",\"name\"]")
                    && !value.accepts(NativeCardChoices.whenWire(["domain", "name"])) && !value.accepts("allow_when:{}"),
                    "A bare, unknown, repeated or everything-free answer is refused")
        let before = NativeTaskDecision(id: "d", prompt: "p", choices: decision["choices"] as? [String] ?? [], service: shown)
        try require(!before.accepts(NativeCardChoices.whenWire(["name"])), "A decision without the call's arguments refuses a picked answer")
        try require(NativeCardChoices.whenWire(["name", "area"]) == "allow_when:[\"area\",\"name\"]" && NativeCardChoices.whenFree("allow_when:[]") == [],
                    "The wire is a sorted list")

        try asked.reply(paused, "allow_when", digest: decision["digest"] as? String)
        let bare = try await asked.runUntilSettled()
        try require(bare.state == .needsDecision && connection.count("post_update") == 0 && saves.all.isEmpty, "A bare answer asks again and saves nothing")
        try asked.reply(bare, NativeCardChoices.whenWire(["colour"]), digest: try asked.decision(bare)["digest"] as? String)
        let unknown = try await asked.runUntilSettled()
        try require(unknown.state == .needsDecision && connection.count("post_update") == 0 && saves.all.isEmpty, "An unknown name asks again and saves nothing")
        try asked.reply(unknown, NativeCardChoices.whenWire(["domain", "name"]), digest: try asked.decision(unknown)["digest"] as? String)
        let everything = try await asked.runUntilSettled()
        try require(everything.state == .needsDecision && saves.all.isEmpty, "Freeing every argument asks again and saves nothing")
        try asked.reply(everything, NativeCardChoices.whenWire(["name"]), digest: try asked.decision(everything)["digest"] as? String)
        let done = try await asked.runUntilSettled()
        let expected = NativeCardChoices.condition(binding: binding, arguments: ["name": .string("Porch light"), "domain": .string("light")], free: ["name"])
        try require(done.state == .completed && connection.count("post_update") == 1 && saves.all.count == 1 && saves.all[0].target == expected
                    && saves.all[0].scope == .everywhere && saves.all[0].toolID == id, "The picked answer saves one conditions record and runs once: \(saves.all)")
        try require(saves.ledgerStates.count == 1 && saves.ledgerStates[0] != nil && saves.ledgerStates[0] != .proposed,
                    "The record is saved only after the change is admitted: \(saves.ledgerStates)")

        let late = ServiceConditionSaves()
        var (expiring, lateConnection, _, _) = try await harness()
        expiring.environment.saveRules = { late.add($0, state: nil); return true }
        _ = try expiring.create("Post the update")
        let lateCard = try await expiring.runUntilSettled()
        expiring.clock.advance(NativeEffectProposal.lifetime + 60)
        try expiring.reply(lateCard, NativeCardChoices.whenWire(["name"]), digest: try expiring.decision(lateCard)["digest"] as? String)
        _ = try await expiring.runUntilSettled()
        try require(lateConnection.count("post_update") == 0 && late.all.isEmpty, "An approval that expired saves nothing and runs nothing")

        let earlier = ServiceConditionSaves()
        var (waiting, kept, _, _) = try await harness()
        waiting.environment.saveRules = { earlier.add($0, state: nil); return true }
        let workID = try waiting.create("Post the update")
        let card = try await waiting.runUntilSettled()
        try waiting.reply(card, "allow_here", digest: try waiting.decision(card)["digest"] as? String)
        let finished = try await waiting.runUntilSettled()
        try require(finished.state == .completed && kept.count("post_update") == 1 && earlier.all.map(\.scope) == [.task(workID)],
                    "A card from before keeps its narrow answer")
    }

    static func olderCard(_ store: NativeTaskStore, _ record: NativeTaskRecord) throws -> NativeTaskRecord {
        var checkpoint = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: record.checkpoint)
        guard checkpoint.pending?.kind == "approval", checkpoint.pending?.picks == true else {
            throw NativeTaskFixture.Failure.assertion("The new card remembers it offered allow when")
        }
        checkpoint.pending?.picks = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let saved = try NativeTaskStore.canonical(try encoder.encode(checkpoint))
        guard let raw = record.decision else { throw NativeTaskFixture.Failure.assertion("A decision is waiting") }
        var decision = try NativeTaskStore.object(raw)
        decision["choices"] = (decision["choices"] as? [String] ?? []).filter { $0 != NativeCardChoices.serviceWhen }
        decision.removeValue(forKey: "arguments")
        let shown = try NativeTaskStore.canonical(decision)
        try store.database.write { db in
            try db.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ?, decision = ? WHERE id = ?",
                           arguments: [String(decoding: saved, as: UTF8.self), String(decoding: shown, as: UTF8.self), record.id])
        }
        return try store.get(record.id)
    }

    static func olderWaitingCard() async throws {
        let saves = ServiceConditionSaves()
        let (manager, connection, server) = try await NativeMCPChangesSelftest.connected([tool()], reads: [], acts: ["post_update"])
        let id = server.toolID("post_update")
        let offered = manager.authority.offeredName(id, scope: IntegrationsText.ownWorkScope)
        var harness = try NativeCompanionHarness(rules: [.serviceChanges: .ask]) { messages in
            NativeCompanionScriptedModel.toolResults(messages).isEmpty
                ? NativeCompanionScriptedModel.call(offered, "{\"name\":\"Porch light\",\"domain\":\"light\"}") : NativeCompanionScriptedModel.text("Finished.")
        }
        let tools = manager.authority.definitions(scope: IntegrationsText.ownWorkScope)
        let thread = harness.thread
        harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread.current, tools: tools) }
        harness.environment.saveRules = { saves.add($0, state: nil); return true }
        _ = try harness.create("Post the update")
        let older = try olderCard(harness.store, try await harness.runUntilSettled())
        let shown = try harness.decision(older)
        try require((shown["choices"] as? [String])?.contains("allow_when") == false && shown["arguments"] == nil, "The card looks like one an older build left waiting")
        try harness.reply(older, NativeCardChoices.whenWire(["name"]), digest: shown["digest"] as? String)
        let again = try await harness.runUntilSettled()
        try require(again.state == .needsDecision && saves.all.isEmpty && connection.count("post_update") == 0,
                    "A picked answer to a card that never offered it saves nothing and runs nothing")
        let fresh = try harness.decision(again)
        try require((fresh["choices"] as? [String])?.contains("allow_when") == true && fresh["arguments"] as? String == "{\"domain\":\"light\",\"name\":\"Porch light\"}",
                    "The card asked again offers allow when with the call's arguments")
        try harness.reply(again, NativeCardChoices.whenWire(["name"]), digest: fresh["digest"] as? String)
        let done = try await harness.runUntilSettled()
        try require(done.state == .completed && saves.all.count == 1 && saves.all[0].target?.kind == .conditions && connection.count("post_update") == 1,
                    "The same answer to the new card saves one conditions record and runs once")
    }

    static func savedName() async throws {
        let (manager, _, server) = try await NativeMCPChangesSelftest.connected([tool()], reads: [], acts: ["post_update"])
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, nativeMCP: manager)
        store.prepareRuleRecords()
        let relay = NativeCompanionWorkerRelay()
        relay.attach(store)
        let environment = relay.environment(database: repository.database)
        let record = try saved(["name": .string("Porch light"), "domain": .string("light")], free: ["name"], binding: server.ruleTag, toolID: server.toolID("post_update"))
        let wrote = await environment.saveRules([record])
        let stored = try NativeRuleRecordStore(database: repository.database).all().filter { $0.id == record.id }
        let expected = store.namedRuleRecord(record).serviceToolName
        try require(wrote && stored.count == 1 && expected != nil && stored[0].serviceToolName == expected,
                    "A rule saved from handed-off work names its tool the same way a chat save does: \(stored.map(\.serviceToolName))")
    }
}

final class ServiceConditionDigest: @unchecked Sendable {
    private let lock = NSLock()
    private var held: String?
    var value: String? {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }
}
