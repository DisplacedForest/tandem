import Foundation

@MainActor
enum NativeCompanionCompactionSelftest {
    typealias Talk = CompanionAskedWorkTransport
    typealias Harness = CompanionAskedWorkFixture.Harness

    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Companion compaction: " + message) }
    }

    static func run() async throws {
        try numbers()
        try hidden()
        try await beforeSend()
        try await idle()
    }

    static func harness(summaries: CompanionTalkBox<Int>, fails: CompanionTalkBox<Bool> = CompanionTalkBox(false)) throws -> Harness {
        let repository = try LocalChatRepository(inMemory: true)
        let transport = CompanionAskedWorkTransport { _, messages, _ in
            if NativeChatCompactionSelftest.summaryRequest(messages) {
                summaries.value += 1
                return Talk.say(fails.value ? "  " : "SUMMARY \(summaries.value)")
            }
            return Talk.say("Noted.")
        }
        let config = NativeChatConfig(baseURL: NativeSessionFixture.config.baseURL, apiKey: nil, model: NativeSessionFixture.config.model,
            chatTemplateKwargs: nil, options: NativeChatRequestOptions(topLevel: [], kwargs: [], streamingOverride: nil, contextCeiling: 200_000))
        let store = ChatStore(nativeConfig: config, nativeTransport: transport, repository: repository, artifactPersistenceEnabled: false)
        store.loadDotProfile()
        store.skipDotSetup()
        store.ensureVeraThread()
        guard let thread = store.veraThreadID else { throw NativeTaskFixture.Failure.assertion("The companion conversation exists") }
        return Harness(store: store, repository: repository, transport: transport, threadID: thread, posts: NativeChatRulesCounter())
    }

    static func say(_ harness: Harness, _ text: String) async throws {
        _ = try await CompanionAskedWorkFixture.send(harness, text, typed: true)
    }

    static func requests(_ harness: Harness) -> [CompanionAskedWorkTransport.Record] {
        harness.transport.records.filter { !NativeChatCompactionSelftest.summaryRequest($0.messages) }
    }

    static func opened(_ harness: Harness) async throws -> (point: Int, spare: Int) {
        let thread = harness.threadID
        try await say(harness, "Hello.")
        try await NativeSessionFixture.eventually("The first companion request is measured") { harness.store.lastChatBudgets[thread]?.compactRoom != nil }
        guard let budget = harness.store.lastChatBudgets[thread], let point = harness.store.compactRoom(budget, conversationID: thread), point - budget.used > 4_000 else {
            throw NativeTaskFixture.Failure.assertion("The companion conversation has a point with room under it: \(String(describing: harness.store.lastChatBudgets[thread]))")
        }
        return (point, point - budget.used)
    }

    static func numbers() throws {
        let messages = [NativeChatMessage(role: "user", content: "Hi")]
        let budget = NativeChatBudget.measure(messages, window: .reported(131_072), outputTokens: nil)
        try require(budget.compactRoom == 72_000 && NativeCompanionCompaction.room(budget) == 36_000 && NativeCompanionCompaction.room(budget, divisor: 3) == 24_000,
                    "the companion's point is the ordinary default halved, as one number that can be changed")
        let chosen = NativeChatBudget.measure(messages, window: .reported(131_072), outputTokens: nil, compactAt: 64_000)
        try require(chosen.compactRoom == 192_000 && NativeCompanionCompaction.room(chosen) == 36_000, "the Compact at choice does not move the companion's point")
        try require(NativeCompanionCompaction.room(NativeChatBudget.measure(messages, window: nil, outputTokens: nil)) == nil, "with no window known the companion has no point")
        let said = [Message(role: .user, text: "The blue cover, please."), Message(role: .assistant, text: "Blue it is."), Message(role: .user, text: "Thanks.")]
        let reacted = NativeCompanionCompaction.reactions(said, marks: [said[1].id: ["👍"], said[2].id: []]) ?? ""
        try require(reacted.hasPrefix(NativeCompanionCompaction.reactionsLead) && reacted.contains("You wrote \"Blue it is.\"") && reacted.contains(MessageReplyCopy.reactionLine(["👍"]))
                    && !reacted.contains("Thanks.") && NativeCompanionCompaction.reactions(said, marks: [:]) == nil,
                    "a reaction on a summarized message is carried with what it was put on, and with none there is nothing to carry")
        let many = (0..<14).map { Message(role: .assistant, text: "Answer \($0).") }
        var given: [UUID: [String]] = [:]
        var times: [UUID: Double] = [:]
        for (index, message) in many.enumerated() {
            given[message.id] = ["👍"]
            times[message.id] = Double(index)
        }
        times[many[0].id] = 100
        let capped = NativeCompanionCompaction.reactions(many, marks: given, latest: times) ?? ""
        try require(capped.contains("\"Answer 0.\"") && capped.contains("\"Answer 13.\"") && !capped.contains("\"Answer 1.\"")
                    && capped.components(separatedBy: "\n").count == NativeCompanionCompaction.reactionLimit + 1,
                    "when there are many, the newest reactions are the ones carried, so a fresh reaction on an old message is never crowded out")
        try require(NativeCompanionCompaction.summary("S", reactions: reacted) == NativeCompanionCompaction.quiet + "\n\nS\n\n" + reacted, "reactions follow the summary")
        try require(NativeCompanionCompaction.summary("S") == NativeCompanionCompaction.quiet + "\n\nS" && !NativeCompanionCompaction.quiet.contains("\u{2014}"),
                    "the summary the model sees opens with the line telling it not to mention the summarizing")
    }

    static func hidden() throws {
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: try LocalChatRepository(inMemory: true))
        store.ensureVeraThread()
        guard let thread = store.veraThreadID else { throw NativeTaskFixture.Failure.assertion("The companion conversation exists") }
        var messages: [Message] = []
        for (index, text) in ["Good morning.", "Morning.", "What's on today?", "Two things.", "And tomorrow?"].enumerated() {
            messages.append(Message(role: index % 2 == 0 ? .user : .assistant, text: text))
        }
        if let index = store.conversations.firstIndex(where: { $0.id == thread }) { store.conversations[index].messages = messages }
        store.conversations.append(Conversation(id: "garden", title: "Garden", messages: messages, updatedAt: Date()))
        for id in [thread, "garden"] {
            store.chatCheckpoints[id] = NativeChatCheckpoint(conversationID: id, lastMessageID: messages[1].id, summary: "Earlier talk.", createdAt: Date())
        }
        guard let companion = store.conversations.first(where: { $0.id == thread }), let ordinary = store.conversations.first(where: { $0.id == "garden" }) else {
            throw NativeTaskFixture.Failure.assertion("Both conversations exist")
        }
        try require(store.summaryAnchor(in: companion, visible: messages) == nil && store.summaryAnchor(in: ordinary, visible: messages) == messages[1].id,
                    "the marker has nowhere to sit in the companion conversation, and still sits in an ordinary chat")
        store.compactingChats.insert(thread)
        store.compactingChats.insert("garden")
        try require(store.summaryStatus(thread) == nil && store.summaryStatus("garden") != nil, "no summarizing line is offered for the companion conversation")
        store.compactingChats = []
        let quiet = store.summarizedRequest(messages, conversationID: thread)
        let plain = store.summarizedRequest(messages, conversationID: "garden")
        try require(quiet.messages.map(\.id) == messages.dropFirst(2).map(\.id) && quiet.summary == NativeCompanionCompaction.quiet + "\n\nEarlier talk.",
                    "the companion's request is the summary, told to stay unmentioned, then the recent messages")
        try require(plain.summary == "Earlier talk." && plain.messages.map(\.id) == quiet.messages.map(\.id), "an ordinary chat's summary is unchanged")
        try require(store.compactChat(thread, keep: nil) == nil && store.compactionFailures.isEmpty, "a person can't start a summary in the companion conversation, and nothing is recorded as failed")
        let budget = NativeChatBudget.measure([NativeChatMessage(role: "user", content: "Hi")], window: .reported(131_072), outputTokens: nil)
        store.compactAt = 64_000
        store.noteChatBudget(budget, conversationID: thread)
        store.noteChatBudget(budget, conversationID: "garden")
        try require(store.chatBudgets[thread] == nil && store.chatBudgets["garden"] != nil && store.lastChatBudgets[thread]?.compactRoom == 72_000
                    && store.compactRoom(budget, conversationID: thread) == 36_000 && store.compactRoom(store.lastChatBudgets["garden"] ?? budget, conversationID: "garden") == 192_000,
                    "the companion gets no ring, keeps a measurement for the idle check, and its point ignores the Compact at choice")
        store.selectedID = thread
        try require(store.contextReading == nil, "no panel for the companion conversation")
    }

    static func beforeSend() async throws {
        let summaries = CompanionTalkBox(0)
        let harness = try harness(summaries: summaries)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let thread = harness.threadID
        let chat = try await opened(harness)
        try require(summaries.value == 0 && harness.store.chatCheckpoint(thread) == nil, "under its point the companion conversation is not summarized")
        let texts = ["a", "b", "c"].map { String(repeating: $0, count: chat.spare * 2 / 5) }
        try await say(harness, texts[0])
        try await say(harness, texts[0])
        try await say(harness, texts[1])
        try await say(harness, texts[2])
        let stored = try harness.repository.messages(conversationID: thread)
        guard let sent = requests(harness).last else { throw NativeTaskFixture.Failure.assertion("the message is sent") }
        let made = summaries.value
        try require(made >= 1 && harness.store.chatCheckpoint(thread)?.summary == "SUMMARY \(made)" && (try harness.repository.chatCheckpoints()[thread]) != nil,
                    "past its point the companion conversation is summarized before the request: \(made)")
        let lead = NativeChatCompactor.summaryMessage(NativeCompanionCompaction.summary("SUMMARY \(made)")).content
        let asked = stored.filter { $0.role == .user }.count
        try require(sent.messages.first?.role == "system" && sent.messages.contains { $0.content == lead } && sent.messages.contains { $0.content.contains(texts[2]) }
                    && sent.messages.filter { $0.role == "user" }.count - 1 < asked,
                    "the request is the instructions, the summary with its quiet line, then the recent messages")
        try require(NativeChatBudget.cost(sent.messages) + NativeChatBudget.cost(sent.tools) <= chat.point, "and it is under the companion's point")
        guard let conversation = harness.store.conversations.first(where: { $0.id == thread }) else { throw NativeTaskFixture.Failure.assertion("the companion conversation is open") }
        try require(harness.store.summaryAnchor(in: conversation, visible: conversation.messages) == nil && harness.store.summaryStatus(thread) == nil
                    && harness.store.chatBudgets[thread] == nil && harness.store.compactionFailures.isEmpty
                    && !harness.store.turnStatuses.values.contains(NativeChatCompactor.working),
                    "nothing about it is on screen: no marker, no line, no ring")
        try require(stored.contains { $0.text == texts[0] } && stored.last?.state == .complete && !stored.contains { $0.text.contains("SUMMARY") },
                    "every message stays in the store, the reply arrives, and the summary is never a message")

        let failing = CompanionTalkBox(0)
        let fails = CompanionTalkBox(true)
        let broken = try self.harness(summaries: failing, fails: fails)
        defer { broken.store.conversationTurnLoop?.cancel() }
        let room = try await opened(broken)
        let big = String(repeating: "d", count: room.spare * 2 / 5)
        for _ in 0..<4 { _ = try await CompanionAskedWorkFixture.send(broken, big, typed: true) }
        let after = try broken.repository.messages(conversationID: broken.threadID)
        try require(failing.value >= 1 && broken.store.chatCheckpoint(broken.threadID) == nil && after.last?.state == .complete
                    && broken.store.compactionFailures.isEmpty && broken.store.summaryStatus(broken.threadID) == nil,
                    "a summary that fails is shown nowhere, and the conversation carries on with what it had")
    }

    static func idle() async throws {
        let summaries = CompanionTalkBox(0)
        let harness = try harness(summaries: summaries)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let thread = harness.threadID
        let chat = try await opened(harness)
        try await say(harness, String(repeating: "i", count: chat.spare * 3 / 5))
        try await say(harness, "One more.")
        try await NativeSessionFixture.eventually("The last companion request is measured") { (harness.store.lastChatBudgets[thread]?.used ?? 0) * 2 > chat.point }
        harness.store.compactIdleChats()
        try require(summaries.value == 0, "a companion conversation used a moment ago is left alone")
        let before = try harness.repository.messages(conversationID: thread)
        harness.store.compactIdleChats(now: Date().addingTimeInterval(Double(NativeChatCompactionPolicy.idleSeconds) + 60))
        try await NativeSessionFixture.eventually("The companion's idle summary settles") { !harness.store.compactingChats.contains(thread) && summaries.value == 1 }
        let after = try harness.repository.messages(conversationID: thread)
        try require(harness.store.chatCheckpoint(thread)?.summary == "SUMMARY 1" && after.map(\.id) == before.map(\.id) && harness.store.summaryStatus(thread) == nil,
                    "a companion conversation idle past the limit and over half its point is summarized with no message sent and nothing shown")
    }
}
