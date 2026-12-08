import Foundation

final class NativeRuleStepTransport: NativeChatTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var systems: [String] = []
    let tool: String

    init(tool: String) { self.tool = tool }

    var stepSystems: [String] { lock.withLock { systems } }

    func discoverModels() async throws -> [String] { ["local-model"] }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if NativeRequestAuthorizer.asksClaim(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.plainReply) }
        let snapshot: NativeChatStreamSnapshot
        if tools.contains(where: { $0.name == tool }), messages.first?.role == "system" {
            lock.withLock { systems.append(messages.first?.content ?? "") }
            let looked = messages.last?.role == "tool"
            snapshot = looked ? NativeChatStreamSnapshot(content: "Done.", toolCalls: [], finishReason: "stop")
                : NativeChatStreamSnapshot(content: "", toolCalls: [NativeChatToolCall(id: "look-" + UUID().uuidString, name: tool, arguments: "{}")],
                                           finishReason: "tool_calls")
        } else {
            snapshot = NativeChatStreamSnapshot(content: "{}", toolCalls: [], finishReason: "stop")
        }
        return AsyncThrowingStream { continuation in
            continuation.yield(snapshot)
            continuation.finish()
        }
    }
}

extension NativeRulePromptSelftest {
    static func withdrawnRules() async throws {
        try withdrawnNote()
        try await withdrawnChat()
        try projection()
        try modelPlaces()
        try await preferencesPerStep()
    }

    static func withdrawnNote() throws {
        let repository = try LocalChatRepository(inMemory: true)
        let clock = NativeEffectTestClock(base)
        let store = NativeRuleRecordStore(database: repository.database, now: { clock.now })
        func add(_ record: NativeRuleRecord) throws -> NativeRuleRecord {
            clock.advance(1)
            return try store.add(record)
        }
        let before = try add(record("Removed before the chat."))
        let removed = try add(record("Removed everywhere."))
        let otherChat = try add(record("Other chat rule.", scope: .conversation("c2")))
        let otherProject = try add(record("Other project rule.", scope: .project("p2")))
        let ownProject = try add(record("Own project rule.", scope: .project("p1")))
        let ownChat = try add(record("Own chat rule.", scope: .conversation("c1")))
        let limited = try add(record("Allow two sends.", effect: .allow, action: .networkSends, uses: 2))
        guard let conditional = NativeToolEvalLampHouse.savedCondition() else { throw NativeTaskFixture.Failure.assertion("A conditional allow can be built") }
        let condition = try add(conditional)
        let off = try add(record("Switched off."))
        let back = try add(record("Switched back on."))
        let live = try add(record("Live rule."))
        try require(try store.revoke(id: before.id), "the early rule is removed")
        clock.advance(100)
        let began = clock.now
        clock.advance(10)
        for gone in [removed, otherChat, otherProject, ownProject, ownChat, limited, condition] {
            try require(try store.revoke(id: gone.id), "a rule is removed during the chat")
        }
        try require(try store.disable(id: off.id) && store.disable(id: back.id), "two rules are switched off")
        clock.advance(10)
        try require(try store.enable(id: back.id), "one is switched back on")
        let context = NativeRuleContext(conversationID: "c1", projectID: "p1")
        let found = try store.withdrawn(since: began, context: context)
        let lines = NativeRulePrompt.withdrawnStatements(found, live: try store.active())
        try require(!lines.contains("Removed before the chat."), "a rule removed before the conversation began is not listed")
        try require(!lines.contains("Other chat rule.") && !lines.contains("Other project rule."), "a rule scoped to another chat or project is not listed")
        try require(!lines.contains("Allow two sends.") && !lines.contains(NativeRulePrompt.line(conditional.statement)),
                    "a limited-use rule and a conditional allow are not listed")
        try require(!lines.contains("Switched back on."), "a rule switched back on is live and not listed")
        try require(lines == ["Removed everywhere.", "Own project rule.", "Own chat rule.", "Switched off."],
                    "rules removed or switched off during the chat that applied here are listed in creation order: \(lines)")
        let resolver = NativeRuleResolver(global: .defaults, conversation: NativeConversationRules(), requestText: "", revision: 1,
                                          records: try store.active(), context: context, now: clock.now)
        let expected = [NativeRulePrompt.header, "- Switched back on.", "- Live rule.", NativeRulePrompt.withdrawnHeader,
                        "- Removed everywhere.", "- Own project rule.", "- Own chat rule.", "- Switched off."].joined(separator: "\n")
        let sent = try NativeRulePrompt.section(resolver, withdrawn: found)
        try require(sent == expected, "the removed rules follow the live ones under their own line: \(sent ?? "")")
        let bare = NativeRuleResolver(global: .defaults, conversation: NativeConversationRules(), requestText: "", revision: 1,
                                      records: [], context: context, now: clock.now)
        try require(try NativeRulePrompt.section(bare, withdrawn: found)
                        == ([NativeRulePrompt.withdrawnHeader] + lines.map { "- " + $0 }).joined(separator: "\n"),
                    "the section is still sent when no live rule is left")
        let source = NativeRuleSource()
        source.setRecords(try store.active())
        source.setProject("p1", for: "c1")
        let plain = try NativeRulePrompt.section(source, conversationID: "c1")
        try require(plain == block(["Switched back on.", "Live rule."]), "without the note parameter the section is what it was before")
        let noted = try NativeRulePrompt.section(source, conversationID: "c1", withdrawn: NativeWithdrawnRules(store: store, since: began))
        try require(noted == plain.map { $0 + "\n" + NativeRulePrompt.withdrawnHeader + "\n" + lines.map { "- " + $0 }.joined(separator: "\n") },
                    "the chat path adds the note after the same live section")
    }

    @MainActor
    static func withdrawnChat() async throws {
        let transport = NativePreferenceStubTransport(classifierReply: "{}")
        let repository = try NativePreferencesSelftest.tracked()
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository, artifactPersistenceEnabled: false)
        store.newConversation()
        guard let early = store.addRuleRecord(record("Never call the plumber.")), store.revokeRuleRecord(id: early.id) else {
            throw NativeTaskFixture.Failure.assertion("Rules in requests: a rule saves and is removed before the chat")
        }
        try await Task.sleep(for: .milliseconds(20))
        try NativeTaskFixture.require(store.sendText("Hello", fromComposer: true), "The message sends")
        try await NativePreferencesSelftest.eventually("The turn settles") { transport.systemPrompts.count == 1 && store.selected?.messages.last?.state != .streaming }
        try require(!transport.systemPrompts[0].contains("Never call the plumber.") && !transport.systemPrompts[0].contains(NativeRulePrompt.withdrawnHeader),
                    "a rule removed before this chat began is never mentioned in it")
        guard let landlord = store.addRuleRecord(record("Never email my landlord.")) else {
            throw NativeTaskFixture.Failure.assertion("Rules in requests: a rule saves during the chat")
        }
        try await Task.sleep(for: .milliseconds(20))
        try require(store.revokeRuleRecord(id: landlord.id), "the rule is removed during the chat")
        try NativeTaskFixture.require(store.sendText("Again", fromComposer: true), "The second message sends")
        try await NativePreferencesSelftest.eventually("The second turn settles") { transport.systemPrompts.count == 2 && store.selected?.messages.last?.state != .streaming }
        let second = transport.systemPrompts[1]
        try require(second.contains(NativeRulePrompt.withdrawnHeader + "\n- Never email my landlord.") && !second.contains("Never call the plumber."),
                    "a chat request names the rule removed during the chat")
        try require(store.fullPromptPreview(companion: false).text.contains(NativeRulePrompt.withdrawnHeader), "the prompt preview shows the same note")
    }

    static func projection() throws {
        let repository = try LocalChatRepository(inMemory: true)
        let rule = record("Never allow: switch_off in Lamp house", scope: .conversation("c1"), action: .serviceChanges, id: "gone")
        let why = NativeRuleWhy(kind: .rule, action: .serviceChanges, handsOff: false, rule: .init(rule))
        let stored = try NativeToolResultBudget.serializedError(RefusalCopy.forModel(why), maximumBytes: 4_000)
        var activity = NativeToolActivity(id: "call-1", toolID: "switch", name: "switch_off", title: "Switch off", round: 0,
                                          request: "{}", result: stored, state: .failed, confirmationRequired: false)
        activity.why = why
        let user = Message(role: .user, text: "Switch off the porch light.")
        let reply = Message(role: .assistant, text: "Your rule doesn't allow that.", toolActivities: [activity])
        let conversation = Conversation(id: "c1", title: "Chat", messages: [user, reply], updatedAt: base)
        try repository.saveConversation(conversation)
        try repository.saveMessage(user, conversationID: "c1", ordinal: 0)
        try repository.saveMessage(reply, conversationID: "c1", ordinal: 1)
        let loaded = try repository.messages(conversationID: "c1")
        func toolText(_ inForce: ((String) -> Bool)?) -> String? {
            NativeChatHistoryBuilder.build(messages: loaded, systemPrompt: "System.", ruleInForce: inForce).first { $0.role == "tool" }?.content
        }
        try require(toolText { _ in false } == #"{"error":"This action was not run earlier because of a rule the user has since removed."}"#,
                    "a refusal whose rule is gone is sent as the removed note")
        try require(toolText { $0 == "gone" } == stored && toolText(nil) == stored, "a refusal whose rule is still in force is sent as stored")
        try require(try repository.messages(conversationID: "c1").last?.toolActivities.first?.result == stored, "building the request leaves the stored step unchanged")
    }

    static func modelPlaces() throws {
        func text(_ scope: NativeRuleScope) -> String {
            let rule = record("Never send anything", scope: scope, action: .networkSends)
            return RefusalCopy.forModel(NativeRuleWhy(kind: .rule, action: .networkSends, handsOff: false, rule: .init(rule)))
        }
        let chat = text(.conversation("c1"))
        try require(chat.contains(" " + RuleRows.thisChat + ".") && !chat.contains(RuleRows.lostChat), "a rule saved in this chat reads in this chat: \(chat)")
        let project = text(.project("p1"))
        try require(project.contains(" " + RuleRows.thisProject + ".") && !project.contains(RuleRows.lostProject), "a project rule reads in this project: \(project)")
        let everywhere = text(.everywhere)
        try require(everywhere.contains(" " + RuleRows.everywhere + "."), "an everywhere rule reads everywhere: \(everywhere)")
        try require(RuleRows.place(.conversation("c1"), places: RulePlaces()).plain(name: nil) == RuleRows.lostChat,
                    "the person's own rows keep their place names")
    }

    @MainActor
    static func preferencesPerStep() async throws {
        let repository = try NativePreferencesSelftest.tracked()
        let preferences = NativePreferenceStore(database: repository.database)
        let metric = try preferences.add(statement: "Use metric units.")
        let metricID = metric.id
        let look = definition("look") { _ = try? preferences.remove(id: metricID) }
        let transport = NativeRuleStepTransport(tool: "look")
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository,
                              nativeEnabledToolIDs: ["look"], nativeToolRegistry: NativeToolRegistry(definitions: [look]), artifactPersistenceEnabled: false)
        store.newConversation()
        try NativeTaskFixture.require(store.sendText("Look it up", fromComposer: true), "The message sends")
        try await NativePreferencesSelftest.eventually("The stepped turn settles") {
            for (messageID, request) in store.turnConfirmations {
                store.resolveTurnConfirmation(messageID, decision: .allowOnce, requestID: request.id, token: store.turnConfirmationTokens[messageID])
            }
            return store.turnExecutions.isEmpty && store.selected?.messages.last?.role == .assistant && store.selected?.messages.last?.state != .streaming
        }
        let steps = transport.stepSystems
        try require(steps.count >= 2, "the reply took two steps")
        try require(steps[0].contains("Use metric units."), "the first step carries the saved preference")
        try require(!steps[1].contains("Use metric units."), "a preference removed between two steps is gone from the next step")
    }
}
