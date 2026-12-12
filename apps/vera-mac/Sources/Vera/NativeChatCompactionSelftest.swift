import Foundation

@MainActor
enum NativeChatCompactionSelftest {
    typealias Talk = CompanionAskedWorkTransport
    typealias Harness = CompanionAskedWorkFixture.Harness

    nonisolated static let rule = "Never email my landlord."
    nonisolated static let first = "We're going with the blue cover for the garden book."
    nonisolated static let second = "The launch is in April, not March."
    nonisolated static let third = "The draft is saved as garden-book.md."

    static func require(_ value: Bool, _ message: String) throws {
        try NativeTaskFixture.require(value, message)
    }

    nonisolated static func summaryRequest(_ messages: [NativeChatMessage]) -> Bool {
        messages.first?.content == NativeChatCompactor.instruction
    }

    static func harness(summaries: CompanionTalkBox<Int>, fails: CompanionTalkBox<Bool> = CompanionTalkBox(false),
                        cutOff: CompanionTalkBox<Bool> = CompanionTalkBox(false)) throws -> Harness {
        try CompanionAskedWorkFixture.harness { user, messages, _ in
            if summaryRequest(messages) {
                summaries.value += 1
                if cutOff.value { return NativeChatStreamSnapshot(content: "Half a summ", toolCalls: [], finishReason: "length") }
                return Talk.say(fails.value ? "  " : "SUMMARY \(summaries.value)")
            }
            return Talk.say("Noted: " + user)
        }
    }

    static func chat(_ harness: Harness) throws -> String {
        harness.store.newConversation()
        guard let id = harness.store.selectedID, !harness.store.isVeraThread(id) else {
            throw NativeTaskFixture.Failure.assertion("An ordinary chat is open")
        }
        return id
    }

    static func say(_ harness: Harness, _ text: String, in id: String) async throws {
        _ = try await CompanionAskedWorkFixture.send(harness, text, conversationID: id, typed: true)
    }

    static func type(_ harness: Harness, _ text: String, in id: String) async throws {
        harness.store.select(id)
        harness.store.draft = text
        harness.store.send()
        try await NativeSessionFixture.eventually("The summary settles") { !harness.store.compactingChats.contains(id) }
    }

    static func requests(_ harness: Harness, summaries: Bool) -> [CompanionAskedWorkTransport.Record] {
        harness.transport.records.filter { summaryRequest($0.messages) == summaries }
    }

    static func run() async throws {
        try words()
        try cuts()
        try pairs()
        try await command()
        try await failure()
        try await missingMessage()
        try await companion()
        try await automatic()
        try await clearingAlone()
        try await partway()
        try await idle()
        try await idleClearing()
        try await failedCall()
        print("  chat compaction OK (the typed command summarizes an ordinary chat and sends nothing as a message, the line sits at the cut and every message stays, a second summary replaces the first, a failed summary saves nothing and says so, the summary survives reopening, a summary whose message is gone is dropped, the companion conversation has no command and no summary, a chat past its compaction point is summarized before the request, old tool results are cleared first and that alone can be enough, a reply in progress stays whole, an idle chat over half its point is summarized, a reply with a failed tool call still ends with an answer)")
    }

    static func words() throws {
        try require(NativeChatCompactor.keepWords("/compact") == "" && NativeChatCompactor.keepWords("  /Compact  ") == "",
                    "the bare command is recognized")
        try require(NativeChatCompactor.keepWords("/compact keep the budget numbers") == "keep the budget numbers",
                    "words after the command are what to keep")
        try require(NativeChatCompactor.keepWords("/compactly") == nil && NativeChatCompactor.keepWords("please /compact") == nil
                    && NativeChatCompactor.keepWords("compact") == nil, "anything else is an ordinary message")
        let policy = NativeChatCompactionPolicy.standard
        try require(policy.decide(.init(used: 100, compactRoom: 90, room: 1000)) == .init(keepTurns: 2, keepBytes: 18, leastBytes: 9)
                    && policy.decide(.init(used: 80, compactRoom: 90, room: 1000)) == nil
                    && policy.decide(.init(used: 100, compactRoom: 90, room: 1000, replying: true)) == .init(keepTurns: 1, keepBytes: 0, leastBytes: 9),
                    "past the compaction point the chat is compacted, and a reply in progress is kept whole")
        try require(policy.decide(.init(used: 850, compactRoom: nil, room: 1000)) == .init(keepTurns: 2, keepBytes: 200)
                    && policy.decide(.init(used: 849, compactRoom: nil, room: 1000)) == nil
                    && policy.decide(.init(used: 1_000_000, compactRoom: nil, room: nil)) == nil,
                    "with no point the backstop is 85 percent of the room, and an unknown window does nothing")
        let idle = Double(NativeChatCompactionPolicy.idleSeconds)
        try require(policy.decide(.init(used: 50, compactRoom: 90, room: 1000, idleSeconds: idle)) == .init(keepTurns: 1, keepBytes: 18)
                    && policy.decide(.init(used: 50, compactRoom: 90, room: 1000, idleSeconds: idle - 1)) == nil
                    && policy.decide(.init(used: 45, compactRoom: 90, room: 1000, idleSeconds: idle)) == nil
                    && policy.decide(.init(used: 500, compactRoom: 90, room: 1000, idleSeconds: idle - 1)) == nil,
                    "an idle chat over half its point is compacted, a busy or small one is left")
        let same = NativeChatBudget.measure([], window: .reported(65_536), outputTokens: nil).compactTokens
        try require(same != nil && same == NativeChatBudget.measure([], window: .reported(65_536).compacting(at: nil), outputTokens: nil).compactTokens
                    && (NativeChatBudget.measure([], window: .reported(65_536).compacting(at: 500), outputTokens: nil).compactTokens ?? 0) == 500,
                    "the point comes from the window alone, and a lower stored point wins")
    }

    static func exchange(_ text: String, size: Int = 0) -> [Message] {
        [Message(role: .user, text: text), Message(role: .assistant, text: "Reply to " + text + String(repeating: "x", count: size))]
    }

    static func cuts() throws {
        let messages = exchange("one") + exchange("two") + exchange("three") + [Message(role: .user, text: "four")]
        guard let whole = NativeChatCompactor.plan(messages: Array(messages.dropLast()), after: nil, keepTurns: 0, keepBytes: nil) else {
            throw NativeTaskFixture.Failure.assertion("the command has something to summarize")
        }
        try require(whole.summarized.count == 6 && whole.last == messages[5].id, "the command summarizes every settled message")
        guard let tight = NativeChatCompactor.plan(messages: messages, after: nil, keepTurns: 2, keepBytes: 0) else {
            throw NativeTaskFixture.Failure.assertion("a full chat has something to summarize")
        }
        try require(tight.summarized.map(\.id) == messages[..<4].map(\.id) && tight.last == messages[3].id,
                    "the current message and the exchange before it always stay")
        guard let roomy = NativeChatCompactor.plan(messages: messages, after: nil, keepTurns: 2, keepBytes: 40) else {
            throw NativeTaskFixture.Failure.assertion("a roomier chat still has something to summarize")
        }
        try require(roomy.summarized.map(\.id) == messages[..<2].map(\.id), "more recent turns stay when they fit the kept share")
        try require(NativeChatCompactor.plan(messages: messages, after: nil, keepTurns: 2, keepBytes: 1_000_000) == nil,
                    "nothing is summarized when all of it fits the kept share")
        guard let turn = NativeChatCompactor.plan(messages: messages, after: nil, keepTurns: 1, keepBytes: 0) else {
            throw NativeTaskFixture.Failure.assertion("a reply in progress can be cut at its message")
        }
        try require(turn.last == messages[5].id, "partway through a reply the cut is at the current message")
        let held = NativeChatCheckpoint(conversationID: "c", lastMessageID: messages[3].id, summary: "S", createdAt: Date())
        guard let next = NativeChatCompactor.plan(messages: messages, after: held, keepTurns: 1, keepBytes: 0) else {
            throw NativeTaskFixture.Failure.assertion("a second cut is found after the first")
        }
        try require(next.summarized.map(\.id) == messages[4..<6].map(\.id), "a second summary covers only the messages since the first")
        try require(NativeChatCompactor.plan(messages: messages, after: NativeChatCheckpoint(conversationID: "c", lastMessageID: messages[5].id,
                    summary: "S", createdAt: Date()), keepTurns: 1, keepBytes: 0) == nil, "nothing new means nothing to summarize")
        for plan in [whole, tight, roomy, turn, next] {
            let index = messages.firstIndex { $0.id == plan.last }.map { $0 + 1 } ?? 0
            try require(index == messages.count - 1 || index == messages.count || messages[index].role == .user, "the cut is always at one of his messages")
        }
    }

    static func pairs() throws {
        func used(_ id: String) -> NativeToolActivity {
            NativeToolActivity(id: id, toolID: "notes", name: "notes_lookup", title: "Read notes", round: 1,
                               request: "{}", result: String(repeating: "r", count: NativeChatCompactor.toolResultLimit + 50), state: .succeeded, confirmationRequired: false)
        }
        var messages: [Message] = []
        for index in 0..<4 {
            messages.append(Message(role: .user, text: "Look up \(index)"))
            messages.append(Message(role: .assistant, text: "Found \(index)", toolActivities: [used("call-\(index)")]))
        }
        messages.append(Message(role: .user, text: "And now?"))
        guard let plan = NativeChatCompactor.plan(messages: messages, after: nil, keepTurns: 2, keepBytes: 0) else {
            throw NativeTaskFixture.Failure.assertion("a chat with tool use has something to summarize")
        }
        let held = NativeChatCheckpoint(conversationID: "c", lastMessageID: plan.last, summary: "S", createdAt: Date())
        guard let tail = NativeChatCompactor.tail(after: held, in: messages) else { throw NativeTaskFixture.Failure.assertion("the tail follows the cut") }
        let history = NativeChatCompactor.inserting("S", into: NativeChatHistoryBuilder.build(messages: tail, systemPrompt: "System"))
        try require(history.map(\.role) == ["system", "user", "user", "assistant", "tool", "assistant", "user"]
                    && history[1].content == NativeChatCompactor.summaryLead + "\n\nS", "the request is the system prompt, the summary, then the recent messages")
        var open: Set<String> = []
        for message in history {
            for call in message.toolCalls { open.insert(call.id) }
            if message.role == "tool" {
                try require(message.toolCallID.map(open.contains) == true, "every result follows its call")
                if let id = message.toolCallID { open.remove(id) }
            }
        }
        try require(open.isEmpty, "every call has its result")
        let request = NativeChatCompactor.request(previous: "Before", history: NativeChatHistoryBuilder.build(messages: plan.summarized, systemPrompt: ""), keep: "the dates")
        try require(request.count == 2 && request[0].content == NativeChatCompactor.instruction
                    && request[1].content.contains("Summary of everything before these messages:\nBefore")
                    && request[1].content.contains("Person: Look up 0") && request[1].content.contains("Assistant used notes_lookup")
                    && request[1].content.contains("[result shortened]") && request[1].content.hasSuffix("keep this: the dates"),
                    "the summary request carries the earlier summary, the messages and what to keep")
        let through = NativeChatCompactor.clearThrough(messages)
        try require(through == "call-0", "the three newest tool results stay, and older ones are marked to clear")
        let clearedOnce = NativeChatCompactor.clearing(messages, through: through)
        let results = clearedOnce.flatMap(\.toolActivities).compactMap(\.result)
        try require(results.prefix(1) == [NativeChatCompactor.clearedResult("notes_lookup", id: "call-0")] && results.dropFirst().allSatisfy { $0.hasPrefix("rrr") }
                    && clearedOnce.map(\.text) == messages.map(\.text) && clearedOnce.flatMap(\.toolActivities).map(\.id) == messages.flatMap(\.toolActivities).map(\.id),
                    "an older result becomes one line naming the tool, and its call and every message stay")
        var several = [Message(role: .user, text: "Look up five"), Message(role: .assistant, text: "Found", toolActivities: (0..<5).map { used("many-\($0)") })]
        several.append(Message(role: .user, text: "And?"))
        let inside = NativeChatCompactor.clearing(several, through: NativeChatCompactor.clearThrough(several))
        try require(inside[1].toolActivities.map { $0.result?.hasPrefix("[The output of") == true } == [true, true, false, false, false]
                    && inside[1].toolActivities.map(\.id) == several[1].toolActivities.map(\.id),
                    "inside one reply with five results, the two oldest are cleared and the three newest stay")
        try require(NativeChatCompactor.clearing(clearedOnce, through: through) == clearedOnce && NativeChatCompactor.clearing(messages, through: nil) == messages
                    && NativeChatCompactor.clearThrough(Array(messages.suffix(5))) == nil, "clearing twice changes nothing, and three or fewer results are left alone")
        try require(NativeChatCompactor.clean("<think>hm</think>\n Kept. ") == "Kept." && NativeChatCompactor.clean(" \n") == nil,
                    "an empty summary is refused")
        try require(NativeChatCompactor.shown("## Next\nSend it.\n# **Files**\n- a.md") == "**Next**\n\nSend it.\n**Files**\n\n- a.md",
                    "headings in a summary are shown as bold lines")
    }

    static func command() async throws {
        let summaries = CompanionTalkBox(0)
        let harness = try harness(summaries: summaries)
        defer { harness.store.conversationTurnLoop?.cancel() }
        try require(harness.store.addRuleRecord(NativeRulePromptSelftest.record(rule)) != nil, "a rule saves")
        let id = try chat(harness)
        for text in [first, second, third] { try await say(harness, text, in: id) }
        let before = try harness.repository.messages(conversationID: id)
        try await type(harness, "/compact keep the cover color", in: id)
        let after = try harness.repository.messages(conversationID: id)
        let asked = requests(harness, summaries: true)
        try require(harness.store.draft.isEmpty && after.map(\.id) == before.map(\.id) && after.map(\.text) == before.map(\.text),
                    "the command is not a message and every message stays")
        try require(asked.count == 1 && asked[0].tools.isEmpty && asked[0].messages[1].content.contains(first)
                    && asked[0].messages[1].content.hasSuffix("keep this: keep the cover color"),
                    "one summary request, with no tools, holding the earlier messages and the words to keep")
        let saved = try harness.repository.chatCheckpoints()[id]
        try require(saved?.summary == "SUMMARY 1" && saved?.lastMessageID == before.last?.id && harness.store.chatCheckpoint(id)?.summary == saved?.summary
                    && harness.store.chatCheckpoint(id)?.lastMessageID == saved?.lastMessageID,
                    "the summary is saved at the cut")
        guard let conversation = harness.store.conversations.first(where: { $0.id == id }) else { throw NativeTaskFixture.Failure.assertion("the chat is open") }
        try require(harness.store.summaryAnchor(in: conversation, visible: conversation.messages) == before.last?.id && harness.store.summaryStatus(id) == nil,
                    "the line sits after the last summarized message")
        try await say(harness, "What color is the cover?", in: id)
        guard let sent = requests(harness, summaries: false).last else { throw NativeTaskFixture.Failure.assertion("the next message is sent") }
        try require(sent.messages.filter { $0.role != "system" }.map(\.content) == [NativeChatCompactor.summaryLead + "\n\nSUMMARY 1", "What color is the cover?"],
                    "the next request is the summary and the new message")
        try require(sent.messages.first?.role == "system" && sent.messages.first?.content.contains(NativeRulePrompt.header + "\n- " + rule) == true,
                    "the saved rule is still in the system prompt, word for word")
        try await type(harness, "/compact", in: id)
        let again = try harness.repository.chatCheckpoints()
        let all = try harness.repository.messages(conversationID: id)
        let second = requests(harness, summaries: true)
        try require(again.count == 1 && again[id]?.summary == "SUMMARY 2" && again[id]?.lastMessageID == all.last?.id,
                    "a second summary replaces the first, at the new cut")
        try require(second.count == 2 && second[1].messages[1].content.contains("Summary of everything before these messages:\nSUMMARY 1")
                    && second[1].messages[1].content.contains("What color is the cover?") && !second[1].messages[1].content.contains(first),
                    "it is written from the first summary and the messages since")
        try await type(harness, "/compact", in: id)
        try require(requests(harness, summaries: true).count == 2 && harness.store.summaryStatus(id) == nil, "with nothing new there is nothing to summarize")
        let reopened = ChatStore(
            nativeConfig: NativeSessionFixture.config, nativeTransport: harness.transport, repository: harness.repository,
            nativeEnabledToolIDs: [], artifactPersistenceEnabled: false)
        defer { reopened.conversationTurnLoop?.cancel() }
        try require(reopened.chatCheckpoint(id)?.summary == "SUMMARY 2", "the summary is there after reopening")
    }

    static func failure() async throws {
        let summaries = CompanionTalkBox(0)
        let fails = CompanionTalkBox(true)
        let cutOff = CompanionTalkBox(false)
        let harness = try harness(summaries: summaries, fails: fails, cutOff: cutOff)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness)
        try await say(harness, first, in: id)
        try await type(harness, "/compact", in: id)
        try require(try harness.repository.chatCheckpoints().isEmpty && harness.store.chatCheckpoint(id) == nil, "an empty summary saves nothing")
        try require(harness.store.summaryStatus(id)?.text == NativeChatCompactor.failed && harness.store.summaryStatus(id)?.working == false,
                    "he is told it couldn't be summarized")
        harness.store.draft = second
        harness.store.send()
        try require(harness.store.summaryStatus(id) == nil, "the line clears when he sends a message")
        try await NativeSessionFixture.eventually("The reply arrives") {
            (try? harness.repository.messages(conversationID: id))?.last.map { $0.role == .assistant && $0.state == .complete && $0.text == "Noted: " + second } == true
        }
        fails.value = false
        try await type(harness, "/compact", in: id)
        try require(try harness.repository.chatCheckpoints()[id]?.summary == "SUMMARY 2", "trying again works")
        cutOff.value = true
        try await say(harness, third, in: id)
        try await type(harness, "/compact", in: id)
        try require(try harness.repository.chatCheckpoints()[id]?.summary == "SUMMARY 2" && harness.store.summaryStatus(id)?.text == NativeChatCompactor.failed,
                    "a summary cut off at the output limit is not saved, and the earlier one stays")
    }

    static func missingMessage() async throws {
        let summaries = CompanionTalkBox(0)
        let harness = try harness(summaries: summaries)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness)
        try await say(harness, first, in: id)
        try harness.repository.saveChatCheckpoint(NativeChatCheckpoint(conversationID: id, lastMessageID: UUID(), summary: "STALE", createdAt: Date()))
        harness.store.loadChatCheckpoints()
        try await say(harness, second, in: id)
        guard let sent = requests(harness, summaries: false).last else { throw NativeTaskFixture.Failure.assertion("the message is sent") }
        try require(!sent.messages.contains { $0.content.contains("STALE") } && sent.messages.contains { $0.content == first },
                    "a summary whose message is gone is not sent, and the messages are")
        try require(try harness.repository.chatCheckpoints().isEmpty && harness.store.chatCheckpoint(id) == nil, "and it is discarded")
    }

    static func companion() async throws {
        let summaries = CompanionTalkBox(0)
        let harness = try harness(summaries: summaries)
        defer { harness.store.conversationTurnLoop?.cancel() }
        try await say(harness, first, in: harness.threadID)
        harness.store.select(harness.threadID)
        harness.store.draft = "/compact"
        harness.store.send()
        try await NativeSessionFixture.eventually("The companion answers the typed text") {
            (try? harness.repository.messages(conversationID: harness.threadID))?.last.map { $0.role == .assistant && $0.state == .complete } == true
                && (try? harness.repository.messages(conversationID: harness.threadID))?.contains { $0.role == .user && $0.text == "/compact" } == true
        }
        try require(summaries.value == 0 && (try harness.repository.chatCheckpoints()).isEmpty && harness.store.summaryStatus(harness.threadID) == nil,
                    "in the companion conversation the text is an ordinary message and nothing is summarized")
        guard let last = try harness.repository.messages(conversationID: harness.threadID).last else { throw NativeTaskFixture.Failure.assertion("the companion has messages") }
        try harness.repository.saveChatCheckpoint(NativeChatCheckpoint(conversationID: harness.threadID, lastMessageID: last.id, summary: "FORCED", createdAt: Date()))
        harness.store.loadChatCheckpoints()
        guard let conversation = harness.store.conversations.first(where: { $0.id == harness.threadID }) else { throw NativeTaskFixture.Failure.assertion("the companion conversation is open") }
        try require(harness.store.summaryAnchor(in: conversation, visible: conversation.messages) == nil && harness.store.summaryStatus(harness.threadID) == nil,
                    "the companion conversation never shows the line")
        try await say(harness, second, in: harness.threadID)
        guard let sent = requests(harness, summaries: false).last else { throw NativeTaskFixture.Failure.assertion("the companion message is sent") }
        try require(sent.messages.contains { $0.content == NativeChatCompactor.summaryMessage(NativeCompanionCompaction.summary("FORCED")).content }
                    && !sent.messages.contains { $0.role == "user" && $0.content.contains(first) },
                    "and its next request carries the saved summary, told to stay unmentioned, in place of the summarized messages")
    }

    nonisolated static let lookupName = "records_lookup"
    nonisolated static let lookupID = "records"
    nonisolated static let brokenName = "ledger_lookup"
    nonisolated static let brokenID = "ledger"

    nonisolated static func results(after messages: [NativeChatMessage]) -> Int {
        guard let asked = messages.lastIndex(where: { $0.role == "user" }) else { return 0 }
        return messages[(asked + 1)...].filter { $0.role == "tool" }.count
    }

    static func sized(summaries: CompanionTalkBox<Int>, size: CompanionTalkBox<Int>) throws -> Harness {
        let repository = try LocalChatRepository(inMemory: true)
        let transport = CompanionAskedWorkTransport { user, messages, _ in
            if summaryRequest(messages) {
                summaries.value += 1
                return Talk.say("SUMMARY \(summaries.value)")
            }
            if user.hasPrefix("Check three") {
                if results(after: messages) < 3 {
                    return Talk.hand([Talk.call(lookupName, [:]), Talk.call(brokenName, [:]), Talk.call(lookupName, [:])])
                }
                return Talk.say("Two of the three came back. The third lookup failed.")
            }
            let wanted = user.hasPrefix("Look twice") ? 2 : user.hasPrefix("Look") ? 1 : 0
            if results(after: messages) < wanted { return Talk.hand([Talk.call(lookupName, [:])]) }
            return Talk.say("Noted.")
        }
        let lookup = NativeToolDefinition(id: lookupID, name: lookupName, title: "Read records",
            description: "Read the garden records", parameters: .object(["type": .string("object")]),
            confirmation: .none, timeout: .seconds(10), effect: .read, isAvailable: { true },
            execute: { _ in .object(["page": .string(String(repeating: "r", count: size.value))]) })
        let broken = NativeToolDefinition(id: brokenID, name: brokenName, title: "Read the ledger",
            description: "Read the garden ledger", parameters: .object(["type": .string("object")]),
            confirmation: .none, timeout: .seconds(10), effect: .read, isAvailable: { true },
            execute: { _ in throw NativeChatClient.ClientError.server("The ledger could not be reached.") })
        let config = NativeChatConfig(baseURL: NativeSessionFixture.config.baseURL, apiKey: nil, model: NativeSessionFixture.config.model,
            chatTemplateKwargs: nil, options: NativeChatRequestOptions(topLevel: [], kwargs: [], streamingOverride: nil, contextCeiling: 40_000))
        let store = ChatStore(nativeConfig: config, nativeTransport: transport, repository: repository,
            nativeEnabledToolIDs: [lookupID, brokenID], nativeToolRegistry: NativeToolRegistry(definitions: [lookup, broken]), artifactPersistenceEnabled: false)
        return Harness(store: store, repository: repository, transport: transport, threadID: "", posts: NativeChatRulesCounter())
    }

    static func opened(_ harness: Harness) async throws -> (id: String, point: Int, spare: Int) {
        let id = try chat(harness)
        try await say(harness, "Hello.", in: id)
        try await NativeSessionFixture.eventually("The first request is measured") { harness.store.lastChatBudgets[id]?.compactRoom != nil }
        guard let budget = harness.store.lastChatBudgets[id], let point = budget.compactRoom, point - budget.used > 4_000 else {
            throw NativeTaskFixture.Failure.assertion("The chat has a compaction point with room under it: \(String(describing: harness.store.lastChatBudgets[id]))")
        }
        return (id, point, point - budget.used)
    }

    static func cost(_ record: CompanionAskedWorkTransport.Record) -> Int {
        NativeChatBudget.cost(record.messages) + NativeChatBudget.cost(record.tools)
    }

    static func automatic() async throws {
        let summaries = CompanionTalkBox(0)
        let harness = try sized(summaries: summaries, size: CompanionTalkBox(10))
        defer { harness.store.conversationTurnLoop?.cancel() }
        let chat = try await opened(harness)
        let texts = ["a", "b", "c"].map { String(repeating: $0, count: chat.spare * 2 / 5) }
        try await say(harness, texts[0], in: chat.id)
        try await say(harness, texts[1], in: chat.id)
        try require(summaries.value == 0 && harness.store.chatCheckpoint(chat.id) == nil, "under the point nothing is summarized")
        try await say(harness, texts[2], in: chat.id)
        let stored = try harness.repository.messages(conversationID: chat.id)
        guard let sent = requests(harness, summaries: false).last, let first = stored.firstIndex(where: { $0.text == texts[0] }) else {
            throw NativeTaskFixture.Failure.assertion("the third message is sent")
        }
        try require(summaries.value == 1 && harness.store.chatCheckpoint(chat.id)?.lastMessageID == stored[first + 1].id
                    && (try harness.repository.chatCheckpoints()[chat.id]) != nil,
                    "past the point the chat is summarized before the request, up to the exchange before the last one")
        try require(sent.messages.contains { $0.content == NativeChatCompactor.summaryLead + "\n\nSUMMARY 1" }
                    && sent.messages.contains { $0.content == texts[1] } && sent.messages.contains { $0.content == texts[2] }
                    && !sent.messages.contains { $0.content == texts[0] } && cost(sent) <= chat.point,
                    "the request holds the summary and the recent messages word for word, and is under the point: \(cost(sent)) of \(chat.point)")
        try require(stored.contains { $0.text == texts[0] } && stored.last?.text == "Noted." && stored.last?.state == .complete,
                    "every message stays and the reply arrives")
    }

    static func clearingAlone() async throws {
        let summaries = CompanionTalkBox(0)
        let size = CompanionTalkBox(10)
        let harness = try sized(summaries: summaries, size: size)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let chat = try await opened(harness)
        size.value = chat.spare / 4
        for index in 1...5 { try await say(harness, "Look up \(index)", in: chat.id) }
        try await say(harness, "And now?", in: chat.id)
        guard let sent = requests(harness, summaries: false).last else { throw NativeTaskFixture.Failure.assertion("the last message is sent") }
        let results = sent.messages.filter { $0.role == "tool" }.map(\.content)
        let lines = sent.messages.filter { $0.role == "tool" }.map { NativeChatCompactor.clearedResult(lookupName, id: $0.toolCallID ?? "") }
        try require(summaries.value == 0 && harness.store.chatCheckpoint(chat.id) == nil && (try harness.repository.chatCheckpoints()).isEmpty,
                    "a chat over its point only because of old tool results is not summarized")
        try require(results.count == 5 && Array(results.prefix(2)) == Array(lines.prefix(2))
                    && results.suffix(3).allSatisfy { $0.count > size.value } && cost(sent) <= chat.point,
                    "the older results are one line each, the three newest are whole, and the request is under the point: \(results.map(\.count)) \(cost(sent)) of \(chat.point)")
        let calls = sent.messages.flatMap(\.toolCalls).map(\.id)
        try require(calls.count == 5 && sent.messages.filter { $0.role == "tool" }.compactMap(\.toolCallID) == calls, "every result still follows its call")
        let stored = try harness.repository.messages(conversationID: chat.id)
        guard let conversation = harness.store.conversations.first(where: { $0.id == chat.id }) else { throw NativeTaskFixture.Failure.assertion("the chat is open") }
        try require(stored.flatMap(\.toolActivities).compactMap(\.result).allSatisfy { $0.count > size.value }
                    && harness.store.summaryAnchor(in: conversation, visible: conversation.messages) == nil
                    && (try harness.repository.chatClearedResults()[chat.id]) != nil,
                    "nothing is cleared from the saved conversation, no line is shown, and the clearing is remembered")
    }

    static func partway() async throws {
        let summaries = CompanionTalkBox(0)
        let size = CompanionTalkBox(10)
        let harness = try sized(summaries: summaries, size: size)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let chat = try await opened(harness)
        let earlier = String(repeating: "e", count: chat.spare / 2)
        try await say(harness, earlier, in: chat.id)
        size.value = chat.spare / 3
        try await say(harness, "Look twice", in: chat.id)
        guard let sent = requests(harness, summaries: false).last else { throw NativeTaskFixture.Failure.assertion("the reply's last request is sent") }
        let results = sent.messages.filter { $0.role == "tool" }
        try require(summaries.value == 1 && harness.store.chatCheckpoint(chat.id) != nil, "tool results partway through a reply can push it past the point")
        try require(results.count == 2 && results.allSatisfy { $0.content.count > size.value } && sent.messages.flatMap(\.toolCalls).count == 2
                    && sent.messages.contains { $0.content == "Look twice" } && !sent.messages.contains { $0.content == earlier }
                    && sent.messages.contains { $0.content.hasPrefix(NativeChatCompactor.summaryLead) },
                    "the current reply's calls and results stay word for word and the earlier messages are summarized")
        let stored = try harness.repository.messages(conversationID: chat.id)
        try require(stored.last?.text == "Noted." && stored.last?.state == .complete && stored.last?.toolActivities.count == 2, "the reply still arrives")
    }

    static func idle() async throws {
        let summaries = CompanionTalkBox(0)
        let harness = try sized(summaries: summaries, size: CompanionTalkBox(10))
        defer { harness.store.conversationTurnLoop?.cancel() }
        let chat = try await opened(harness)
        harness.store.compactIdleChats(now: Date().addingTimeInterval(Double(NativeChatCompactionPolicy.idleSeconds) + 60))
        try require(!harness.store.compactingChats.contains(chat.id) && summaries.value == 0, "an idle chat well under its point is left alone")
        try await say(harness, String(repeating: "i", count: chat.spare * 3 / 5), in: chat.id)
        try await say(harness, "One more.", in: chat.id)
        try await NativeSessionFixture.eventually("The last request is measured") { (harness.store.lastChatBudgets[chat.id]?.used ?? 0) * 2 > chat.point }
        harness.store.compactIdleChats()
        try require(!harness.store.compactingChats.contains(chat.id) && summaries.value == 0, "a chat used a moment ago is left alone")
        let before = try harness.repository.messages(conversationID: chat.id)
        harness.store.compactIdleChats(now: Date().addingTimeInterval(Double(NativeChatCompactionPolicy.idleSeconds) + 60))
        try await NativeSessionFixture.eventually("The idle summary settles") { !harness.store.compactingChats.contains(chat.id) && summaries.value == 1 }
        let after = try harness.repository.messages(conversationID: chat.id)
        try require(harness.store.chatCheckpoint(chat.id)?.summary == "SUMMARY 1" && after.map(\.id) == before.map(\.id)
                    && harness.store.summaryStatus(chat.id) == nil,
                    "a chat idle past the limit and over half its point is summarized with no message sent")
    }

    static func idleClearing() async throws {
        let summaries = CompanionTalkBox(0)
        let size = CompanionTalkBox(10)
        let harness = try sized(summaries: summaries, size: size)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let chat = try await opened(harness)
        try require(chat.spare * 2 - chat.point > 7_000, "the fixed part of the request is under half the point: \(chat.spare) of \(chat.point)")
        size.value = (chat.spare * 2 - chat.point) / 7
        for index in 1...4 { try await say(harness, "Look up \(index)", in: chat.id) }
        try await say(harness, "One more.", in: chat.id)
        try await NativeSessionFixture.eventually("The last request is measured") { (harness.store.lastChatBudgets[chat.id]?.used ?? 0) * 2 > chat.point }
        try require(summaries.value == 0 && harness.store.chatClearedResults[chat.id] == nil, "under the point nothing is cleared or summarized while the chat is in use")
        harness.store.compactIdleChats(now: Date().addingTimeInterval(Double(NativeChatCompactionPolicy.idleSeconds) + 60))
        try await Task.sleep(for: .milliseconds(200))
        try require(harness.store.chatClearedResults[chat.id] != nil && summaries.value == 0 && !harness.store.compactingChats.contains(chat.id)
                    && harness.store.chatCheckpoint(chat.id) == nil,
                    "an idle chat that clearing alone brings under half its point is not summarized")
    }

    static func failedCall() async throws {
        for large in [false, true] {
            let summaries = CompanionTalkBox(0)
            let size = CompanionTalkBox(10)
            let harness = try sized(summaries: summaries, size: size)
            defer { harness.store.conversationTurnLoop?.cancel() }
            let chat = try await opened(harness)
            if large {
                try await say(harness, String(repeating: "e", count: chat.spare / 2), in: chat.id)
                size.value = chat.spare / 3
            }
            try await say(harness, "Check three things for me.", in: chat.id)
            guard let reply = try harness.repository.messages(conversationID: chat.id).last else { throw NativeTaskFixture.Failure.assertion("the reply is saved") }
            try require(reply.role == .assistant && reply.state == .complete && reply.failure == nil
                        && reply.text == "Two of the three came back. The third lookup failed.",
                        "a reply whose tool call failed still finishes with an answer (\(large ? "past" : "under") the point): \(reply.text) \(String(describing: reply.failure))")
            try require(reply.toolActivities.count == 3 && reply.toolActivities.filter { $0.state == .failed }.count == 1
                        && reply.toolActivities.filter { $0.state == .succeeded }.count == 2,
                        "two calls ran and one failed: \(reply.toolActivities.map(\.state))")
            try require((summaries.value == 1) == large, "and it was summarized partway only when it passed the point: \(summaries.value)")
            guard let sent = requests(harness, summaries: false).last else { throw NativeTaskFixture.Failure.assertion("the closing request is sent") }
            try require(sent.messages.filter { $0.role == "tool" }.count == 3 && sent.messages.flatMap(\.toolCalls).count == 3,
                        "the model saw all three results, the failed one included")
        }
    }
}
