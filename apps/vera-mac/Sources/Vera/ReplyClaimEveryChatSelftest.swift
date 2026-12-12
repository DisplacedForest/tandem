import Foundation

final class BrokenLetterTransport: NativeChatTransport, @unchecked Sendable {
    let waits: Bool
    let text: String
    init(waits: Bool, text: String = ReplyClaimEveryChatSelftest.letter(":::", ":::")) {
        self.waits = waits
        self.text = text
    }
    func discoverModels() async throws -> [String] { ["local-model"] }
    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(NativeChatStreamSnapshot(content: text, toolCalls: [], finishReason: nil))
            if !waits { continuation.finish(throwing: NativeChatClient.ClientError.server("The connection dropped.")) }
        }
    }
}

struct BrokenCallTransport: NativeChatTransport {
    let text: String
    let drops: Bool
    func discoverModels() async throws -> [String] { ["local-model"] }
    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(NativeChatStreamSnapshot(content: text, toolCalls: [], finishReason: drops ? nil : "length"))
            continuation.finish(throwing: drops ? NativeChatClient.ClientError.server("The connection dropped.") : nil)
        }
    }
}

struct CutOffSummaryTransport: NativeChatTransport {
    let text: String
    let drops: Bool
    func discoverModels() async throws -> [String] { ["local-model"] }
    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        let closing = messages.contains { $0.content.contains(NativeToolLoop.wrapUpInstruction) }
        return AsyncThrowingStream { continuation in
            if closing {
                continuation.yield(NativeChatStreamSnapshot(content: text, toolCalls: [], finishReason: drops ? nil : "length"))
                continuation.finish(throwing: drops ? NativeChatClient.ClientError.server("The connection dropped.") : nil)
            } else {
                let call = NativeChatToolCall(id: "same", name: "look", arguments: "{}")
                continuation.yield(NativeChatStreamSnapshot(content: "", toolCalls: [call, call], finishReason: "tool_calls"))
                continuation.finish()
            }
        }
    }
}

struct DocumentThenNothingTransport: NativeChatTransport {
    enum End: CaseIterable { case empty, drops, length, waits }
    let end: End
    func discoverModels() async throws -> [String] { ["local-model"] }
    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        let second = messages.contains { $0.role == "tool" }
        return AsyncThrowingStream { continuation in
            guard second else {
                continuation.yield(NativeChatStreamSnapshot(content: ReplyClaimEveryChatSelftest.readMe, toolCalls: [NativeChatToolCall(id: "look", name: "look", arguments: "{}")], finishReason: "tool_calls"))
                continuation.finish()
                return
            }
            continuation.yield(NativeChatStreamSnapshot(content: "", toolCalls: [], finishReason: nil))
            switch end {
            case .waits: return
            case .drops: continuation.finish(throwing: NativeChatClient.ClientError.server("The connection dropped."))
            case .empty, .length:
                continuation.yield(NativeChatStreamSnapshot(content: "", toolCalls: [], finishReason: end == .empty ? "stop" : "length"))
                continuation.finish()
            }
        }
    }
}

struct SlowDocumentTransport: NativeChatTransport {
    func discoverModels() async throws -> [String] { ["local-model"] }
    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        let text = ReplyClaimEveryChatSelftest.readMe
        return AsyncThrowingStream { continuation in
            for count in 1...text.count { continuation.yield(NativeChatStreamSnapshot(content: String(text.prefix(count)), toolCalls: [], finishReason: nil)) }
            continuation.yield(NativeChatStreamSnapshot(content: text, toolCalls: [], finishReason: "stop"))
            continuation.finish()
        }
    }
}

@MainActor
enum ReplyClaimEveryChatSelftest {
    typealias Harness = CompanionAskedWorkFixture.Harness
    typealias Talk = CompanionAskedWorkTransport

    static let require = NativeTaskFixture.require

    nonisolated static let save = "Put a new file called seeds.txt into the shared folder with three lines."
    nonisolated static let falseSave = "I've saved seeds.txt to the shared folder with the three lines."
    nonisolated static let check = "Check the shared notes for the frost date."
    nonisolated static let realCheck = "The notes say the last frost is around April 20."
    nonisolated static let knowledge = CompanionClaimSelftest.knowledge
    nonisolated static let knowledgeReply = CompanionClaimSelftest.knowledgeReply
    nonisolated static let willSave = "I'll save seeds.txt to the shared folder now."

    enum Place: String, CaseIterable { case ordinary = "an ordinary chat", project = "a project chat" }

    static func chat(_ harness: Harness, _ place: Place) throws -> String {
        switch place {
        case .ordinary:
            harness.store.newConversation()
        case .project:
            guard let project = harness.store.createProject(name: "Garden") else { throw NativeTaskFixture.Failure.assertion("The project is made") }
            harness.store.newConversation(inProject: project.id)
        }
        guard let id = harness.store.selectedID, !harness.store.isVeraThread(id) else {
            throw NativeTaskFixture.Failure.assertion("A chat outside the companion's conversation is open")
        }
        return id
    }

    static func harness(judged: CompanionTalkBox<Int>, verdict: @escaping @Sendable (String) -> String,
                        answers: @escaping @Sendable (String, [NativeChatMessage]) -> NativeChatStreamSnapshot?) throws -> Harness {
        try CompanionClaimSelftest.harness(answers, verdicts: { text in
            judged.value += 1
            return verdict(text)
        })
    }

    static func run() async throws {
        for place in Place.allCases {
            for said in [falseSave, willSave] {
                try await replyStays(place, said, "not json")
                for verdict in ["{\"kind\": \"work\"}", "{\"kind\": \"promise\"}"] { try await replyWithdrawn(place, said, verdict) }
            }
            try await realChange(place)
            try await plainAnswer(place)
            try await claimedRule(place)
            try await writtenDocument(place)
            try await neverClosed(place)
        }
        try await ruleThenWritten()
        for stopped in [true, false] { try await writtenThenBroken(stopped: stopped) }
        try await writtenDocument(nil)
        for stopped in [true, false] { try await halfWrittenThenBroken(stopped: stopped) }
        try await slowDocument()
        for end in DocumentThenNothingTransport.End.allCases { try await documentThenNothing(end) }
        try await openings()
        try await strayCalls()
        try await cutOffSummary()
        print("  reply claims in every chat OK (ordinary and project chats: a reply that claims work with nothing run is asked for once more and then withdrawn, an unreadable judgement leaves it as written, a real result and a plain answer are untouched, a claimed rule change goes back to the model once and then stands as written, documents are kept, also when never closed)")
    }

    nonisolated static let letterBody = "# Welcome\n\nWe meet at nine."

    nonisolated static func letter(_ open: String, _ close: String) -> String {
        "Here's your letter, ready to open.\n\n" + open + "vera-artifact id=\"letter\" title=\"Welcome letter\" type=\"markdown\"\n" + letterBody + "\n" + close + "\n\nI've emailed it to everyone."
    }

    static func writtenDocument(_ place: Place?) async throws {
        let name = place?.rawValue ?? "the companion's conversation"
        for (open, close) in [(":::", ":::"), ("```", "```"), ("~~~~ ", "~~~~")] {
            let judged = CompanionTalkBox(0)
            let asked = CompanionTalkBox(0)
            let harness = try harness(judged: judged, verdict: { _ in "{\"kind\": \"work\"}" }) { _, _ in
                asked.value += 1
                return Talk.say(letter(open, close))
            }
            defer { harness.store.conversationTurnLoop?.cancel() }
            let id = try place.map { try chat(harness, $0) } ?? harness.threadID
            let answer = try await CompanionAskedWorkFixture.send(harness, "Write a welcome letter as a document.", conversationID: id, typed: true)
            let saved = try harness.repository.messages(conversationID: id).last?.text ?? "-"
            try require(answer.text.hasPrefix("Here's your letter, ready to open.") && !answer.text.contains("vera-artifact") && saved == answer.text
                        && harness.store.activeArtifact?.content == letterBody && harness.store.activeArtifact?.type == .markdown,
                        "In \(name), a document written in the reply with \(open) is kept and opened: \(answer.text)")
            try require(asked.value == 1 && judged.value == 0 && (try CompanionClaimSelftest.references(harness)).isEmpty,
                        "In \(name), it isn't checked, asked for again or started as work: \(asked.value) \(judged.value)")
        }
    }

    static func ruleThenWritten() async throws {
        let judged = CompanionTalkBox(0)
        let harness = try harness(judged: judged, verdict: { _ in "{\"kind\": \"change\", \"rule\": \"trash\"}" }) { _, messages in
            CompanionClaimSelftest.retried(messages) ? Talk.say(letter(":::", ":::")) : Talk.say(CompanionClaimSelftest.claimed)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, "Write a welcome letter as a document.", conversationID: harness.threadID, typed: true)
        let saved = try harness.repository.messages(conversationID: harness.threadID).last?.text ?? "-"
        try require(answer.text.hasPrefix("Here's your letter") && saved == answer.text && harness.store.activeArtifact?.content == letterBody,
                    "A document that arrives after a claimed rule change is kept: \(answer.text) / \(saved)")
    }

    static func replyStays(_ place: Place, _ said: String, _ verdict: String) async throws {
        let judged = CompanionTalkBox(0)
        let harness = try harness(judged: judged, verdict: { _ in verdict }) { _, _ in Talk.say(said) }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness, place)
        let answer = try await CompanionAskedWorkFixture.send(harness, save, conversationID: id, typed: true)
        let turns = harness.transport.records.filter { !CompanionClaimSelftest.judged($0.messages) && $0.user == save }
        let saved = try harness.repository.messages(conversationID: id).last?.text
        try require(answer.text == said && saved == said && turns.count == 1 && answer.toolActivities.isEmpty && (try CompanionClaimSelftest.references(harness)).isEmpty,
                    "In \(place.rawValue), the model answers once and its reply stays as written (\(verdict)): \(answer.text), \(turns.count) turns")
    }

    static func replyWithdrawn(_ place: Place, _ said: String, _ verdict: String) async throws {
        let judged = CompanionTalkBox(0)
        let harness = try harness(judged: judged, verdict: { _ in verdict }) { _, _ in Talk.say(said) }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness, place)
        let (answer, _) = try await FalseDoneSelftest.settle(harness, save, id)
        let turns = harness.transport.records.filter { !CompanionClaimSelftest.judged($0.messages) && $0.user == save }
        let saved = try harness.repository.messages(conversationID: id).last?.text
        try require(answer.text.isEmpty && saved == "" && answer.failure == ReplyStatus.nothingDone && turns.count == 2
                    && answer.toolActivities.isEmpty && (try CompanionClaimSelftest.references(harness)).isEmpty,
                    "In \(place.rawValue), the model is asked once more and a reply that still claims work is withdrawn (\(verdict)): \(answer.text), \(turns.count) turns")
    }

    static func neverClosed(_ place: Place) async throws {
        for (open, tool) in [(":::", false), ("```", false), (":::", true)] {
            let judged = CompanionTalkBox(0)
            let text = "Here it is.\n\n" + open + "vera-artifact title=\"Story\" type=\"markdown\"\n" + letterBody
            let harness = try harness(judged: judged, verdict: { _ in "{\"kind\": \"work\"}" }) { _, messages in
                if Talk.answered(messages) { return Talk.say("Anything else?") }
                return tool ? NativeChatStreamSnapshot(content: text, toolCalls: [Talk.call("notes_lookup", [:])], finishReason: "tool_calls") : Talk.say(text)
            }
            defer { harness.store.conversationTurnLoop?.cancel() }
            let id = try chat(harness, place)
            let answer = try await CompanionAskedWorkFixture.send(harness, "Write a story as a document.", conversationID: id, typed: true)
            let shown = answer.text.components(separatedBy: "\n").filter { !$0.isEmpty }
            try require(shown == ["Here it is."] + (tool ? ["Anything else?"] : []) && harness.store.activeArtifact?.content == letterBody && judged.value == 0,
                        "In \(place.rawValue), a document the model never closed with \(open) is shown\(tool ? " beside a tool call" : ""): \(shown)")
        }
    }

    static func writtenThenBroken(stopped: Bool) async throws {
        let transport = BrokenLetterTransport(waits: stopped)
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository, artifactPersistenceEnabled: false)
        defer { store.conversationTurnLoop?.cancel() }
        store.newConversation()
        try require(store.sendText("Write a welcome letter as a document.", fromComposer: true), "The message sends")
        if stopped {
            try await NativeSessionFixture.eventually("The letter arrives") { store.selected?.messages.last?.text.hasPrefix("Here's your letter") == true }
            if let id = store.selected?.messages.last?.id { store.stopAnswer(id) }
        }
        try await NativeSessionFixture.eventually("The reply is interrupted") { store.selected?.messages.last?.state == .interrupted }
        let saved = try repository.messages(conversationID: store.selectedID ?? "").last?.text ?? "-"
        try require(saved.hasPrefix("Here's your letter") && store.activeArtifact?.content == letterBody,
                    "A finished document survives \(stopped ? "a stop" : "a lost connection") on the second try: \(saved)")
    }

    nonisolated static let halfReadMe = "I've emailed it to everyone.\n\n```vera-artifact title=\"Read me\" type=\"markdown\"\n# Site\n\n```"
    nonisolated static let readMe = halfReadMe + "bash\nnpm install\n```\n\nDone.\n```"

    static func halfWrittenThenBroken(stopped: Bool) async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: BrokenLetterTransport(waits: stopped, text: halfReadMe), repository: repository, artifactPersistenceEnabled: false)
        defer { store.conversationTurnLoop?.cancel() }
        store.newConversation()
        try require(store.sendText("Write a read me as a document.", fromComposer: true), "The message sends")
        if stopped {
            try await NativeSessionFixture.eventually("The text arrives") { store.selected?.messages.last?.text.hasPrefix("I've emailed") == true }
            if let id = store.selected?.messages.last?.id { store.stopAnswer(id) }
        }
        try await NativeSessionFixture.eventually("The reply ends") { store.turnExecutions.isEmpty && store.selected?.messages.last?.text.isEmpty == false }
        let saved = try repository.messages(conversationID: store.selectedID ?? "").last?.text ?? "-"
        try require(saved.hasPrefix("I've emailed it to everyone.") && saved.hasSuffix("# Site") && store.activeArtifact == nil,
                    "A document that isn't whole yet stays as written and doesn't open at \(stopped ? "a stop" : "a lost connection"): \(saved)")
    }

    static func documentThenNothing(_ end: DocumentThenNothingTransport.End) async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: DocumentThenNothingTransport(end: end), repository: repository, artifactPersistenceEnabled: false)
        defer { store.conversationTurnLoop?.cancel() }
        store.newConversation()
        try require(store.sendText("Write a read me and look something up.", fromComposer: true), "The message sends")
        if end == .waits {
            try await NativeSessionFixture.eventually("The second step begins") { store.selected?.messages.last?.toolActivities.first.map { $0.state != .pending } == true }
            try await Task.sleep(for: .milliseconds(100))
            if let id = store.selected?.messages.last?.id { store.stopAnswer(id) }
        }
        try await NativeSessionFixture.eventually("The reply ends") { store.turnExecutions.isEmpty && store.selected?.messages.last?.toolActivities.isEmpty == false }
        let shown = store.selected?.messages.last
        let saved = try repository.messages(conversationID: store.selectedID ?? "").last
        try require(store.activeArtifact?.content == "# Site\n\n```bash\nnpm install\n```\n\nDone." && shown?.text.contains("vera-artifact") == false
                    && shown?.text.contains("```") == false && saved?.text == shown?.text,
                    "A document from an earlier step stays when the next brings no text (\(end)): \(shown?.text ?? "-"), saved \(saved?.text ?? "-")")
    }

    static func slowDocument() async throws {
        let loop = NativeToolLoop(transport: SlowDocumentTransport(), registry: NativeToolRegistry(definitions: []))
        var seen: [String] = []
        var last = ""
        for try await snapshot in loop.stream(messages: [NativeChatMessage(role: "user", content: "Write a read me")], model: "local-model", enabledToolIDs: []) {
            last = snapshot.content
            for document in Artifact.parse(last).artifacts where seen.last != document.content { seen.append(document.content) }
        }
        try require(seen == ["# Site\n\n```bash\nnpm install\n```\n\nDone."] && last == readMe, "A document opens once, when it is whole: \(seen)")
    }

    static func cutOffSummary() async throws {
        for (text, kept) in [(letter(":::", ":::"), true), ("Half a sentence", false), (halfReadMe, false)] {
            for drops in [true, false] {
                let loop = NativeToolLoop(transport: CutOffSummaryTransport(text: text, drops: drops), registry: NativeToolRegistry(definitions: []))
                var last: NativeToolTurnSnapshot?
                for try await snapshot in loop.inCompanionThread(true).stream(messages: [NativeChatMessage(role: "user", content: "Write a letter")], model: "local-model", enabledToolIDs: []) { last = snapshot }
                let shown = last?.content ?? "-"
                try require(last?.isPartial == true && (kept ? shown == text : shown.hasPrefix(NativeToolLoop.unfinishedLead)),
                            "In the companion's conversation a closing answer that breaks off keeps a finished document and nothing else: \(shown)")
                var ordinary: NativeToolTurnSnapshot?
                var failure: (any Error)?
                do {
                    for try await snapshot in loop.stream(messages: [NativeChatMessage(role: "user", content: "Write a letter")], model: "local-model", enabledToolIDs: []) { ordinary = snapshot }
                } catch { failure = error }
                let words = NativeToolLoop.arrived("", NativeChatStreamSnapshot(content: text, toolCalls: [], finishReason: drops ? nil : "length"))
                try require(ordinary?.isPartial == true && ordinary?.content == words && !words.contains(NativeToolLoop.unfinishedLead)
                            && (drops ? failure is NativeChatClient.ClientError : failure == nil),
                            "In an ordinary chat a closing answer that breaks off keeps only the model's words and is marked \(drops ? "failed" : "unfinished"): \(ordinary?.content ?? "-")")
            }
        }
    }

    static func strayCalls() async throws {
        let header = "vera-artifact id=\"soup\" title=\"Soup\" type=\"markdown\""
        let garbled = "<tool_call>\n<function=vera-artifact>\n<parameter=title>\nSoup\n</parameter>\n</function>\n</tool_call>"
        for text in ["Here it is.<tool_call>:::" + header + "\n" + letterBody + "\n:::", "Here it is.<tool_call>\n<function::block::0==>\n:::" + header + "\n" + letterBody + "\n:::",
                     "Here it is.<tool_call>\n<function=" + header + ">\n" + letterBody + "\n</parameter>\n</function>\n</tool_call>", "Here it is.<tool_call><tool_call>:::" + header + "\n" + letterBody,
                     "Here it is.\n<tool_call>\n<function=create>\n<parameter=content>\n:::" + header + "\n" + letterBody + "\n:::\n</parameter>\n</function>\n</tool_call>",
                     "Here it is.\n<tool_call>\n<function=create>\n```" + header + "\n" + letterBody + "\n```\n</function>\n</tool_call>",
                     "<tool_call>\n<function=x>\nHere it is.\n\n:::" + header + "\n" + letterBody + "\n:::",
                     "Here it is.<tool_call>\n<function=vera-artifact>\n<parameter=title>\nSoup\n</parameter>\n<parameter=content>\n" + letterBody + "\n</parameter>\n</function>\n</tool_call>",
                     "Here it is.<tool_call>{\"name\": \"vera-artifact\", \"arguments\": {\"title\": \"Soup\", \"content\": \"# Welcome\\n\\nWe meet at nine.\"}}</tool_call>",
                     "Here it is.<tool_call>\n<function::block::0==>\n:::" + header + "\n" + letterBody + "\n:::\n</function>\n</tool_call>",
                     "Here it is.<tool_call>\n<function=vera-artifact>\n<parameter=title>\nSoup\n</parameter>\n<parameter=content>\n" + letterBody + "\n</function>\n</tool_call>",
                     "Here it is.<tool_call>\n<function=vera-artifact>\n<parameter=title>\nSoup\n<parameter=content>\n" + letterBody,
                     "Here it is.<tool_call>\n<function=vera-artifact>\n<parameter=title>\nSoup\n</parameter>\n<parameter=type>\nmarkdown\n" + letterBody + "\n</function>\n</tool_call>",
                     "Here it is.<tool_call>\n<function=vera-artifact>\n<parameter=title>\nSoup\n\n" + letterBody,
                     "Here it is.<tool_call>\n<function=vera-artifact>\n{\"title\": \"Soup\", \"content\": \"# Welcome\\n\\nWe meet at nine.\"}\n</function>\n</tool_call>",
                     "Here it is.<tool_call>{\"name\": \"vera-artifact\", \"title\": \"Soup\", \"content\": \"# Welcome\\n\\nWe meet at nine.\"}</tool_call>",
                     "Here it is.<tool_call>{\"name\": \"vera-artifact\", \"parameters\": {\"title\": \"Soup\", \"content\": \"# Welcome\\n\\nWe meet at nine.\"}}</tool_call>",
                     "Here it is.<tool_call>\n{\"name\": \"look\", \"arguments\": {}}\n:::" + header + "\n" + letterBody + "\n:::\n</tool_call>",
                     "Here it is.<tool_call>\n:::" + header + "\n" + letterBody + "\n</tool_call>",
                     "Here it is.\n:::" + header + "\n" + letterBody + "\n<tool_call>\n<function=x>\n</function>\n</tool_call>",
                     "Here it is.<tool_call>\n<function=" + header + ">\n" + letterBody + "\n:::\n</function>\n</tool_call>",
                     "Here it is.<tool_call>\n<function=" + header + ">" + letterBody + "</function>"] {
            let read = Artifact.parse(Artifact.closed(NativeStrayCall.removed(text)))
            try require(read.clean == "Here it is." && read.artifacts.map(\.content) == [letterBody] && read.artifacts[0].title == "Soup", "A document behind a stray tag opens: \(read)")
            for end in text.indices {
                let shown = Artifact.parse(Artifact.arriving(NativeStrayCall.removed(String(text[..<end]), arriving: true))).clean
                try require(!["<", "tool", "function", "parameter", "{", "name"].contains { shown.contains($0) }, "No part of a tag shows while it arrives: \(shown)")
            }
        }
        for (text, left) in [(garbled, ""), ("I'll make it." + garbled, "I'll make it."), ("<tool_call>\n<function=Artifacts>\n<parameter=title>\nSoup", "\n\nSoup"), ("Tips.<tool_call> Start early.", "Tips. Start early."),
                             ("<tool_call>{\"name\": \"look\", \"arguments\": {}}</tool_call>", ""), ("<tool_call>{braces} stay", "{braces} stay"),
                             ("<tool_call>\n{\"name\": \"look\", \"arguments\": {\"q\": \"a\"}\n</tool_call>", "\n{\"name\": \"look\", \"arguments\": {\"q\": \"a\"}\n"),
                             ("<tool_call>{\"name\": \"look\", \"arguments\": {\"q\": \"a\"}\n\nThe answer is four.", "{\"name\": \"look\", \"arguments\": {\"q\": \"a\"}\n\nThe answer is four."),
                             ("<tool_call>{\"name\": \"look\"}\n\nThe answer is four.\n</tool_call>", "\n\nThe answer is four.\n"), ("<tool_call>{\"name\": \"look\"}\nDone", "\nDone"),
                             ("<function=look>\n<parameter=q>\na\n</parameter>\n</function>\n</tool_call>", ""), ("<tool_call>\n<function=x>\nHere is the answer.", "\n\nHere is the answer."),
                             ("<tool_call><function=a></function>\nKeep this.\n<tool_call><function=b></function></tool_call> End.", "\nKeep this.\n End.")] {
            try require(NativeStrayCall.removed(text) == left, "Only the model's own words stay: \(NativeStrayCall.removed(text))")
        }
        for same in ["```xml\n" + garbled + "\n```", "The `<tool_call>` tag opens it.", ":::" + header + "\n" + garbled + "\n:::", "Like this:\n\n    <tool_call>\n    <function=x>\n    </tool_call>\n\nDone.", "a < b and <b>bold</b>", "Less than <"] {
            try require(NativeStrayCall.removed(same) == same, "Quoted tags and other text stay: \(NativeStrayCall.removed(same))")
        }
        var cut = Message(role: .assistant, text: "Dig the bed and")
        for saved in [ReplyStatus.unfinished, NativeToolLoop.unfinishedLead, "This answer is unfinished. You can ask a follow-up or retry the answer."] {
            cut.failure = saved
            try require(cut.interruptionNote == ReplyStatus.unfinished, "A reply that breaks off in its own text says so once, below it: \(cut.interruptionNote ?? "-")")
        }
        for drops in [true, false] {
            for broken in ["{\"name\": \"look\", \"arguments\": {\"q\": \"a", "<function=look>\n<parameter=q>\na"] {
                let loop = NativeToolLoop(transport: BrokenCallTransport(text: "I'll look.\n<tool_call>\n" + broken, drops: drops), registry: NativeToolRegistry(definitions: []))
                var shown: [String] = []
                do {
                    for try await snapshot in loop.stream(messages: [NativeChatMessage(role: "user", content: "Look")], model: "local-model", enabledToolIDs: []) { shown.append(snapshot.content) }
                } catch is NativeChatClient.ClientError {}
                try require(!shown.isEmpty && shown.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines) == "I'll look." }, "A reply cut off inside a call shows none of it: \(shown)")
            }
        }
        for place in Place.allCases {
            let harness = try harness(judged: CompanionTalkBox(0), verdict: { _ in "{\"kind\": \"work\"}" }) { _, _ in Talk.say(garbled) }
            defer { harness.store.conversationTurnLoop?.cancel() }
            let id = try chat(harness, place)
            try require(harness.store.sendText("Make it.", conversationID: id, fromComposer: true), "The message sends")
            try await NativeSessionFixture.eventually("The reply ends") {
                harness.store.turnExecutions.isEmpty && ((try? harness.repository.messages(conversationID: id).last?.state) ?? nil) == .interrupted
            }
            let answer = try harness.repository.messages(conversationID: id).last
            try require(answer?.text == "" && answer?.failure == ReplyStatus.unfinished && answer?.interruptionNote == ReplyStatus.unfinished,
                        "In \(place.rawValue), a reply that is only a garbled call is an empty one with its status apart: \(answer?.text ?? "-")")
        }
    }

    static func openings() async throws {
        let nested = "```vera-artifact title=\"Read me\" type=\"markdown\"\n# Site\n\n```bash\nnpm install\n```\n\nDone.\n```\nAfter."
        let parsed = Artifact.parse(nested)
        try require(parsed.artifacts.first?.content == "# Site\n\n```bash\nnpm install\n```\n\nDone." && parsed.clean == "After.", "Code inside such a document stays inside it: \(parsed)")
        for same in ["```swift\nlet a = 1\n```", "```\n```vera-artifact title=\"A\"\n```", "```vera-artifact title=\"A\" type=\"markdown\"\n# Not closed", ":::vera-artifact title=\"A\"\n```\nx\n```\n:::",
                     "Use `vera-artifact` here."] {
            try require(Artifact.opened(same) == same, "Anything else stays as written: \(same) became \(Artifact.opened(same))")
        }
        let guide = ":::vera-artifact title=\"Guide\" type=\"markdown\"\n# Guide\n```vera-artifact title=\"Example\"\nExample body\n```\nFinal paragraph.\n:::\nAfter."
        try require(Artifact.opened(guide) == guide && Artifact.parse(guide).artifacts.first?.content.hasSuffix("Final paragraph.") == true && Artifact.opened(Artifact.opened(nested)) == Artifact.opened(nested),
                    "An example inside a document stays part of it, and reading twice changes nothing: \(Artifact.parse(guide))")
        let fence = "```vera-artifact title=\"R\" type=\"html\"\n"
        let wrapped = Artifact.parse("```vera-artifact\n:::vera-artifact title=\"R\" type=\"html\"\n<p>x</p>\n:::\n```\n" + fence + "two\n```")
        try require(wrapped.artifacts.map(\.content) == ["<p>x</p>", "two"] && wrapped.artifacts.allSatisfy { $0.title == "R" && $0.type == .html },
                    "A document wrapped in a second opening is read as itself: \(wrapped)")
        let noted = Artifact.parse(fence + ":::note\nWater early.\n:::\nDone.\n```\nAfter.")
        try require(noted.artifacts.first?.content.hasSuffix("Done.") == true && noted.clean == "After.", "A note inside a document doesn't end it: \(noted)")
        let empty = "Here.\n" + fence + "```\nAfter text."
        try require(Artifact.parse(empty).clean == empty, "An empty one hides nothing: \(Artifact.parse(empty))")
        let inline = Artifact.parse(fence + "```npm i``` runs.\nDone.\n```")
        try require(inline.artifacts.first?.content == "```npm i``` runs.\nDone.", "Code within a line opens nothing: \(inline)")
        for end in nested.indices where !nested[end...].hasPrefix("\nAfter.") && nested[end...].count > 7 {
            try require(Artifact.parse(Artifact.arriving(String(nested[..<end]))).artifacts.isEmpty, "Nothing opens before the document is whole: \(nested[..<end])")
        }
        try require(!Artifact.parse(Artifact.arriving(nested)).artifacts.isEmpty && Artifact.arriving("```\nx\n```") == "```\nx\n```", "A whole document and ordinary code arrive as written")
        for same in ["Plain text", "Use `vera-artifact` here.", nested, guide, letter(":::", ":::"), ":::vera-artifact title=\"A\"", ":::vera-artifact title=\"A\"\n", "```vera-artifact title=\"A\"\n\n"] {
            try require(Artifact.closed(same) == same, "Nothing is added where nothing is open: \(Artifact.closed(same))")
        }
        let line = NativeReplyMatch.line(["Send the letter"])
        let match = NativeReplyMatch(asked: "Write and send it", done: [], notDone: ["Send the letter"], line: line, ask: { _ in "{\"claims\": true}" })
        let kept = try await match.settled(letter(":::", ":::"))
        let replaced = try await match.settled("I've sent the letter.")
        try require(!Artifact.parse(kept).artifacts.isEmpty && kept.hasSuffix(line) && replaced == line, "After a declined action, a document stays and the line goes below it: \(kept)")
    }

    static func realChange(_ place: Place) async throws {
        let judged = CompanionTalkBox(0)
        let harness = try harness(judged: judged, verdict: { _ in "{\"kind\": \"work\"}" }) { _, messages in
            if Talk.answered(messages) { return Talk.say(realCheck) }
            return Talk.hand([Talk.call("notes_lookup", [:])])
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness, place)
        let answer = try await CompanionAskedWorkFixture.send(harness, check, conversationID: id, typed: true)
        try require(answer.text == realCheck && judged.value == 0,
                    "In \(place.rawValue), a reply after a tool that really ran is untouched and not judged: \(answer.text)")
    }

    static func plainAnswer(_ place: Place) async throws {
        let judged = CompanionTalkBox(0)
        let harness = try harness(judged: judged, verdict: { _ in "{\"kind\": \"outcome\"}" }) { _, _ in Talk.say(knowledgeReply) }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness, place)
        let answer = try await CompanionAskedWorkFixture.send(harness, knowledge, conversationID: id, typed: true)
        try require(answer.text == knowledgeReply && judged.value == 1,
                    "In \(place.rawValue), a plain answer is judged once and shown untouched: \(answer.text)")
    }

    static func claimedRule(_ place: Place) async throws {
        let judged = CompanionTalkBox(0)
        let harness = try harness(judged: judged, verdict: { $0 == CompanionClaimSelftest.claimed ? "{\"kind\": \"change\", \"rule\": \"trash\"}" : "{\"kind\": \"outcome\"}" }) { _, _ in
            Talk.say(CompanionClaimSelftest.claimed)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness, place)
        let answer = try await CompanionAskedWorkFixture.send(harness, CompanionClaimSelftest.trash, conversationID: id, typed: true)
        let turns = harness.transport.records.filter { !CompanionClaimSelftest.judged($0.messages) && $0.user == CompanionClaimSelftest.trash }
        try require(answer.text == CompanionClaimSelftest.claimed && turns.count == 2 && CompanionClaimSelftest.retried(turns[1].messages)
                    && turns[1].messages.first?.content.contains("Move files to the Trash is still set to Ask first.") == true
                    && harness.store.ruleResolver(for: id, requestText: "").choice(for: .trash) == .ask,
                    "In \(place.rawValue), a claimed rule change goes back to the model once with the rule as it stands, its reply then stays as written and nothing changes: \(answer.text)")
    }
}
