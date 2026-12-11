import Foundation

@MainActor
enum NativeChatLookBackSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Look back: " + message) }
    }

    static let shelf = "The seed packets are on shelf B3, behind the watering cans, in the tin marked 1987."

    static func activity(_ id: String, result: String) -> NativeToolActivity {
        NativeToolActivity(id: id, toolID: "shelf", name: "shelf_lookup", title: "Look up a shelf", round: 1, request: "{}", result: result,
                           state: .succeeded, confirmationRequired: false)
    }

    static func chat() -> [Message] {
        var found = Message(role: .assistant, text: "I looked it up.")
        found.toolActivities = [activity("call-shelf", result: shelf)]
        var long = Message(role: .assistant, text: "Here is the inventory.")
        long.toolActivities = [activity("call-long", result: String(repeating: "Row of beans. ", count: 1_200))]
        return [
            Message(role: .user, text: "Where are the seed packets kept?"),
            found,
            Message(role: .user, text: "Never water the ferns on a Sunday."),
            Message(role: .assistant, text: "Understood, I won't water the ferns on a Sunday."),
            Message(role: .user, text: "List the whole inventory."),
            long,
            Message(role: .user, text: "The greenhouse key hangs by the back door."),
            Message(role: .assistant, text: "Noted, by the back door."),
            Message(role: .user, text: "What now?"),
        ]
    }

    static func rule(_ message: Message, status: NativeRuleStatus, conversation: String = "garden") -> NativeRuleRecord {
        var record = NativeRulePromptSelftest.record("Never water the ferns on a Sunday.", status: status)
        record.originConversationID = conversation
        record.originMessageID = message.id.uuidString
        return record
    }

    static func run() async throws {
        try references()
        try places()
        try searching()
        try rules()
        try await tool()
        try offered()
    }

    static func references() throws {
        let messages = chat()
        let source = NativeChatLookBack.Source(messages: messages, summarizedThrough: messages[5].id)
        let exact = NativeChatLookBack.original(source, reference: "call-shelf")
        try require(exact.hasSuffix(shelf) && exact.contains("as it was first received") && exact.contains(NativeChatLookBack.untrusted),
                    "a cleared output's reference returns the stored output exactly as it was first received, marked as untrusted data")
        try require(NativeChatLookBack.original(source, reference: " call-shelf. ") == exact, "the reference is read the way the placeholder writes it")
        let long = NativeChatLookBack.original(source, reference: "call-long")
        try require(long.utf8.count <= NativeChatLookBack.callBytes + 64 && long.hasSuffix("[The rest was left out to save room.]"), "a very long output is capped and says so")
        let summary = NativeChatLookBack.original(source, reference: "summary")
        try require(summary.hasPrefix("[place 1] Person: Where are the seed packets kept?") && summary.contains("[place 2] Assistant: Used shelf_lookup."),
                    "the summary's reference returns the messages the summary replaced, from the start")
        try require(NativeChatLookBack.original(source, reference: "call-from-another-chat") == NativeChatLookBack.notFound
                    && NativeChatLookBack.original(source, reference: "  ") == NativeChatLookBack.notFound
                    && NativeChatLookBack.original(NativeChatLookBack.Source(messages: messages, summarizedThrough: nil), reference: "summary") == NativeChatLookBack.notFound,
                    "a reference that isn't in this conversation returns a plain not found and no text")
    }

    static func places() throws {
        let messages = chat()
        let source = NativeChatLookBack.Source(messages: messages, summarizedThrough: messages[5].id)
        let read = NativeChatLookBack.read(source, from: 7)
        try require(read.hasPrefix("[place 7] Person: The greenhouse key hangs by the back door.") && read.contains("[place 8] Assistant: Noted, by the back door."),
                    "a place number reads on from that message")
        try require(NativeChatLookBack.read(source, from: 7) == read && NativeChatLookBack.read(NativeChatLookBack.Source(messages: chatCopy(messages), summarizedThrough: messages[5].id), from: 7) == read,
                    "a place returns the same stretch every time, and after the conversation is loaded again")
        let small = NativeChatLookBack.read(source, from: 1, limit: 200)
        try require(small.utf8.count <= 260 && small.contains("More from place"), "a stretch never exceeds its cap and says where to read on: \(small.utf8.count)")
        try require(NativeChatLookBack.read(source, from: 0) == NativeChatLookBack.notFound && NativeChatLookBack.read(source, from: 99) == NativeChatLookBack.notFound,
                    "a place that doesn't exist is not found")
    }

    static func chatCopy(_ messages: [Message]) -> [Message] {
        messages.map { message in
            var copy = Message(role: message.role, text: message.text)
            copy.id = message.id
            copy.toolActivities = message.toolActivities
            return copy
        }
    }

    static func searching() throws {
        let messages = chat()
        let source = NativeChatLookBack.Source(messages: messages, summarizedThrough: messages[5].id)
        let found = NativeChatLookBack.search(source, for: "watering cans tin")
        try require(found.contains("[place 2]") && found.contains("shelf B3"), "words that only appear in a cleared tool output are found, with their place: \(found)")
        try require(NativeChatLookBack.search(source, for: "greenhouse key") == NativeChatLookBack.notFound,
                    "search covers the summarized part, not what the model can still see")
        try require(NativeChatLookBack.search(source, for: "zebra") == NativeChatLookBack.notFound && NativeChatLookBack.search(source, for: " ? ") == NativeChatLookBack.notFound,
                    "words that aren't there are not found")
        let cleared = NativeChatLookBack.Source(messages: messages, summarizedThrough: nil)
        try require(NativeChatLookBack.search(cleared, for: "greenhouse key").contains("[place 7]"), "with tool outputs cleared and no summary, search covers the conversation")
    }

    static func rules() throws {
        let messages = chat()
        let removed = NativeChatLookBack.Source(messages: messages, summarizedThrough: messages[5].id, rules: [rule(messages[2], status: .revoked)], conversationID: "garden")
        let read = NativeChatLookBack.read(removed, from: 1)
        try require(read.contains("[place 3] " + NativeChatLookBack.withdrawn) && !read.contains("ferns") && !read.contains("[place 4]"),
                    "a removed rule's message and its acknowledgment come back as one placeholder saying it was withdrawn")
        try require(NativeChatLookBack.search(removed, for: "ferns Sunday") == NativeChatLookBack.notFound, "and searching can't bring the removed rule back either")
        let active = NativeChatLookBack.Source(messages: messages, summarizedThrough: messages[5].id, rules: [rule(messages[2], status: .active)], conversationID: "garden")
        let kept = NativeChatLookBack.read(active, from: 1)
        try require(kept.contains("[place 3] " + NativeChatLookBack.ruleSet) && !kept.contains("ferns"), "a rule still in force comes back as a placeholder too, since the rules live in the system prompt")
        let both = NativeChatLookBack.Source(messages: messages, summarizedThrough: messages[5].id,
                                             rules: [rule(messages[2], status: .revoked), rule(messages[2], status: .active)], conversationID: "garden")
        try require(NativeChatLookBack.read(both, from: 1).contains(NativeChatLookBack.ruleSet), "a message that set a removed rule and a live one is not called withdrawn")
        let elsewhere = NativeChatLookBack.Source(messages: messages, summarizedThrough: messages[5].id,
                                                  rules: [rule(messages[2], status: .revoked, conversation: "kitchen")], conversationID: "garden")
        try require(NativeChatLookBack.read(elsewhere, from: 1).contains("ferns"), "a rule set in another conversation masks nothing here")
    }

    static func tool() async throws {
        let messages = chat()
        let source = NativeChatLookBack.Source(messages: messages, summarizedThrough: messages[5].id)
        let definition = NativeChatLookBack.definition { source }
        try require(definition.effect == .read && definition.confirmation == .none, "looking back reads and never asks")
        guard case .object(let first) = try await definition.execute(["reference": .string("call-shelf")]) else { throw NativeTaskFixture.Failure.assertion("Look back answers") }
        try require(first["notice"] == .string(NativeChatLookBack.heading), "every answer carries the notice that it is a record of the past")
        if case .string(let record)? = first["record"] { try require(record.hasSuffix(shelf), "the tool returns the original") }
        guard case .object(let missing) = try await definition.execute(["reference": .string("nope")]) else { throw NativeTaskFixture.Failure.assertion("Look back answers") }
        try require(missing["record"] == .string(NativeChatLookBack.notFound) && missing["notice"] == nil, "not found carries no text from the conversation")
        guard case .object(let placed) = try await definition.execute(["place": .number(7)]) else { throw NativeTaskFixture.Failure.assertion("Look back answers") }
        if case .string(let record)? = placed["record"] { try require(record.hasPrefix("[place 7]"), "a place number works through the tool") }
        var last: NativeJSONValue = .null
        for _ in 0..<8 { last = try await definition.execute(["reference": .string("call-long")]) }
        try require(last == .object(["record": .string(NativeChatLookBack.spent)]), "one reply can only look back so much")
        let gone = NativeChatLookBack.definition { nil }
        try require(try await gone.execute(["search": .string("seed")]) == .object(["record": .string(NativeChatLookBack.notFound)]), "with nothing to look back at, nothing is returned")
        let shown = [NativeChatLookBack.title, NativeChatLookBack.heading, NativeChatLookBack.withdrawn, NativeChatLookBack.ruleSet, NativeChatLookBack.notFound, NativeChatLookBack.spent]
        try require(shown.allSatisfy { !$0.contains("\u{2014}") && !$0.localizedCaseInsensitiveContains("vera") }, "the words are plain")
    }

    static func offered() throws {
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: nil)
        store.ensureVeraThread()
        let messages = chat()
        store.conversations += [Conversation(id: "garden", title: "Garden", messages: messages, updatedAt: Date()),
                                Conversation(id: "kitchen", title: "Kitchen", messages: [Message(role: .user, text: "The spare key is under the blue pot.")], updatedAt: Date())]
        try require(store.lookBackSource("garden") == nil, "a chat that was never compacted is not offered the tool")
        store.chatCheckpoints["garden"] = NativeChatCheckpoint(conversationID: "garden", lastMessageID: messages[5].id, summary: "Earlier talk.", createdAt: Date())
        guard let source = store.lookBackSource("garden") else { throw NativeTaskFixture.Failure.assertion("Look back: a compacted chat is offered the tool") }
        try require(source.summarizedCount == 6 && NativeChatLookBack.search(source, for: "blue pot spare key") == NativeChatLookBack.notFound
                    && NativeChatLookBack.read(source, from: 1).contains("blue pot") == false, "the tool cannot return text from another conversation")
        try require(store.lookBackSource("kitchen") == nil, "and another chat without a summary still isn't offered it")
        store.chatCheckpoints["garden"] = nil
        store.chatClearedResults["garden"] = messages[1].id
        try require(store.lookBackSource("garden") != nil, "a chat with cleared tool outputs is offered it too")
        if let thread = store.veraThreadID {
            store.chatCheckpoints[thread] = NativeChatCheckpoint(conversationID: thread, lastMessageID: UUID(), summary: "x", createdAt: Date())
            try require(store.lookBackSource(thread) == nil, "the companion conversation is not offered it")
        }
    }
}
