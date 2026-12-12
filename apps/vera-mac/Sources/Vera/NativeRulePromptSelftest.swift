import Foundation

final class NativeRulePromptRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [[NativeTaskGenerationMessage]] = []
    var requests: [[NativeTaskGenerationMessage]] { lock.withLock { seen } }
    func note(_ messages: [NativeTaskGenerationMessage]) { lock.withLock { seen.append(messages) } }
}

final class NativeRulePromptReads: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var building = false
    private var changed = false
    private let first: String?
    private let later: String?
    init(first: String?, later: String?) { self.first = first; self.later = later }
    var calls: Int { lock.withLock { count } }
    var changedWhileWaiting: Bool { lock.withLock { changed } }
    func attemptStarted() { lock.withLock { building = true } }
    func next() -> String? {
        lock.withLock {
            count += 1
            if changed { return later }
            if building {
                building = false
                return first
            }
            changed = true
            return later
        }
    }
}

final class NativeRulePromptWaitTransport: NativeChatTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var waits = 0
    private var sent: [[NativeChatMessage]] = []
    private let whileWaiting: @Sendable () -> Void
    init(whileWaiting: @escaping @Sendable () -> Void) { self.whileWaiting = whileWaiting }
    var histories: [[NativeChatMessage]] { lock.withLock { sent } }
    func discoverModels() async throws -> [String] { ["local-model"] }
    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if NativeRequestAuthorizer.asksClaim(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.plainClaim(messages)) }
        return stream(messages: messages, model: model, tools: tools, validateRequest: {})
    }
    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema],
                validateRequest: @escaping @Sendable () async throws -> Void) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        let first = lock.withLock { waits += 1; return waits == 1 }
        if first { whileWaiting() }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await validateRequest()
                    self.lock.withLock { self.sent.append(messages) }
                    continuation.yield(NativeChatStreamSnapshot(content: "Done.", toolCalls: [], finishReason: "stop"))
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

enum NativeRulePromptSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Rules in requests: " + message) }
    }

    static let base = Date(timeIntervalSince1970: 1_800_000_000)

    static func record(_ statement: String, scope: NativeRuleScope = .everywhere, effect: NativeRuleEffect = .forbid,
                       action: NativeActionClass? = nil, uses: Int? = nil, expires: Date? = nil,
                       status: NativeRuleStatus = .active, offset: TimeInterval = 0, id: String? = nil) -> NativeRuleRecord {
        NativeRuleRecord(id: id ?? UUID().uuidString.lowercased(), scope: scope, action: action, effect: effect, statement: statement,
                         remainingUses: uses, expiresAt: expires, status: status, createdAt: base.addingTimeInterval(offset))
    }

    static func block(_ lines: [String]) -> String {
        NativeRulePrompt.section(lines) ?? ""
    }

    static func run() async throws {
        try renderer()
        try assembly()
        try await chatLoop()
        try await chatTooSmall()
        try await chatWaiting()
        try await chatTrimsHistory()
        try await chatTrimsExtraAsk()
        try await chatStore()
        try await companionChat()
        try await companionWorker()
        try await dshBridge()
        try await dshAdapter()
        try workers()
        try await workerFailures()
        try await workerChangeWhileWaiting()
        try await revisionTooLarge()
        try await companionWorkerWaiting()
        try await companionRequestSize()
        try workerRequestSize()
        try await placesAndPreferences()
    }

    static func renderer() throws {
        let now = base.addingTimeInterval(3600)
        let context = NativeRuleContext(conversationID: "c1", projectID: "p1", taskID: "t1", scheduleID: "s1")
        let records = [
            record("Never email my landlord.", offset: 30, id: "b"),
            record("Keep drafts under a page.", offset: 10, id: "z"),
            record("Same moment, earlier id.", offset: 30, id: "a"),
            record("In this project, ask before\nsending   anything.", scope: .project("p1"), offset: 40),
            record("Other project rule.", scope: .project("p2"), offset: 41),
            record("This chat only.", scope: .conversation("c1"), offset: 42),
            record("Other chat.", scope: .conversation("c2"), offset: 43),
            record("This job only.", scope: .task("t1"), offset: 44),
            record("Other job.", scope: .task("t2"), offset: 45),
            record("This schedule only.", scope: .schedule("s1"), offset: 46),
            record("Other schedule.", scope: .schedule("s2"), offset: 47),
            record("Allow commands that start with make.", effect: .allow, action: .commands, offset: 48),
            record("Allow two sends.", effect: .allow, action: .networkSends, uses: 2, offset: 49),
            record("Expired rule.", expires: base.addingTimeInterval(60), offset: 50),
            record("Disabled rule.", status: .disabled, offset: 51),
            record("Revoked rule.", status: .revoked, offset: 52),
        ]
        let lines = NativeRulePrompt.statements(records, context: context, now: now)
        try require(lines == ["Keep drafts under a page.", "Same moment, earlier id.", "Never email my landlord.",
                              "In this project, ask before sending anything.", "This chat only.", "This job only.", "This schedule only.",
                              "Allow commands that start with make."],
                    "every applicable standing record is listed in creation order, other scopes and inactive or limited-use records are left out")
        try require(NativeRulePrompt.statements(records.reversed(), context: context, now: now) == lines, "the order does not depend on how records arrive")
        try require(NativeRulePrompt.section([]) == nil, "no rules means no section")
        try require(block(["A"]) == NativeRulePrompt.header + "\n- A", "the section is the header and one line per rule")
        let source = NativeRuleSource()
        source.setRecords([record("Never email my landlord.")])
        try require(try NativeRulePrompt.section(source, conversationID: "c1") == block(["Never email my landlord."]), "the live source renders its records")
        source.setRecords([record("Never email my landlord."), record("Allow commands that start with make.", effect: .allow, action: .commands, offset: 5)])
        source.fail()
        try require(try NativeRulePrompt.section(source, conversationID: "c1")
                        == NativeRulePrompt.header + "\n- Never email my landlord.\n" + NativeRulePrompt.unreadLine,
                    "a failed rule store sends the restrictions still enforced and says the rest couldn't be read")
        let empty = NativeRuleSource()
        empty.fail()
        try require(try NativeRulePrompt.section(empty, conversationID: "c1") == NativeRulePrompt.header + "\n" + NativeRulePrompt.unreadLine,
                    "a rule store that failed before loading never sends an empty rule list without saying so")
        var threw = false
        let closed = NativeRuleResolver(global: .defaults, conversation: NativeConversationRules(), requestText: "", revision: -1)
        threw = false
        do { _ = try NativeRulePrompt.section(closed) } catch is NativeRulePromptUnavailable { threw = true }
        try require(threw, "a missing rule source stops the request instead of sending no rules")
    }

    static func assembly() throws {
        let rules = block(["Never email my landlord."])
        let plain = NativeContextInput(persona: "Persona", userScope: "About me", preferences: ["Use metric units."],
                                       conversationInstructions: "Be careful", timestamp: base, timeZone: .current)
        var ruled = plain
        ruled.rules = rules
        let without = NativeContextAssembler.assemble(plain)
        let with = NativeContextAssembler.assemble(ruled)
        try require(!without.sections.contains { $0.name == "rules" }, "without rules the context has no rules section")
        try require(with.sections.filter { $0.name != "rules" } == without.sections, "adding rules changes nothing else in the context")
        let names = with.sections.map(\.name)
        try require(names.firstIndex(of: "rules") == names.firstIndex(of: "user").map { $0 + 1 }
                    && names.firstIndex(of: "rules")! < names.firstIndex(of: "conversation")!, "rules sit after the user section and ahead of custom instructions")
        var long = ruled
        long.conversationInstructions = String(repeating: "Always be thorough. ", count: 4000)
        long.persona = String(repeating: "Persona text. ", count: 4000)
        let crowded = NativeContextAssembler.assemble(long)
        try require(crowded.sections.first { $0.name == "rules" } == NativeContextSection(name: "rules", content: rules, truncated: false),
                    "long custom instructions are cut, never the rules")
    }

    static func definition(_ name: String, _ action: @escaping @Sendable () -> Void) -> NativeToolDefinition {
        NativeToolDefinition(id: name, name: name, title: "Look", description: "Look something up.",
                             parameters: .object(["type": .string("object"), "properties": .object([:]), "required": .array([]), "additionalProperties": .bool(false)]),
                             confirmation: .none, effect: .read, isAvailable: { true }, execute: { _ in action(); return .object(["ok": .bool(true)]) })
    }

    static func chatLoop() async throws {
        let source = NativeRuleSource()
        source.setRecords([record("Never email my landlord.", id: "landlord")])
        let transport = ScriptedNativeToolTransport(rounds: [
            [NativeChatStreamSnapshot(content: "", toolCalls: [NativeChatToolCall(id: "one", name: "look", arguments: "{}")], finishReason: "tool_calls")],
            [NativeChatStreamSnapshot(content: "Done.", toolCalls: [], finishReason: "stop")],
        ])
        let look = definition("look") {
            source.setRecords([record("Never email my landlord.", id: "landlord"), record("Reply in French.", offset: 5, id: "french")])
        }
        let read: @Sendable () throws -> String? = { try NativeRulePrompt.section(source, conversationID: "c1") }
        let compose: @Sendable (String?) -> String = { rules in "Base prompt." + (rules.map { "\n\n" + $0 } ?? "") }
        let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: [look])).refreshing {
            let rules = try read()
            return (compose(rules), rules?.utf8.count ?? 0)
        }
        var final: NativeToolTurnSnapshot?
        for try await snapshot in loop.stream(messages: [NativeChatMessage(role: "system", content: compose(try read())),
                                                         NativeChatMessage(role: "user", content: "Look it up")],
                                              model: "local-model", enabledToolIDs: ["look"]) { final = snapshot }
        let systems = transport.histories.map { $0.first?.content ?? "" }
        try require(final?.content == "Done." && systems.count == 2, "the scripted turn finishes in two rounds")
        try require(systems[0] == compose(block(["Never email my landlord."])), "the first round carries the rules in effect")
        try require(systems[1] == compose(block(["Never email my landlord.", "Reply in French."])),
                    "a rule added during the turn reaches the next round without restarting it")

        let removed = NativeRuleSource()
        removed.setRecords([record("Never email my landlord.")])
        let dropping = ScriptedNativeToolTransport(rounds: [
            [NativeChatStreamSnapshot(content: "", toolCalls: [NativeChatToolCall(id: "two", name: "look", arguments: "{}")], finishReason: "tool_calls")],
            [NativeChatStreamSnapshot(content: "Done.", toolCalls: [], finishReason: "stop")],
        ])
        let clear = definition("look") { removed.setRecords([]) }
        let unruled = NativeToolLoop(transport: dropping, registry: NativeToolRegistry(definitions: [clear])).refreshing {
            let rules = try NativeRulePrompt.section(removed, conversationID: "c1")
            return (compose(rules), rules?.utf8.count ?? 0)
        }
        for try await _ in unruled.stream(messages: [NativeChatMessage(role: "system", content: "stale"), NativeChatMessage(role: "user", content: "Go")],
                                          model: "local-model", enabledToolIDs: ["look"]) {}
        try require(dropping.histories.last?.first?.content == "Base prompt.", "a rule removed during the turn is gone from the next round")

        let missing = NativeRuleResolver(global: .defaults, conversation: NativeConversationRules(), requestText: "", revision: -1)
        let blocked = ScriptedNativeToolTransport(rounds: [[NativeChatStreamSnapshot(content: "Hi.", toolCalls: [], finishReason: "stop")]])
        let failed = NativeToolLoop(transport: blocked, registry: NativeToolRegistry(definitions: [])).refreshing {
            let rules = try NativeRulePrompt.section(missing)
            return (compose(rules), rules?.utf8.count ?? 0)
        }
        var message = ""
        do {
            for try await _ in failed.stream(messages: [NativeChatMessage(role: "system", content: "x"), NativeChatMessage(role: "user", content: "Hi")],
                                             model: "local-model", enabledToolIDs: []) {}
        } catch { message = error.localizedDescription }
        try require(blocked.histories.isEmpty && message.contains("saved rules couldn't be read"), "rules that can't be read at all send nothing and say why")
    }

    static func chatTooSmall() async throws {
        let rules = block([String(repeating: "Never do this one thing. ", count: 10)])
        let tiny = ScriptedNativeToolTransport(rounds: [[NativeChatStreamSnapshot(content: "Hi.", toolCalls: [], finishReason: "stop")]])
        let loop = NativeToolLoop(transport: tiny, registry: NativeToolRegistry(definitions: []), window: { .reported(120) }, outputTokens: 40)
            .refreshing { ("Base.\n\n" + rules, rules.utf8.count) }
        var message = ""
        do {
            for try await _ in loop.stream(messages: [NativeChatMessage(role: "system", content: "Base."), NativeChatMessage(role: "user", content: "Hi")],
                                           model: "local-model", enabledToolIDs: []) {}
        } catch { message = error.localizedDescription }
        try require(tiny.histories.isEmpty && message == NativeRulePrompt.tooLargeMessage, "rules that can't fit stop before inference with a plain reason")
        let roomy = ScriptedNativeToolTransport(rounds: [[NativeChatStreamSnapshot(content: "Hi.", toolCalls: [], finishReason: "stop")]])
        let fits = NativeToolLoop(transport: roomy, registry: NativeToolRegistry(definitions: []), window: { .reported(32_000) }, outputTokens: 4_000)
            .refreshing { ("Base.\n\n" + rules, rules.utf8.count) }
        for try await _ in fits.stream(messages: [NativeChatMessage(role: "system", content: "Base."), NativeChatMessage(role: "user", content: "Hi")],
                                       model: "local-model", enabledToolIDs: []) {}
        try require(roomy.histories.first?.first?.content.contains(rules) == true, "rules that fit are sent whole")
    }

    static func chatWaiting() async throws {
        let source = NativeRuleSource()
        source.setRecords([record("Never email my landlord.", id: "landlord")])
        let transport = NativeRulePromptWaitTransport {
            source.setRecords([record("Never email my landlord.", id: "landlord"), record("Reply in French.", offset: 5, id: "french")])
        }
        let compose: @Sendable (String?) -> String = { rules in "Base prompt." + (rules.map { "\n\n" + $0 } ?? "") }
        let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: [])).refreshing {
            let rules = try NativeRulePrompt.section(source, conversationID: "c1")
            return (compose(rules), rules?.utf8.count ?? 0)
        }
        var final: NativeToolTurnSnapshot?
        for try await snapshot in loop.stream(messages: [NativeChatMessage(role: "system", content: compose(block(["Never email my landlord."]))),
                                                         NativeChatMessage(role: "user", content: "Hi")],
                                              model: "local-model", enabledToolIDs: []) { final = snapshot }
        try require(final?.content == "Done." && transport.histories.count == 1
                    && transport.histories[0].first?.content == compose(block(["Never email my landlord.", "Reply in French."])),
                    "a rule changed while the request waited for the model is sent instead of the old one, without failing the reply")
    }

    static func chatTrimsHistory() async throws {
        let rules = block(["Never email my landlord."])
        let old = String(repeating: "Earlier talk. ", count: 300)
        let transport = ScriptedNativeToolTransport(rounds: [[NativeChatStreamSnapshot(content: "Hi.", toolCalls: [], finishReason: "stop")]])
        let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: []), window: { .reported(1_500) }, outputTokens: 500)
            .refreshing { ("Base.\n\n" + rules, rules.utf8.count) }
        for try await _ in loop.stream(messages: [NativeChatMessage(role: "system", content: "Base.\n\n" + rules),
                                                  NativeChatMessage(role: "user", content: old), NativeChatMessage(role: "assistant", content: old),
                                                  NativeChatMessage(role: "user", content: "What now?")],
                                       model: "local-model", enabledToolIDs: []) {}
        let sent = transport.histories.first ?? []
        try require(sent.map(\.role) == ["system", "user"] && sent.last?.content == "What now?" && sent.first?.content.contains(rules) == true,
                    "older history is dropped first so the rules and the current message fit")
        try require(NativeToolResultBudget.size(sent) <= NativeToolResultBudget.promptRoom(1_500, 500), "the whole request that is sent fits")
    }

    static func chatTrimsExtraAsk() async throws {
        let rules = block(["Never email my landlord."])
        let system = NativeChatMessage(role: "system", content: "Base.\n\n" + rules)
        let claim = "Done, the seed list is in the Trash now."
        let note = NativeChatMessage(role: "user", content: NativeCompanionClaim.workCarryOnNote)
        let claimed = NativeChatMessage(role: "assistant", content: claim)
        func check(_ said: String) -> NativeCompanionPromiseCheck {
            NativeCompanionPromiseCheck(assignment: said, judge: { messages in
                (messages.last?.content ?? "").contains("The reply:\n<<<\n" + claim + "\n>>>") ? "{\"kind\": \"work\"}" : "{\"kind\": \"outcome\"}"
            })
        }
        func over(_ messages: [NativeChatMessage], _ tokens: Int) -> Bool {
            NativeChatBudget.measure(messages, ruleBytes: rules.utf8.count, window: NativeModelWindow.reported(tokens), outputTokens: 500).over
        }
        func run(_ opening: [NativeChatMessage], said: String, tokens: Int) async throws -> (ScriptedNativeToolTransport, Error?) {
            let transport = ScriptedNativeToolTransport(rounds: [[NativeChatStreamSnapshot(content: claim, toolCalls: [], finishReason: "stop")],
                                                                 [NativeChatStreamSnapshot(content: "It wasn't moved.", toolCalls: [], finishReason: "stop")]])
            let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: []), window: { NativeModelWindow.reported(tokens) }, outputTokens: 500,
                                      promise: check(said))
                .refreshing { ("Base.\n\n" + rules, rules.utf8.count) }
            do {
                for try await _ in loop.stream(messages: opening, model: "local-model", enabledToolIDs: []) {}
                return (transport, nil)
            } catch {
                return (transport, error)
            }
        }

        let old = String(repeating: "Earlier talk. ", count: 300)
        let said = "Move the old seed list to the Trash."
        let person = NativeChatMessage(role: "user", content: said)
        let opening = [system, NativeChatMessage(role: "user", content: old), NativeChatMessage(role: "assistant", content: old), person]
        guard let room = stride(from: 200, through: 40_000, by: 10).first(where: { tokens in
            !over(opening, tokens) && over(opening + [claimed, note], tokens) && !over([system, person, claimed, note], tokens)
        }) else { throw NativeTaskFixture.Failure.assertion("a room is found where only the extra ask needs trimming") }
        let (trimmed, failed) = try await run(opening, said: said, tokens: room)
        let ask = trimmed.histories.count == 2 ? trimmed.histories[1] : []
        try require(failed == nil && trimmed.histories.first?.count == opening.count
                    && ask.map(\.role) == ["system", "user", "assistant", "user"] && ask[1].content == said && ask[2].content == claim
                    && ask.last?.content == NativeCompanionClaim.workCarryOnNote && !ask.contains { $0.content == old },
                    "an extra ask over its room drops older history and keeps both the person's message and the note: \(ask.map(\.role)) at \(room)")

        let long = String(repeating: "Please sort every seed packet. ", count: 100)
        let big = NativeChatMessage(role: "user", content: long)
        guard let tight = stride(from: 200, through: 40_000, by: 10).first(where: { tokens in
            !over([system, big], tokens) && over([system, big, claimed, note], tokens)
        }), !over([system, note], tight) else { throw NativeTaskFixture.Failure.assertion("a room is found where the person's message and the note can't both fit") }
        let (crowded, stopped) = try await run([system, big], said: long, tokens: tight)
        let noteAlone = crowded.histories.contains { request in
            request.contains { $0.content == NativeCompanionClaim.workCarryOnNote } && !request.contains { $0.content == long }
        }
        try require(!noteAlone && crowded.histories.count == 1 && stopped != nil,
                    "when the person's message and the note can't both fit, the note is never sent without the person's message: \(crowded.histories.map { $0.map(\.role) })")
    }

    @MainActor
    static func chatStore() async throws {
        let transport = NativePreferenceStubTransport(classifierReply: "{}")
        let repository = try NativePreferencesSelftest.tracked()
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository, artifactPersistenceEnabled: false)
        store.newConversation()
        guard let conversation = store.selectedID else { throw NativeTaskFixture.Failure.assertion("A conversation is open") }
        try require(store.addRuleRecord(record("Never email my landlord.")) != nil, "a rule saves")
        _ = store.addRuleRecord(record("Only in another chat.", scope: .conversation("elsewhere")))
        try NativeTaskFixture.require(store.sendText("Hello", fromComposer: true), "The message sends")
        try await NativePreferencesSelftest.eventually("The turn settles") { transport.systemPrompts.count == 1 && store.selected?.messages.last?.state != .streaming }
        let system = transport.systemPrompts[0]
        try require(system.contains(block(["Never email my landlord."])) && !system.contains("Only in another chat."),
                    "ordinary chat carries the rules that apply to it and no others")
        try require(store.selectedID == conversation && store.fullPromptPreview(companion: false).text.contains(block(["Never email my landlord."])),
                    "the prompt preview shows the rules it sends")
    }

    @MainActor
    static func companionChat() async throws {
        let transport = NativePreferenceStubTransport(classifierReply: "{}")
        let repository = try NativePreferencesSelftest.tracked()
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository,
                              nativeAssistantName: "Ada", artifactPersistenceEnabled: false)
        store.loadDotProfile()
        store.skipDotSetup()
        store.ensureVeraThread()
        store.openVeraThread()
        try require(store.addRuleRecord(record("Never email my landlord.")) != nil, "a rule saves")
        try NativeTaskFixture.require(store.sendText("Hello", fromComposer: true), "The companion message sends")
        try await NativePreferencesSelftest.eventually("The companion turn settles") {
            !transport.systemPrompts.isEmpty && store.selected?.messages.last?.state != .streaming
        }
        let replies = transport.systemPrompts.filter { $0.hasPrefix(NativeContextAssembler.policyHeading) }
        try require(!replies.isEmpty && replies.allSatisfy { $0.contains(block(["Never email my landlord."])) }, "companion chat carries the same rule text")
        try require(transport.systemPrompts.filter { !$0.hasPrefix(NativeContextAssembler.policyHeading) }.allSatisfy { !$0.contains(NativeRulePrompt.header) },
                    "internal checks that read only their own input stay free of rules")
    }

    static func companionWorker() async throws {
        var harness = try NativeCompanionHarness(rules: [:]) { _ in NativeCompanionScriptedModel.text("Done.\n\nNothing else.") }
        harness.rules.setRecords([record("Never email my landlord.")])
        _ = try harness.create("Check the garden")
        _ = try await harness.runUntilSettled()
        let systems = harness.model.allRequests.compactMap { $0.first { $0.role == "system" }?.content }
        try require(!systems.isEmpty && systems.allSatisfy { $0.contains(block(["Never email my landlord."])) },
                    "the handed-off work instructions carry the same rule text")
    }

    static func capture(_ start: Data) throws -> String {
        guard let object = try JSONSerialization.jsonObject(with: start) as? [String: Any], let system = object["systemPrompt"] as? String else {
            throw NativeTaskFixture.Failure.assertion("The runtime receives a start message")
        }
        return system
    }

    static func callback(_ system: String, purpose: String? = nil, id: String) throws -> Data {
        var object: [String: Any] = ["id": id, "messages": [["role": "system", "content": "Runtime preamble.\n\n" + system + "\n\nRuntime tools."],
                                                            ["role": "user", "content": "Assignment: check the garden"]],
                                     "tools": [], "toolChoice": "auto"]
        if let purpose { object["purpose"] = purpose }
        return try JSONSerialization.data(withJSONObject: object)
    }

    @MainActor
    static func dshBridge() async throws {
        let harness = try NativeCompanionHarness(rules: [:]) { _ in .text("Done.") }
        harness.rules.setRecords([record("Never email my landlord.", id: "landlord")])
        try NativeDSHSelftest.queue(harness, contextTokens: 32768, outputTokens: 4096)
        let seen = NativeRulePromptRecorder()
        let model = harness.model
        let rules = harness.rules
        guard let task = try harness.store.claim(workerTypes: ["companion"]) else { throw NativeTaskFixture.Failure.assertion("A step is queued") }
        let opening = NativeTypedText()
        let waits = NativeRulePromptRecorder()
        let driver: NativeDSHWorker.Driver = { start, call in
            let system = try capture(start)
            opening.value = system
            _ = try await call(try callback(system, id: "first"))
            rules.setRecords([record("Never email my landlord.", id: "landlord"), record("Reply in French.", offset: 5, id: "french")])
            _ = try await call(try callback(system, purpose: "compaction", id: "squeeze"))
            _ = try await call(try callback(system, id: "second"))
            rules.setRecords([record("Reply in French.", offset: 5, id: "french")])
            _ = try await call(try callback(system, id: "third"))
            _ = try await call(try JSONSerialization.data(withJSONObject: ["id": "summary", "purpose": "compaction", "tools": [], "toolChoice": "none",
                "messages": [["role": "system", "content": "Summarize the conversation."], ["role": "user", "content": "Earlier turns."]]]))
            return try JSONSerialization.data(withJSONObject: ["type": "final", "snapshot": ["log": [:]], "content": "Done."])
        }
        let stepped = try await NativeDSHWorker.step(task, environment: harness.environment, driver: driver) { phase, attempt, ordinal, messages, tools, _ in
            seen.note(messages)
            if let prepare = NativeTaskRequestPreparation.prepare, messages.contains(where: { $0.content.contains("Runtime preamble.") }) {
                let waited = rules.currentRecords
                rules.setRecords(waited + [record("Waited rule.", offset: 9, id: "waited")])
                let prepared = try prepare(messages)
                rules.setRecords(waited)
                waits.note(prepared)
            }
            return try model.complete(phase, attempt + "-\(ordinal)", messages, tools)
        }
        let systems = Array(seen.requests.map { $0.first { $0.role == "system" }?.content ?? "" }.prefix(5))
        try require(systems.count == 5 && stepped.state != .failed && opening.value != nil, "every callback reaches the model")
        try require(systems[0].contains(block(["Never email my landlord."])) && systems[0].hasPrefix("Runtime preamble.") && systems[0].hasSuffix("Runtime tools."),
                    "the first callback carries the rules inside the runtime's own text")
        try require(systems[1].contains(block(["Never email my landlord.", "Reply in French."])),
                    "a compaction request that carries the host instructions gets the rules as they are now")
        try require(systems[2].contains(block(["Never email my landlord.", "Reply in French."])), "a rule added between callbacks reaches the next one")
        try require(systems[3].contains(block(["Reply in French."])) && !systems[3].contains("landlord"),
                    "a rule removed between callbacks is gone from the next one, even though the runtime kept the old text")
        try require(systems[4] == "Summarize the conversation.", "a compaction request without the host instructions passes through untouched")

        try require(waits.requests.count == 4 && waits.requests.allSatisfy { $0.first { $0.role == "system" }?.content.contains("- Waited rule.") == true },
                    "a rule changed while a callback waited for the model is in the request that is sent")
        let resumed = try NativeDSHWorker.current([NativeTaskGenerationMessage(role: "system", content: "pre old opening post"),
                                                   NativeTaskGenerationMessage(role: "user", content: "hi")],
                                                  opening: "new opening", fresh: "fresh opening", previous: "old opening", passThrough: true,
                                                  tools: nil, contextTokens: 32768, outputTokens: 4096)
        try require(resumed.first?.content == "pre fresh opening post",
                    "a compaction that replays the instructions saved with the last snapshot gets the current ones instead")
        let short = (0..<40).map { NativeTaskGenerationMessage(role: $0 % 2 == 0 ? "user" : "assistant", content: String(repeating: "x", count: 300)) }
        let measured = NativeDSHWorker.requestTokens([NativeTaskGenerationMessage(role: "system", content: String(repeating: "y", count: 400))] + short, tools: nil)
        try require(measured == (100 + 4) + 40 * (75 + 4 + 4), "the size check counts text and framing the way the runtime's meter does: \(measured)")
        try require(NativeDSHWorker.requestTokens(short, tools: nil) > 3_072, "forty short messages of 12,000 characters measure over a 3,072 token limit")
        let unchanged = try NativeDSHWorker.current([NativeTaskGenerationMessage(role: "system", content: "pre opening post"),
                                                     NativeTaskGenerationMessage(role: "user", content: "hi")],
                                                    opening: "opening", fresh: "opening", tools: nil, contextTokens: 32768, outputTokens: 4096)
        try require(unchanged == [NativeTaskGenerationMessage(role: "system", content: "pre opening post"), NativeTaskGenerationMessage(role: "user", content: "hi")],
                    "with nothing changed the request is byte for byte what the runtime sent")
        var lost = false
        do {
            _ = try NativeDSHWorker.current([NativeTaskGenerationMessage(role: "system", content: "rewritten")], opening: "opening", fresh: "opening",
                                            tools: nil, contextTokens: 32768, outputTokens: 4096)
        } catch let failure as NativeDSHFailure { lost = failure.code == "protocol" }
        try require(lost, "a request that lost the host instructions is refused rather than sent without rules")
        var tooBig = false
        let big = "opening\n\n" + block([String(repeating: "Never do this. ", count: 20)])
        do {
            _ = try NativeDSHWorker.current([NativeTaskGenerationMessage(role: "system", content: big), NativeTaskGenerationMessage(role: "user", content: "hi")],
                                            opening: big, fresh: big, tools: nil, contextTokens: 120, outputTokens: 40)
        } catch let failure as NativeTaskGenerationFailure { tooBig = failure.code == NativeRulePrompt.tooLargeCode }
        try require(tooBig && !NativeTaskWorkerFailures.retriesAutomatically(NativeRulePrompt.tooLargeCode),
                    "rules that can't fit in a callback stop it before inference and pause for Retry")
        let history = (0..<40).map { NativeTaskGenerationMessage(role: $0 % 2 == 0 ? "user" : "assistant", content: String(repeating: "Earlier step. ", count: 60)) }
        let ruled = "opening\n\n" + block(["Never email my landlord."])
        var crowded = false
        do {
            _ = try NativeDSHWorker.current([NativeTaskGenerationMessage(role: "system", content: "opening")] + history,
                                            opening: "opening", fresh: ruled, tools: nil, contextTokens: 9_000, outputTokens: 1_000)
        } catch let failure as NativeTaskGenerationFailure { crowded = failure.code == NativeRulePrompt.tooLargeCode }
        try require(crowded, "a refreshed request whose whole history no longer fits pauses instead of being sent")
        let roomy = try NativeDSHWorker.current([NativeTaskGenerationMessage(role: "system", content: "opening")] + history,
                                                opening: "opening", fresh: ruled, tools: nil, contextTokens: 32_768, outputTokens: 4_096)
        try require(roomy.first?.content == ruled, "a refreshed request that fits whole is sent with the rules")
    }

    @MainActor
    static func dshAdapter() async throws {
        let harness = try NativeCompanionHarness(rules: [:], script: NativeDSHSelftest.garden)
        harness.rules.setRecords([record("Never email my landlord.", id: "landlord")])
        try NativeDSHSelftest.queue(harness, contextTokens: 32768, outputTokens: 4096)
        var record1 = try await NativeDSHSelftest.step(harness)
        harness.rules.setRecords([record("Reply in French.", offset: 5, id: "french")])
        for _ in 0..<20 where record1.state == .queued { record1 = try await NativeDSHSelftest.step(harness) }
        let systems = harness.model.allRequests.compactMap { $0.first { $0.role == "system" }?.content }
        let saved = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: try harness.store.get(record1.id).checkpoint)
        try require(saved.dshOpening?.contains(NativeRulePrompt.header) == true, "each saved snapshot keeps the instructions it was taken with")
        try require(systems.count >= 2, "the bundled runtime makes more than one model request")
        try require(systems[0].contains(block(["Never email my landlord."])), "the bundled runtime's first request carries the rules")
        try require(systems.dropFirst().allSatisfy { $0.contains(block(["Reply in French."])) && !$0.contains("landlord") },
                    "after a change, every resumed request carries the current rules and not the old ones")
    }

    static func workers() throws {
        let rules = block(["Never email my landlord."])
        var identity = NativeWorkerIdentity(assistantName: "Nova", ownerName: "Jordan")
        identity.readRules = { rules }
        let ruled = try identity.withCurrentRules()
        try require(NativeResearchWorker.planPrompt(identity: ruled).contains(rules + "\n" + NativeRulePrompt.plannerLine),
                    "the research plan carries the rules and says they are not topics")
        try require(NativeResearchWorker.synthesisPrompt(identity: ruled).contains(rules), "the research report carries the rules")
        try require(!NativeResearchWorker.notesPrompt(identity: ruled).contains(rules), "reading notes stay free of rules")
        let schedule = try NativeSchedule(owner: .conversation, workerType: "document", title: "Weekly brief", instruction: "Write the weekly brief",
                                          cadence: .daily(minuteOfDay: 480), timeZone: .current)
        let payload = NativeResearchTaskPayload(request: try schedule.taskRequest())
        for phase in ["outline", "draft", "revise"] {
            var checkpoint = NativeDocumentCheckpoint()
            if phase != "outline" {
                checkpoint.outline = [NativeDocumentSection(heading: "Overview", instructions: "Cover the week")]
                checkpoint.drafts = phase == "revise" ? ["Draft text."] : []
            }
            checkpoint.phase = phase
            let system = NativeDocumentWorker.messages(payload: payload, checkpoint: checkpoint, identity: ruled).first { $0.role == "system" }?.content ?? ""
            try require(system.contains(rules), "the document \(phase) request carries the rules")
            let bare = NativeDocumentWorker.messages(payload: payload, checkpoint: checkpoint, identity: identity).first { $0.role == "system" }?.content ?? ""
            try require(!bare.contains(NativeRulePrompt.header), "without rules the document \(phase) request is unchanged")
        }
        let plain = NativeWorkerIdentity(assistantName: "Nova", ownerName: "Jordan")
        try require(NativeResearchWorker.planPrompt(identity: plain) == NativeResearchWorker.planPrompt(identity: try plain.withCurrentRules()),
                    "without a rule reader the research prompts are unchanged")
        var failing = identity
        failing.readRules = { throw NativeRulePromptUnavailable() }
        var code = ""
        do { _ = try failing.withCurrentRules() } catch let failure as NativeTaskGenerationFailure { code = failure.code }
        try require(code == NativeRulePrompt.unavailableCode, "rules that can't be read stop delegated requests with a reason that can be retried")
        try require(NativeTaskWorkerFailures.pauseMessage(NativeRulePrompt.unavailableCode).contains("saved rules couldn't be read")
                    && NativeTaskWorkerFailures.pauseMessage(NativeRulePrompt.tooLargeCode).contains("don't fit")
                    && !NativeTaskWorkerFailures.retriesAutomatically(NativeRulePrompt.tooLargeCode), "paused work says plainly what stopped it")
    }

    static func workerFailures() async throws {
        let source = NativeRuleSource()
        source.setRecords([record("Never email my landlord.")])
        let identitySource = NativeWorkerIdentitySource()
        identitySource.attach(rules: source)
        let reader = identitySource.ruleReader(conversationID: "c1", taskID: "t1")
        try require(try reader() == block(["Never email my landlord."]), "delegated work reads the rules for its own conversation and job")
        source.setRecords([record("Job rule.", scope: .task("t1")), record("Other job.", scope: .task("t2"))])
        try require(try reader() == block(["Job rule."]), "delegated work sees its own job's rules and not another job's")
        source.setRecords([record("Schedule rule.", scope: .schedule("s1")), record("Other schedule.", scope: .schedule("s2"))])
        try require(try identitySource.ruleReader(conversationID: "c1", taskID: "t1", scheduleID: "s1")() == block(["Schedule rule."]),
                    "scheduled work sees its own schedule's rules and not another schedule's")
        let orphan = identitySource.ruleReader(conversationID: nil, taskID: "t1")
        var threw = false
        do { _ = try orphan() } catch is NativeRulePromptUnavailable { threw = true }
        try require(threw, "work whose conversation can't be found stops instead of running without rules")
        let unattached = NativeWorkerIdentitySource().ruleReader(conversationID: "c1", taskID: "t1")
        threw = false
        do { _ = try unattached() } catch is NativeRulePromptUnavailable { threw = true }
        try require(threw, "work started before the rule store is ready stops instead of running without rules")
    }

    @MainActor
    static func workerChangeWhileWaiting() async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let reads = NativeRulePromptReads(first: block(["Old rule."]), later: block(["New rule."]))
        let recorder = NativeRulePromptRecorder()
        let harness = try NativeTaskEngineHarness.make(repository: repository, counter: NativeTaskEngineCounter(), identity: { _ in
            reads.attemptStarted()
            var identity = NativeWorkerIdentity(assistantName: nil, ownerName: "Jordan")
            identity.readRules = { reads.next() }
            return identity
        }) { job in
            recorder.note(job.messages)
            return "{\"subquestions\": [\"What is Luma?\"]}"
        }
        try await harness.start()
        _ = try await harness.submit("Research a fictional moon")
        let sent = try await harness.wait(seconds: 30) { !recorder.requests.isEmpty }
        await harness.stop()
        let system = recorder.requests.first?.first { $0.role == "system" }?.content ?? ""
        try require(sent && system.contains("- New rule.") && !system.contains("Old rule.") && reads.changedWhileWaiting && reads.calls >= 4,
                    "work whose rules changed while it waited for the model starts that step again with the current rules")
    }

    static func revisionTooLarge() async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let exchange = NativeTaskGenerationExchange(store: NativeTaskStore(database: repository.database), admission: { .local(NativeInferenceArbiter(cooldown: 0)) })
        let request = try NativeResearchTaskRequest(objective: "Write the volunteer handbook", deliverables: [], workerType: "document", title: "Handbook")
        var checkpoint = NativeDocumentCheckpoint()
        checkpoint.phase = NativeDocumentPhase.revise.rawValue
        checkpoint.outline = [NativeDocumentSection(heading: "Overview", instructions: "Cover the week")]
        checkpoint.drafts = [String(repeating: "Draft text for the week. ", count: 400)]
        let rules = block((0..<8).map { "Rule number \($0): " + String(repeating: "never mention the shed key. ", count: 9) })
        var ruled = NativeWorkerIdentity(assistantName: nil, ownerName: nil)
        ruled.readRules = { rules }
        let plain = NativeWorkerIdentity(assistantName: nil, ownerName: nil)
        func record(_ contextTokens: Int) throws -> NativeTaskRecord {
            var binding = NativeTaskAdmissionBinding(id: "fixture", admissionBase: URL(string: "http://127.0.0.1:9")!, enrollmentDigest: "fixture")
            binding.contextTokens = contextTokens
            return NativeTaskRecord(id: "fixture", workerType: "document",
                                    payload: try JSONEncoder().encode(NativeResearchTaskPayload(request: request, nativeBinding: binding)),
                                    state: .running, checkpoint: try checkpoint.encoded(), result: nil, decision: nil, decisionReply: nil,
                                    cancelRequested: false, generation: 1, createdAt: 0, updatedAt: 0)
        }
        func prompt(_ result: NativeTaskStepResult) -> String? { (try? NativeTaskStore.object(result.decision ?? Data()))?["prompt"] as? String }
        var found = false
        for contextTokens in stride(from: 200, through: 6_000, by: 25) {
            let without = try await NativeDocumentWorker.step(try record(contextTokens), exchange: exchange, identity: plain)
            guard without.state == .blocked else { continue }
            var binding = NativeTaskAdmissionBinding(id: "fixture", admissionBase: URL(string: "http://127.0.0.1:9")!, enrollmentDigest: "fixture")
            binding.contextTokens = contextTokens
            try require(NativeResourcePolicy(binding).fits([NativeTaskGenerationMessage(role: "system", content: rules),
                                                            NativeTaskGenerationMessage(role: "user", content: request.objective)]),
                        "the rules alone fit, so the revision itself is what doesn't")
            let paused = try await NativeDocumentWorker.step(try record(contextTokens), exchange: exchange, identity: ruled)
            let kept = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: paused.checkpoint)
            try require(prompt(paused) == NativeTaskWorkerFailures.retryPrompt(NativeTaskWorkerFailures.rulesTooLargeMessage)
                        && kept.revisions.isEmpty && kept.unrevised.isEmpty,
                        "a revision that only the rules push over the limit pauses for Retry instead of keeping the draft")
            found = true
            break
        }
        try require(found, "some context size fits the revision without the rules but not with them")
    }

    static func companionWorkerWaiting() async throws {
        let waits = NativeRulePromptRecorder()
        let source = NativeRuleSource()
        source.setRecords([record("Never email my landlord.", id: "landlord")])
        let harness = try NativeCompanionHarness(rules: [:]) { messages in
            if let prepare = NativeTaskRequestPreparation.prepare {
                let before = source.currentRecords
                source.setRecords(before + [record("Waited rule.", offset: 9, id: "waited")])
                if let prepared = try? prepare(messages) { waits.note(prepared) }
                source.setRecords(before)
            }
            return NativeCompanionScriptedModel.text("Done.\n\nNothing else.")
        }
        var environment = harness.environment
        environment.authority = { conversation, request in
            NativeCompanionWorkerAuthority(resolver: source.resolver(for: conversation, requestText: request), grantsRevision: harness.grants.revision)
        }
        var ruled = harness
        ruled.environment = environment
        _ = try ruled.create("Check the garden")
        _ = try await ruled.runUntilSettled()
        try require(!waits.requests.isEmpty && waits.requests.allSatisfy { $0.first { $0.role == "system" }?.content.contains("- Waited rule.") == true },
                    "work saved before the current runtime sends a rule changed while it waited for the model")
    }

    @MainActor
    static func companionRequestSize() throws {
        let tools = [NativeTaskGenerationTool(name: "garden_status", description: String(repeating: "Read the beds. ", count: 1_000),
                                              parameters: .object(["type": .string("object")]))]
        for contextTokens in [8_192, 131_072, nil] as [Int?] {
            let harness = try NativeCompanionHarness(rules: [:]) { _ in .text("Done.") }
            harness.rules.setRecords([record("Never email my landlord.")])
            try NativeDSHSelftest.queue(harness, contextTokens: contextTokens, outputTokens: 4_096)
            guard let queued = try harness.store.claim(workerTypes: ["companion"]),
                  let dot = try JSONDecoder().decode(NativeResearchTaskPayload.self, from: queued.payload).dot else {
                throw NativeTaskFixture.Failure.assertion("The saved request is available")
            }
            let run = NativeCompanionRun(task: queued, dot: dot,
                                         context: NativeCompanionWorkerContext(assistantName: nil, threadID: "thread", tools: []),
                                         environment: harness.environment, model: { _, _, _, _, _, _ in .text("Done.") })
            let messages = [NativeTaskGenerationMessage(role: "system", content: try run.systemPrompt(finishing: false, now: base)),
                            NativeTaskGenerationMessage(role: "user", content: dot.assignment),
                            NativeTaskGenerationMessage(role: "assistant", content: String(repeating: "Notes. ", count: 800))]
            try require(messages[0].content.contains(NativeRulePrompt.header) && run.fits(messages, tools: tools),
                        "the saved rules and request fit the storage allowance")
            try require(NativeRulePrompt.fits(messages, contextTokens: 8_192, outputTokens: 4_096),
                        "the messages fit the smaller context without the tool schemas")
            let refresh = run.refreshing(messages, finishing: false, stoppedOnRepairs: false, now: base, tools: tools)
            if contextTokens == 8_192 {
                var code = ""
                do { _ = try refresh(messages) } catch let failure as NativeTaskGenerationFailure { code = failure.code }
                try require(code == NativeRulePrompt.tooLargeCode, "the complete request stops when the output allowance leaves too little room")
            } else {
                try require(try refresh(messages) == messages, "the same request stays unchanged with a large or unknown context")
            }
        }
    }

    static func workerRequestSize() throws {
        let rules = block(["Never email my landlord."])
        var identity = NativeWorkerIdentity(assistantName: nil, ownerName: nil)
        identity.readRules = { rules }
        let ruled = try identity.withCurrentRules()
        var tight = NativeTaskAdmissionBinding(id: "fixture", admissionBase: URL(string: "http://127.0.0.1:9")!, enrollmentDigest: "fixture")
        tight.contextTokens = 4_096
        tight.outputTokens = 4_096
        let messages = [NativeTaskGenerationMessage(role: "system", content: "Write it.\n\n" + rules), NativeTaskGenerationMessage(role: "user", content: "Notes")]
        var code = ""
        do { _ = try ruled.rulesGuard(tight)?(messages) } catch let failure as NativeTaskGenerationFailure { code = failure.code }
        try require(code == NativeRulePrompt.tooLargeCode, "a work request whose output limit leaves no room for the rules stops before it is sent")
        var roomy = tight
        roomy.outputTokens = 1_000
        try require((try ruled.rulesGuard(roomy)?(messages)) == messages, "a work request that fits is sent as it is")
        var preferred = ruled
        preferred.preferences = ["Keep it short."]
        let synthesis = NativeResearchWorker.synthesisPrompt(identity: preferred)
        try require(NativeResourcePolicy.promptSize([NativeTaskGenerationMessage(role: "system", content: synthesis)]) > synthesis.utf8.count / 2
                    && synthesis.range(of: rules)!.lowerBound < synthesis.range(of: NativePreferencePrompt.header)!.lowerBound,
                    "rules come before preferences, so the sizing that skips preferences still counts them")
    }
}
