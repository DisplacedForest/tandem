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
    static func placesAndPreferences() async throws {
        try modelPlaces()
        try await preferencesPerStep()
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
