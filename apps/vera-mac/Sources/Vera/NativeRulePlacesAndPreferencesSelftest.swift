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

final class NativeStepPreferenceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String]
    private var failing = false

    init(_ list: [String]) { self.list = list }

    func set(_ next: [String]) { lock.withLock { list = next } }
    func fail() { lock.withLock { failing = true } }
    func readAgain() throws -> [String] { lock.withLock { failing = false; return list } }

    func read() throws -> [String] {
        try lock.withLock {
            if failing { throw NativeTaskFixture.Failure.assertion("the preference read failed") }
            return list
        }
    }
}

extension NativeRulePromptSelftest {
    static func placesAndPreferences() async throws {
        try await readerPlaces()
        try await companionPlaces()
        try await workerPlaces()
        try stepPreferenceHolder()
        try await preferencesPerStep()
        try await preferenceNextReply()
        try await preferenceEdited()
    }

    static func why(_ scope: NativeRuleScope) -> NativeRuleWhy {
        NativeRuleWhy(kind: .rule, action: .networkSends, handsOff: false, rule: .init(record("Never send anything", scope: scope, action: .networkSends)))
    }

    @MainActor
    static func readerPlaces() async throws {
        let repository = try NativePreferencesSelftest.tracked()
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: NativePreferenceStubTransport(classifierReply: "{}"),
                              repository: repository, artifactPersistenceEnabled: false)
        guard let project = store.createProject(name: "Garden") else { throw NativeTaskFixture.Failure.assertion("Rules in requests: a project saves") }
        store.newConversation(inProject: project.id)
        guard let chatID = store.selectedID else { throw NativeTaskFixture.Failure.assertion("Rules in requests: a chat opens in the project") }
        let places = store.chatRulePlaces(for: chatID)
        let chat = RefusalCopy.forModel(why(.conversation(chatID)), places: places)
        try require(chat.contains(" " + RuleRows.thisChat + ".") && !chat.contains(RuleRows.lostChat), "a standard chat reads its own rule as in this chat: \(chat)")
        let inProject = RefusalCopy.forModel(why(.project(project.id)), places: places)
        try require(inProject.contains(" " + RuleRows.thisProject + ".") && !inProject.contains(RuleRows.lostProject),
                    "a standard chat in a project reads the project's rule as in this project: \(inProject)")
        let everywhere = RefusalCopy.forModel(why(.everywhere), places: places)
        try require(everywhere.contains(" " + RuleRows.everywhere + "."), "an everywhere rule reads everywhere: \(everywhere)")
        try require(RefusalCopy.forModel(why(.conversation(chatID))).contains(RuleRows.lostChat)
                    && RuleRows.place(.conversation("c1"), places: RulePlaces()).plain(name: nil) == RuleRows.lostChat,
                    "a reader that passes no place names reads what it read before, and the person's rows keep their place names")

        let refused = why(.conversation(chatID))
        let deny = NativeToolDefinition(id: "deny", name: "deny", title: "Send", description: "Send something.",
                                        parameters: .object(["type": .string("object"), "properties": .object([:]), "required": .array([]), "additionalProperties": .bool(false)]),
                                        confirmation: .none, effect: .read, isAvailable: { true }, execute: { _ in throw NativeRuleRefusal(why: refused) })
        func sent(_ places: RulePlaces?) async throws -> String {
            let transport = ScriptedNativeToolTransport(rounds: [
                [NativeChatStreamSnapshot(content: "", toolCalls: [NativeChatToolCall(id: "deny-1", name: "deny", arguments: "{}")], finishReason: "tool_calls")],
                [NativeChatStreamSnapshot(content: "Done.", toolCalls: [], finishReason: "stop")],
            ])
            var loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: [deny]))
            if let places { loop = loop.placed(places) }
            var final: NativeToolTurnSnapshot?
            for try await snapshot in loop.stream(messages: [NativeChatMessage(role: "user", content: "Send it")], model: "local-model", enabledToolIDs: ["deny"]) {
                final = snapshot
            }
            return final?.activities.first?.result ?? ""
        }
        let placed = try await sent(places)
        try require(placed.contains(RuleRows.thisChat + ".") && !placed.contains(RuleRows.lostChat), "the chat's tool loop sends the refusal with the chat's place: \(placed)")
        try require(try await sent(nil).contains(RuleRows.lostChat), "a tool loop given no places sends what it sent before")
    }

    static func workerPlaces() async throws {
        let harness = try NativeCompanionHarness(rules: [.networkSends: .act]) { messages in
            NativeCompanionScriptedModel.toolResults(messages).isEmpty
                ? NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"north\"}") : NativeCompanionScriptedModel.text("Finished the assignment.\n\nDetails follow.")
        }
        harness.rules.setRecords([NativeRuleRecord(scope: .conversation(harness.thread.current), action: .networkSends, toolID: "garden", effect: .forbid,
                                                   statement: "Never water the beds")])
        _ = try harness.create()
        let settled = try await harness.runUntilSettled()
        let answers = ((try? JSONDecoder().decode(NativeCompanionCheckpoint.self, from: settled.checkpoint))?.transcript ?? []).map(\.content).filter { $0.contains("was not run") }
        try require(!answers.isEmpty && harness.service.count("water_bed") == 0, "handed-off work is refused by the rule saved in its chat")
        try require(answers.allSatisfy { !$0.contains(RuleRows.thisChat) && !$0.contains(RuleRows.thisProject) },
                    "handed-off work never reads a rule as in this chat: \(answers)")
        let worker = NativeCompanionWorker.places(threadID: harness.thread.current, tools: [])
        let ownThread = RefusalCopy.forModel(why(.conversation(harness.thread.current)), places: worker)
        let project = RefusalCopy.forModel(why(.project("p1")), places: worker)
        try require(answers.allSatisfy { $0.contains("'s thread") } && ownThread.contains("'s thread") && project.contains(RuleRows.lostProject),
                    "handed-off work reads the names it has, and what main read where it has none: \(ownThread) / \(project)")
    }

    static func stepPreferenceHolder() throws {
        let box = NativeStepPreferenceBox(["Use metric units.", "Reply in French."])
        let holder = NativeStepPreferences(opening: ["Use metric units.", "Reply in French."]) { try box.read() }
        try require(holder.next() == ["Use metric units.", "Reply in French."], "unchanged preferences are sent as they were")
        box.set(["Use metric units.", "Keep replies short."])
        try require(holder.next() == ["Use metric units."], "a removal applies mid-reply and an addition waits for the next reply")
        box.set(["Use metric units.", "Reply in French."])
        try require(holder.next() == ["Use metric units."], "a preference dropped mid-reply stays dropped for the rest of the reply when it becomes active again")
        box.fail()
        try require(holder.next() == ["Use metric units."], "a failed read keeps the last list, so a removed preference stays gone")
        let fresh = NativeStepPreferences(opening: try box.readAgain()) { try box.read() }
        try require(fresh.next().contains("Reply in French."), "the next reply's opening has the preference that came back")
    }

    @MainActor
    static func preferenceNextReply() async throws {
        let repository = try NativePreferencesSelftest.tracked()
        let preferences = NativePreferenceStore(database: repository.database)
        let added = "Write every measurement in metric and explain each conversion."
        let look = definition("look") { _ = try? preferences.add(statement: added) }
        let transport = NativeRuleStepTransport(tool: "look")
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository,
                              nativeEnabledToolIDs: ["look"], nativeToolRegistry: NativeToolRegistry(definitions: [look]), artifactPersistenceEnabled: false)
        store.newConversation()
        try await reply(store, "Look it up")
        try await reply(store, "And again")
        let steps = transport.stepSystems
        try require(steps.count >= 3, "both replies took their steps")
        try require(!steps[0].contains(added) && !steps[1].contains(added), "a preference added during a reply is not picked up by that reply's later steps")
        try require(steps[2].contains(added), "a preference added during one reply is in the next reply's opening")
    }

    @MainActor
    static func preferenceEdited() async throws {
        let repository = try NativePreferencesSelftest.tracked()
        let preferences = NativePreferenceStore(database: repository.database)
        let old = try preferences.add(statement: "Use metric units.")
        let oldID = old.id
        let look = definition("look") {
            _ = try? preferences.remove(id: oldID)
            _ = try? preferences.add(statement: "Use imperial units.")
        }
        let transport = NativeRuleStepTransport(tool: "look")
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository,
                              nativeEnabledToolIDs: ["look"], nativeToolRegistry: NativeToolRegistry(definitions: [look]), artifactPersistenceEnabled: false)
        store.newConversation()
        try await reply(store, "Look it up")
        try await reply(store, "And again")
        let steps = transport.stepSystems
        try require(steps.count >= 3 && steps[0].contains("Use metric units."), "the reply opens with the saved preference")
        try require(!steps[1].contains("Use metric units.") && !steps[1].contains("Use imperial units."),
                    "a preference edited mid-reply drops the old statement for the rest of the reply and leaves the new one for later")
        try require(steps[2].contains("Use imperial units.") && !steps[2].contains("Use metric units."), "the edited preference is in the next reply's opening")
    }

    @MainActor
    static func reply(_ store: ChatStore, _ text: String) async throws {
        try NativeTaskFixture.require(store.sendText(text, fromComposer: true), "The message sends")
        try await settled(store)
    }

    @MainActor
    static func settled(_ store: ChatStore) async throws {
        try await Task.sleep(for: .milliseconds(20))
        try await NativePreferencesSelftest.eventually("The stepped turn settles") {
            for (messageID, request) in store.turnConfirmations {
                store.resolveTurnConfirmation(messageID, decision: .allowOnce, requestID: request.id, token: store.turnConfirmationTokens[messageID])
            }
            return store.turnExecutions.isEmpty && store.selected?.messages.last?.role == .assistant && store.selected?.messages.last?.state != .streaming
        }
    }

    @MainActor
    static func companionPlaces() async throws {
        let repository = try NativePreferencesSelftest.tracked()
        let transport = NativePreferenceStubTransport(classifierReply: "{}")
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository,
                              nativeAssistantName: "Ada", artifactPersistenceEnabled: false)
        store.loadDotProfile()
        store.skipDotSetup()
        store.ensureVeraThread()
        guard let thread = store.veraThreadID else { throw NativeTaskFixture.Failure.assertion("Rules in requests: the companion's conversation exists") }
        let direct = RefusalCopy.forModel(why(.conversation(thread)), places: store.chatRulePlaces(for: thread))
        try require(direct.contains("'s thread") && !direct.contains(RuleRows.thisChat),
                    "a turn in the companion's conversation reads its rule with the thread wording, never in this chat: \(direct)")
        func turnReads() -> [String] {
            store.conversationTurns.filter { $0.conversationID == thread }.map { turn in
                RefusalCopy.forModel(why(.conversation(turn.conversationID)), places: store.chatRulePlaces(for: turn.conversationID))
            }
        }
        store.openVeraThread()
        try NativeTaskFixture.require(store.sendText("Hello", fromComposer: true), "The companion message sends")
        try await NativePreferencesSelftest.eventually("The companion turn settles") {
            store.turnExecutions.isEmpty && store.conversations.first { $0.id == thread }?.messages.last?.role == .assistant
        }
        let typed = turnReads()
        try require(!typed.isEmpty && typed.allSatisfy { $0.contains("'s thread") && !$0.contains(RuleRows.thisChat) },
                    "a message typed in the companion's conversation reads the thread wording: \(typed)")
        store.companionDraft = "Hello again"
        try NativeTaskFixture.require(store.sendCompanion(), "The quick ask sends")
        try await NativePreferencesSelftest.eventually("The quick ask settles") {
            store.turnExecutions.isEmpty && store.conversationTurns.filter { $0.conversationID == thread }.count == typed.count + 1
                && store.conversations.first { $0.id == thread }?.messages.last?.role == .assistant
        }
        let asked = turnReads()
        try require(asked.count == typed.count + 1 && asked.allSatisfy { $0.contains("'s thread") && !$0.contains(RuleRows.thisChat) },
                    "a quick ask lands in the companion's conversation and reads the thread wording: \(asked)")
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
