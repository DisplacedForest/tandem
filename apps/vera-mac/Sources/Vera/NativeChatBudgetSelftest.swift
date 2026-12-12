import Foundation

final class NativeChatBudgetLog: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [NativeChatBudget] = []

    var budgets: [NativeChatBudget] { lock.lock(); defer { lock.unlock() }; return kept }
    func add(_ budget: NativeChatBudget) { lock.lock(); kept.append(budget); lock.unlock() }
}

enum NativeChatBudgetSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Chat request accounting: " + message) }
    }

    static let rules = NativeRulePrompt.section(["Never email my landlord."]) ?? ""
    static let opening = "Base.\n\n" + rules

    static func reply() -> ScriptedNativeToolTransport {
        ScriptedNativeToolTransport(rounds: [[NativeChatStreamSnapshot(content: "Hi.", toolCalls: [], finishReason: "stop")]])
    }

    static func long() -> [NativeChatMessage] {
        let call = NativeChatToolCall(id: "one", name: "look", arguments: "{\"q\":\"" + String(repeating: "a", count: 200) + "\"}")
        return [
            NativeChatMessage(role: "system", content: opening),
            NativeChatMessage(role: "user", content: String(repeating: "First ask. ", count: 120)),
            NativeChatMessage(role: "assistant", content: "", toolCalls: [call]),
            NativeChatMessage(role: "tool", content: String(repeating: "Found it. ", count: 60), toolCallID: "one"),
            NativeChatMessage(role: "assistant", content: String(repeating: "First answer. ", count: 40)),
            NativeChatMessage(role: "user", content: String(repeating: "Second ask. ", count: 70)),
            NativeChatMessage(role: "assistant", content: String(repeating: "Second answer. ", count: 60)),
            NativeChatMessage(role: "user", content: "What now?"),
        ]
    }

    static func sent(_ loop: NativeToolLoop, _ transport: ScriptedNativeToolTransport, _ messages: [NativeChatMessage]) async throws -> [NativeChatMessage] {
        for try await _ in loop.stream(messages: messages, model: "local-model", enabledToolIDs: []) {}
        return transport.histories.first ?? []
    }

    static func run() async throws {
        try await pinned()
        try parts()
        try windows()
        try ceiling()
        try await everySend()
        try await wrapUp()
    }

    static func parts() throws {
        let call = NativeChatToolCall(id: "one", name: "look", arguments: "{\"q\":\"caf\u{e9}\"}")
        let asked = "\u{65e5}\u{672c}\u{8a9e}\u{306e}\u{8cea}\u{554f}"
        let messages = [
            NativeChatMessage(role: "system", content: opening),
            NativeChatMessage(role: "user", content: asked, images: ["data:image/png;base64,AA=="]),
            NativeChatMessage(role: "assistant", content: "", toolCalls: [call]),
            NativeChatMessage(role: "tool", content: "{\"ok\":true}", toolCallID: "one"),
            NativeChatMessage(role: "user", content: "And then?"),
        ]
        let schema = NativeToolSchema(name: "look", description: "Look something up.", parameters: .object(["type": .string("object")]))
        let budget = NativeChatBudget.measure(messages, schemas: [schema], ruleBytes: rules.utf8.count, window: .reported(32_768), outputTokens: nil)
        try require(budget.rules == rules.utf8.count && budget.system == "Base.\n\n".utf8.count, "the rules are counted apart from the rest of the system prompt")
        try require(budget.latest == "And then?".utf8.count && budget.tools == NativeChatBudget.cost([schema]) && budget.tools > 0, "the new message and the tool list are their own parts")
        try require(asked.utf8.count == 18 && budget.history == 18 + NativeChatBudget.imageBytes + "look".utf8.count + call.arguments.utf8.count
                    && budget.results == "{\"ok\":true}".utf8.count,
                    "earlier conversation counts bytes, pictures and tool calls, and what tools sent back is its own part: \(budget.history) \(budget.results)")
        try require(budget.system + budget.rules + budget.tools + budget.history + budget.results + budget.latest == budget.used
                    && budget.used == NativeChatBudget.cost(messages) + NativeChatBudget.cost([schema]), "the parts add up to the whole request")
        try require(budget.room == 73_728 && budget.replyTokens == 8_192 && budget.free == 73_728 - budget.used && !budget.over, "room, reply reserve and free space reconcile")
        let set = NativeChatBudget.measure(messages, window: .reported(32_768), outputTokens: 4_096)
        try require(set.replyTokens == 4_096 && set.room == (32_768 - 4_096) * 3, "an output setting is what's held back for the reply")
        let small = NativeChatBudget.measure(messages, window: .reported(1_400), outputTokens: nil)
        try require(small.over && (small.free ?? 0) < 0, "a request larger than the room is over, by a known amount")
        let other = NativeChatBudget.measure([NativeChatMessage(role: "user", content: "Hi")], window: .ceiling(8_000), outputTokens: nil)
        try require(other.used == 2 && other.rules == 0 && other.tools == 0 && other.history == 0 && other.source == .ceiling
                    && NativeChatBudget.measure(messages, schemas: [schema], ruleBytes: rules.utf8.count, window: .reported(32_768), outputTokens: nil) == budget,
                    "one conversation's numbers never show up in another's")
        let bare = NativeChatBudget.measure([NativeChatMessage(role: "user", content: "Hi")], ruleBytes: 500, window: nil, outputTokens: nil)
        try require(bare.rules == 0 && bare.system == 0, "rules are only counted inside a system message that exists")
    }

    static func windows() throws {
        let messages = [NativeChatMessage(role: "user", content: "Hi")]
        for window in [nil, NativeModelWindow.reported(0), NativeModelWindow.ceiling(-5)] {
            let unknown = NativeChatBudget.measure(messages, window: window, outputTokens: 512)
            try require(unknown.source == .unknown && unknown.windowTokens == nil && unknown.room == nil && unknown.replyTokens == nil
                        && unknown.free == nil && !unknown.over && unknown.used == 2, "an unknown window is unknown, never zero and never a guess")
        }
        try require(NativeModelWindow.resolved(reported: 32_768, ceiling: nil) == .reported(32_768)
                    && NativeModelWindow.resolved(reported: nil, ceiling: 8_000) == .ceiling(8_000)
                    && NativeModelWindow.resolved(reported: 32_768, ceiling: 8_000) == .ceiling(8_000)
                    && NativeModelWindow.resolved(reported: 8_000, ceiling: 32_768) == .reported(8_000)
                    && NativeModelWindow.resolved(reported: 8_000, ceiling: 8_000) == .reported(8_000)
                    && NativeModelWindow.resolved(reported: 0, ceiling: nil) == nil && NativeModelWindow.resolved(reported: nil, ceiling: nil) == nil,
                    "the window is the smaller of what the model server reports and the ceiling, and says which")
        let whole = NativeChatBudget.measure(messages, window: .reported(131_072), outputTokens: nil)
        try require(whole.compactTokens == 24_000 && whole.compactRoom == 72_000 && !whole.pastCompact, "with no compaction point chosen, a large window compacts at 24,000 tokens")
        try require(NativeChatBudget.compactDefault(room: 3_000_000, fixed: 92_700, divisor: 2, most: 24_000) == 54_900
                    && NativeChatBudget.compactDefault(room: 3_000_000, fixed: 9_000, divisor: 2, most: 24_000) == 27_000
                    && NativeChatBudget.compactDefault(room: 3_000_000, fixed: 0, divisor: 2, most: 24_000) == 24_000,
                    "the default point is the fixed part of the request plus room for the conversation, so a large fixed part never eats that room")
        try require(NativeChatBudget.compactDefault(room: 73_728, fixed: 30_000, divisor: 2, most: 24_000) == 17_288
                    && NativeChatBudget.compactDefault(room: 73_728, fixed: 3_000, divisor: 2, most: 24_000) == 12_788
                    && NativeChatBudget.compactDefault(room: 30_000, fixed: 45_000, divisor: 2, most: 24_000) == 10_000,
                    "in a small window the conversation gets half of what the fixed part leaves, and the point never passes the room")
        try require(NativeChatBudget.configured("POINT", 32_000, ["POINT": " 16000 "]) == 16_000 && NativeChatBudget.configured("POINT", 32_000, [:]) == 32_000
                    && NativeChatBudget.configured("POINT", 32_000, ["POINT": "0"]) == 32_000 && NativeChatBudget.configured("POINT", 2, ["POINT": "half"]) == 2
                    && NativeChatBudget.compactDefault(room: 294_912, divisor: 4, most: 64_000) == 24_576 && NativeChatBudget.compactDefault(room: 294_912, divisor: 2, most: 16_000) == 16_000,
                    "the rule's two numbers can be set from the environment, and anything that isn't a positive whole number keeps the default")
        let modest = NativeChatBudget.measure(messages, window: .ceiling(32_768), outputTokens: nil)
        try require(modest.compactTokens == 12_288 && modest.compactRoom == 36_864, "and a smaller window compacts at half its room, the same rule whatever the model")
        let padded = messages + [NativeChatMessage(role: "assistant", content: String(repeating: "x", count: 30_000)), NativeChatMessage(role: "user", content: "Go on")]
        let early = NativeChatBudget.measure(padded, window: NativeModelWindow.reported(131_072).compacting(at: 8_000), outputTokens: nil)
        try require(early.windowTokens == 131_072 && early.room == whole.room && early.compactTokens == 8_000 && early.compactRoom == 24_000
                    && early.pastCompact && !early.over, "a compaction point well under the window is reported beside the real window, and a request can be past it and still fit")
        let wide = NativeChatBudget.measure(messages, window: NativeModelWindow.ceiling(4_000).compacting(at: 64_000), outputTokens: nil)
        try require(wide.compactTokens == 4_000 && wide.compactRoom == wide.room, "a compaction point is never past the window or its room")
        try require(NativeChatBudget.measure(messages, window: NativeModelWindow.reported(8_000).compacting(at: 0), outputTokens: nil).compactTokens == 3_000
                    && NativeChatBudget.measure(messages, window: NativeModelWindow?.none, outputTokens: nil).compactTokens == nil
                    && NativeChatBudget.measure(messages, window: NativeModelWindow?.none, outputTokens: nil).compactRoom == nil && !NativeChatBudget.measure(padded, window: nil, outputTokens: nil).pastCompact,
                    "a chosen point of nothing falls back to the rule, and with no window there is no point at all")
        let chosen = NativeChatBudget.measure(padded, window: nil, outputTokens: nil, compactAt: 8_000)
        try require(chosen.windowTokens == nil && chosen.room == nil && chosen.compactTokens == 8_000 && chosen.compactRoom == 24_000 && chosen.pastCompact && !chosen.over,
                    "a point the person chose still applies when the window is unknown")
        try require(NativeChatBudget.measure(messages, window: .reported(131_072), outputTokens: nil, compactAt: 16_000).compactTokens == 16_000
                    && NativeChatBudget.measure(messages, window: .reported(8_000), outputTokens: nil, compactAt: 64_000).compactTokens == 8_000,
                    "a chosen point replaces the rule and is held to the window")
        try require(NativeChatBudget.measure(messages, window: .reported(32_768), outputTokens: nil).source == .reported
                    && NativeChatBudget.measure(messages, window: .ceiling(8_000), outputTokens: nil).source == .ceiling, "the budget keeps where its window came from")
    }

    static func ceiling() throws {
        let history = Array(long().dropFirst())
        let system = NativeChatMessage(role: "system", content: "Base.")
        let trimmed = NativeChatHistoryBuilder.trimmed([system] + history, ceiling: 700)
        try require(trimmed.map(\.role) == ["system", "user", "assistant", "user"] && trimmed[1].content.hasPrefix("Second ask."),
                    "with a ceiling and no rule, the oldest whole turn goes, its tool call and result with it: \(trimmed.map(\.role))")
        try require(NativeChatBudget.cost(trimmed) <= NativeChatBudget.bytes(tokens: 700) && NativeChatBudget.cost([system] + history) > NativeChatBudget.bytes(tokens: 700),
                    "what's left fits the ceiling at three bytes a token")
        let huge = NativeChatMessage(role: "system", content: String(repeating: "s", count: 5_000))
        let kept = NativeChatHistoryBuilder.trimmed([huge] + history, ceiling: 700)
        try require(kept.first == huge && kept.map(\.role) == ["system", "user"] && kept.last?.content == "What now?", "an oversized system prompt is never dropped, and neither is the new message")
        try require(NativeChatHistoryBuilder.trimmed([system] + history, ceiling: 100_000) == [system] + history, "a request under the ceiling is left alone")
    }

    static func everySend() async throws {
        let log = NativeChatBudgetLog()
        let transport = ScriptedNativeToolTransport(rounds: [
            [NativeChatStreamSnapshot(content: "", toolCalls: [NativeChatToolCall(id: "one", name: "look", arguments: "{}")], finishReason: "tool_calls")],
            [NativeChatStreamSnapshot(content: "Done.", toolCalls: [], finishReason: "stop")],
        ])
        let look = NativeRulePromptSelftest.definition("look") {}
        let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: [look]), window: { .reported(32_768) })
            .refreshing { (opening, rules.utf8.count) }.measuring { log.add($0) }
        for try await _ in loop.stream(messages: [NativeChatMessage(role: "system", content: opening), NativeChatMessage(role: "user", content: "Look it up")],
                                       model: "local-model", enabledToolIDs: ["look"]) {}
        let budgets = log.budgets
        try require(transport.histories.count == 2 && budgets.count == 2, "each tool round is measured before it is sent: \(budgets.count)")
        for (index, budget) in budgets.enumerated() {
            try require(budget.used == NativeChatBudget.cost(transport.histories[index]) + NativeChatBudget.cost(transport.schemas[index]) && budget.tools > 0
                        && budget.rules == rules.utf8.count && budget.source == .reported, "the measurement is of the request that went out")
        }
        try require(budgets[1].history > budgets[0].history && budgets[0].results == 0 && budgets[1].results > 0 && budgets[1].latest == budgets[0].latest,
                    "a tool call lands in the conversation part and its result in the results part")

        let waited = NativeChatBudgetLog()
        let source = NativeRuleSource()
        source.setRecords([NativeRulePromptSelftest.record("Never email my landlord.", id: "landlord")])
        let waiting = NativeRulePromptWaitTransport {
            source.setRecords([NativeRulePromptSelftest.record("Never email my landlord.", id: "landlord"), NativeRulePromptSelftest.record("Reply in French.", offset: 5, id: "french")])
        }
        let compose: @Sendable (String?) -> String = { "Base prompt." + ($0.map { "\n\n" + $0 } ?? "") }
        let resent = NativeToolLoop(transport: waiting, registry: NativeToolRegistry(definitions: [])).refreshing {
            let section = try NativeRulePrompt.section(source, conversationID: "c1")
            return (compose(section), section?.utf8.count ?? 0)
        }.measuring { waited.add($0) }
        for try await _ in resent.stream(messages: [NativeChatMessage(role: "system", content: compose(NativeRulePromptSelftest.block(["Never email my landlord."]))),
                                                    NativeChatMessage(role: "user", content: "Hi")], model: "local-model", enabledToolIDs: []) {}
        let again = waited.budgets
        try require(again.count == 2 && again[1].rules > again[0].rules && again[1].used == NativeChatBudget.cost(waiting.histories.last ?? []),
                    "a request sent again after its rules changed is measured again: \(again.count)")

        let quiet = reply()
        let unmeasured = try await sent(NativeToolLoop(transport: quiet, registry: NativeToolRegistry(definitions: []), window: { .reported(32_768) }), quiet,
                                        [NativeChatMessage(role: "user", content: "Hi")])
        try require(unmeasured.count == 1, "nothing has to listen for a request to go out")
    }

    static func wrapUp() async throws {
        let log = NativeChatBudgetLog()
        let script = NativeWrapUpTransport(rounds: SelfTest.wrapUpExhausting, final: .answer("The packets are on shelf B3."))
        let strict = NativeStrictTemplateTransport(script)
        let tools = SelfTest.wrapUpTools()
        let loop = NativeToolLoop(transport: strict, registry: NativeToolRegistry(definitions: tools), window: { .ceiling(32_768) })
            .refreshing { (opening, rules.utf8.count) }.measuring { log.add($0) }
        for try await _ in loop.stream(messages: [NativeChatMessage(role: "system", content: opening),
                                                  NativeChatMessage(role: "user", content: SelfTest.wrapUpPerson)],
                                       model: "local-model", enabledToolIDs: Set(tools.map(\.id))) {}
        let budgets = log.budgets
        let requests = strict.requests
        try require(requests.count == NativeToolLoop.maximumRounds + 1 && budgets.count == requests.count,
                    "the wrap-up request is measured like every round before it: \(budgets.count) of \(requests.count)")
        let closing = budgets.last
        try require(closing?.used == NativeChatBudget.cost(requests.last ?? []) && closing?.tools == 0 && (budgets.first?.tools ?? 0) > 0
                    && requests.last?.first?.content.hasSuffix(NativeToolLoop.wrapUpInstruction) == true,
                    "the wrap-up measurement counts the instruction it adds and no tools, since it sends none")
        try require(closing?.source == .ceiling && closing?.rules == rules.utf8.count, "the wrap-up budget keeps the window's source and the rules")
    }

    static func pinned() async throws {
        try require(NativeToolResultBudget.promptRoom(32_768, nil) == 73_728, "a 32,768 token window with no output setting leaves 73,728 bytes")
        try require(NativeToolResultBudget.promptRoom(1_500, 500) == 3_000, "a 1,500 token window with 500 for the reply leaves 3,000 bytes")

        let ruled = reply()
        let kept = try await sent(NativeToolLoop(transport: ruled, registry: NativeToolRegistry(definitions: []), window: { .reported(1_500) }, outputTokens: 500)
            .refreshing { (opening, rules.utf8.count) }, ruled, long())
        try require(kept.map(\.role) == ["system", "user", "assistant", "user"], "with a rule, the oldest turn goes whole, its tool call and result with it: \(kept.map(\.role))")
        try require(kept.first?.content == opening && kept.last?.content == "What now?" && kept[1].content.hasPrefix("Second ask."),
                    "the rules, the next turn and the new message are all still there")

        let plain = reply()
        let whole = try await sent(NativeToolLoop(transport: plain, registry: NativeToolRegistry(definitions: []), window: { .reported(1_500) }, outputTokens: 500)
            .refreshing { ("Base.", 0) }, plain, [NativeChatMessage(role: "system", content: "Base.")] + long().dropFirst())
        try require(whole.count == long().count, "with no rule, nothing is dropped: \(whole.count)")

        let blind = reply()
        let unknown = try await sent(NativeToolLoop(transport: blind, registry: NativeToolRegistry(definitions: []))
            .refreshing { (opening, rules.utf8.count) }, blind, long())
        try require(unknown == long(), "with no window known, nothing is dropped")

        let tight = reply()
        var message = ""
        do {
            _ = try await sent(NativeToolLoop(transport: tight, registry: NativeToolRegistry(definitions: []), window: { .reported(60) }, outputTokens: 20)
                .refreshing { (opening, rules.utf8.count) }, tight, long())
        } catch { message = error.localizedDescription }
        try require(tight.histories.isEmpty && message == NativeRulePrompt.tooLargeMessage, "rules and a request that can't fit send nothing and say so")
    }
}
