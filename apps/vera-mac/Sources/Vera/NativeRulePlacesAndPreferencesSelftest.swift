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
        try await workerPlaces()
        try stepPreferenceHolder()
        try await preferenceBudget()
        try await preferencesPerStep()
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
        let same = holder.next(rules: nil)
        try require(same.preferences == ["Use metric units.", "Reply in French."] && !same.fits, "unchanged preferences with no rules need no refitting")
        box.set(["Use metric units."])
        try require(holder.next(rules: nil).preferences == ["Use metric units."], "a preference removed mid-reply is gone from the next step")
        box.fail()
        let failed = holder.next(rules: nil)
        try require(failed.preferences == ["Use metric units."] && failed.fits, "a failed read keeps the last list it read, so a removed preference stays gone")
        try require(holder.next(rules: "Rules.").fits, "a step with rules is always fitted")
    }

    static func preferenceBudget() async throws {
        let compose: @Sendable ([String]) -> String = { preferences in "Base." + (preferences.isEmpty ? "" : "\n\n" + preferences.joined(separator: "\n")) }
        func run(_ added: String, earlier: String) async throws -> (requests: [[NativeChatMessage]], message: String) {
            let box = NativeStepPreferenceBox([])
            let holder = NativeStepPreferences(opening: []) { try box.read() }
            let look = definition("look") { box.set([added]) }
            let transport = ScriptedNativeToolTransport(rounds: [
                [NativeChatStreamSnapshot(content: "", toolCalls: [NativeChatToolCall(id: "look-1", name: "look", arguments: "{}")], finishReason: "tool_calls")],
                [NativeChatStreamSnapshot(content: "Done.", toolCalls: [], finishReason: "stop")],
            ])
            let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: [look]), contextTokens: { 1_500 }, outputTokens: 500)
                .refreshing {
                    let step = holder.next(rules: nil)
                    return (compose(step.preferences), step.fits)
                }
            var history = [NativeChatMessage(role: "system", content: compose([]))]
            if !earlier.isEmpty { history += [NativeChatMessage(role: "user", content: earlier), NativeChatMessage(role: "assistant", content: earlier)] }
            history.append(NativeChatMessage(role: "user", content: "Look it up"))
            var message = ""
            do {
                for try await _ in loop.stream(messages: history, model: "local-model", enabledToolIDs: ["look"]) {}
            } catch { message = error.localizedDescription }
            return (transport.histories, message)
        }
        let room = NativeToolResultBudget.promptRoom(1_500, 500)
        let earlier = String(repeating: "Earlier talk. ", count: 250)
        let medium = String(repeating: "Write every measurement in metric. ", count: 20)
        let fitted = try await run(medium, earlier: earlier)
        try require(fitted.requests.count == 2 && fitted.requests[0].contains { $0.content == earlier },
                    "a step whose preferences didn't change is sent as before")
        try require(fitted.requests[1].first?.content.contains(medium) == true && !fitted.requests[1].contains { $0.content == earlier }
                    && NativeToolResultBudget.size(fitted.requests[1]) <= room,
                    "a preference added mid-reply refits the next request, dropping older talk first")
        let huge = String(repeating: "Write every measurement in metric and explain each conversion in full. ", count: 400)
        let refused = try await run(huge, earlier: "")
        try require(refused.requests.count == 1 && refused.message == NativeRulePrompt.tooLargeMessage,
                    "a preference added mid-reply that can't fit stops the next request instead of sending it oversized: \(refused.message)")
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
