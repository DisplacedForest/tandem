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
        let judge = NativeCompanionClaim.isJudge(messages.first?.content)
        let again = ReplyClaimEveryChatSelftest.workRetried(messages)
        return AsyncThrowingStream { continuation in
            guard again, !judge else {
                continuation.yield(NativeChatStreamSnapshot(content: judge ? "{\"kind\": \"work\"}" : "The letter is ready on the canvas.", toolCalls: [], finishReason: "stop"))
                continuation.finish()
                return
            }
            continuation.yield(NativeChatStreamSnapshot(content: text, toolCalls: [], finishReason: nil))
            if !waits { continuation.finish(throwing: NativeChatClient.ClientError.server("The connection dropped.")) }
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

struct ToolOnlyRetryTransport: NativeChatTransport {
    let drops: Bool
    func discoverModels() async throws -> [String] { ["local-model"] }
    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        let judge = NativeCompanionClaim.isJudge(messages.first?.content)
        let again = !judge && ReplyClaimEveryChatSelftest.workRetried(messages)
        let answered = messages.contains { $0.role == "tool" }
        return AsyncThrowingStream { continuation in
            if again, !answered {
                let call = NativeChatToolCall(id: "write", name: "write_nowhere", arguments: "{}")
                continuation.yield(NativeChatStreamSnapshot(content: "", toolCalls: [call], finishReason: drops ? nil : "tool_calls"))
                continuation.finish(throwing: drops ? NativeChatClient.ClientError.server("The connection dropped.") : nil)
                return
            }
            let text = judge ? "{\"kind\": \"work\"}" : answered ? ReplyClaimEveryChatSelftest.couldNot : ReplyClaimEveryChatSelftest.falseSave
            continuation.yield(NativeChatStreamSnapshot(content: text, toolCalls: [], finishReason: "stop"))
            continuation.finish()
        }
    }
}

final class SilentRetryTransport: NativeChatTransport, @unchecked Sendable {
    enum End: CaseIterable { case empty, drops, waits }
    let end: End
    private let tried = NativeChatRulesCounter()
    var retries: Int { tried.count }
    init(end: End) { self.end = end }
    func discoverModels() async throws -> [String] { ["local-model"] }
    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        let judge = NativeCompanionClaim.isJudge(messages.first?.content)
        let again = !judge && ReplyClaimEveryChatSelftest.workRetried(messages)
        if again { tried.hit() }
        return AsyncThrowingStream { continuation in
            guard again else {
                continuation.yield(NativeChatStreamSnapshot(content: judge ? "{\"kind\": \"work\"}" : ReplyClaimEveryChatSelftest.falseSave, toolCalls: [], finishReason: "stop"))
                continuation.finish()
                return
            }
            continuation.yield(NativeChatStreamSnapshot(content: "", toolCalls: [], finishReason: nil))
            switch end {
            case .waits: return
            case .drops: continuation.finish(throwing: NativeChatClient.ClientError.server("The connection dropped."))
            case .empty:
                continuation.yield(NativeChatStreamSnapshot(content: "", toolCalls: [], finishReason: "stop"))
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

    nonisolated static func workRetried(_ messages: [NativeChatMessage]) -> Bool {
        messages.contains { $0.content.contains(NativeCompanionClaim.workCarryOnNote) }
    }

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
            try await retryRunsTheTool(place)
            try await retryStillClaims(place)
            try await mixedRetry(place, first: falseSave, then: willSave)
            try await mixedRetry(place, first: willSave, then: falseSave)
            try await retryFailsAfterClaiming(place)
            try await retryClaimsBesideATool(place)
            try await retryUnreadable(place)
            for end in SilentRetryTransport.End.allCases { try await retryBringsNothing(place, end) }
            try await realChange(place)
            try await plainAnswer(place)
            try await claimedRule(place)
            try await writtenDocument(place)
            try await heldThenWritten(place)
        }
        for stopped in [true, false] { try await heldThenBroken(stopped: stopped) }
        try await writtenDocument(nil)
        for stopped in [true, false] { try await heldThenHalfWritten(stopped: stopped) }
        try await slowDocument()
        for drops in [false, true] { try await retryOnlyCallsATool(drops: drops) }
        for end in DocumentThenNothingTransport.End.allCases { try await documentThenNothing(end) }
        try await openings()
        try await cutOffSummary()
        print("  reply claims in every chat OK (ordinary and project chats: a false claim or promise gets one quiet retry in all, then the model's own reply is shown, the first one if the retry brings nothing, a real result and a plain answer are untouched, a claimed rule change shows the rule line, nothing is started for them)")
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
        let claimed = CompanionTalkBox(0)
        let harness = try harness(judged: claimed, verdict: { _ in "{\"kind\": \"work\"}" }) { _, messages in
            workRetried(messages) ? Talk.say(letter(":::", ":::")) : Talk.say("The letter is ready on the canvas.")
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        guard let place else { return }
        let id = try chat(harness, place)
        let answer = try await CompanionAskedWorkFixture.send(harness, "Write a welcome letter as a document.", conversationID: id, typed: true)
        try require(answer.text.hasPrefix("Here's your letter") && harness.store.activeArtifact?.content == letterBody && claimed.value == 1,
                    "In \(name), saying it's ready without a document is still asked for again, and the document that comes then is kept: \(answer.text)")
    }

    static func heldThenWritten(_ place: Place) async throws {
        for rule in [false, true] {
            let judged = CompanionTalkBox(0)
            let first = rule ? CompanionClaimSelftest.claimed : "The letter is ready on the canvas."
            let harness = try harness(judged: judged, verdict: { _ in rule ? "{\"kind\": \"change\", \"rule\": \"trash\"}" : "{\"kind\": \"work\"}" }) { _, messages in
                if Talk.answered(messages) { return Talk.say("Anything else?") }
                let again = workRetried(messages) || CompanionClaimSelftest.retried(messages)
                guard again else { return Talk.say(first) }
                return rule ? Talk.say(letter(":::", ":::")) : NativeChatStreamSnapshot(content: letter(":::", ":::"), toolCalls: [Talk.call("notes_lookup", [:])], finishReason: "tool_calls")
            }
            defer { harness.store.conversationTurnLoop?.cancel() }
            let id = rule ? harness.threadID : try chat(harness, place)
            let answer = try await CompanionAskedWorkFixture.send(harness, "Write a welcome letter as a document.", conversationID: id, typed: true)
            let saved = try harness.repository.messages(conversationID: id).last?.text ?? "-"
            try require(answer.text.hasPrefix("Here's your letter") && saved == answer.text && harness.store.activeArtifact?.content == letterBody,
                        "In \(rule ? "the companion's conversation" : place.rawValue), a document that arrives on the second try \(rule ? "after a claimed rule change" : "beside a tool call") is kept: \(answer.text) / \(saved)")
        }
    }

    static func heldThenBroken(stopped: Bool) async throws {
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

    static func heldThenHalfWritten(stopped: Bool) async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: BrokenLetterTransport(waits: stopped, text: halfReadMe), repository: repository, artifactPersistenceEnabled: false)
        defer { store.conversationTurnLoop?.cancel() }
        store.newConversation()
        try require(store.sendText("Write a read me as a document.", fromComposer: true), "The message sends")
        if stopped {
            try await NativeSessionFixture.eventually("The second try arrives") { store.selected?.messages.last?.text.hasPrefix("I've emailed") == true }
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

    static func retryOnlyCallsATool(drops: Bool) async throws {
        let transport = ToolOnlyRetryTransport(drops: drops)
        let check = NativeCompanionPromiseCheck(assignment: save, judge: NativeRequestAuthorizer.chat(transport: transport, model: "fixture"), startsWork: false)
        let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: []), promise: check)
        var seen: [NativeToolTurnSnapshot] = []
        do {
            for try await snapshot in loop.stream(messages: [NativeChatMessage(role: "user", content: save)], model: "local-model", enabledToolIDs: []) { seen.append(snapshot) }
            try require(!drops && seen.last?.content == couldNot, "The turn goes on after the tool: \(seen.last?.content ?? "-")")
        } catch let error as NativeChatClient.ClientError {
            try require(drops, "Only a lost connection ends it: \(error)")
        }
        let beside = seen.filter { !$0.activities.isEmpty }
        try require(!beside.isEmpty && beside.allSatisfy { !$0.content.contains(falseSave) } && seen.contains { $0.content == falseSave },
                    "The first reply never stands beside the second try's tool: \(beside.map(\.content))")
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
                for try await snapshot in loop.stream(messages: [NativeChatMessage(role: "user", content: "Write a letter")], model: "local-model", enabledToolIDs: []) { last = snapshot }
                let shown = last?.content ?? "-"
                try require(last?.isPartial == true && (kept ? shown == text : shown.hasPrefix(NativeToolLoop.unfinishedLead)),
                            "A closing answer that breaks off keeps a finished document and nothing else: \(shown)")
            }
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
        let line = NativeReplyMatch.line(["Send the letter"])
        let match = NativeReplyMatch(asked: "Write and send it", done: [], notDone: ["Send the letter"], line: line, ask: { _ in "{\"claims\": true}" })
        let kept = try await match.settled(letter(":::", ":::"))
        let replaced = try await match.settled("I've sent the letter.")
        try require(!Artifact.parse(kept).artifacts.isEmpty && kept.hasSuffix(line) && replaced == line, "After a declined action, a document stays and the line goes below it: \(kept)")
    }

    static func retryRunsTheTool(_ place: Place) async throws {
        let judged = CompanionTalkBox(0)
        let harness = try harness(judged: judged, verdict: { $0 == falseSave ? "{\"kind\": \"work\"}" : "{\"kind\": \"outcome\"}" }) { _, messages in
            if Talk.answered(messages) { return Talk.say(realCheck) }
            if workRetried(messages) { return Talk.hand([Talk.call("notes_lookup", [:])]) }
            return Talk.say(falseSave)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness, place)
        let answer = try await CompanionAskedWorkFixture.send(harness, save, conversationID: id, typed: true)
        try require(answer.text == realCheck && answer.toolActivities.contains { $0.toolID == CompanionAskedWorkFixture.notesToolID },
                    "In \(place.rawValue), a claim with no tool run is retried and the real result is shown: \(answer.text)")
        try require(!answer.text.contains(falseSave) && judged.value == 1, "In \(place.rawValue), the false claim never shows and is judged once")
        try require(try CompanionClaimSelftest.references(harness).isEmpty, "In \(place.rawValue), nothing is started on the person's behalf")
    }

    static func retryStillClaims(_ place: Place) async throws {
        let judged = CompanionTalkBox(0)
        let harness = try harness(judged: judged, verdict: { $0 == falseSave ? "{\"kind\": \"work\"}" : "{\"kind\": \"outcome\"}" }) { _, _ in
            Talk.say(falseSave)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness, place)
        let answer = try await CompanionAskedWorkFixture.send(harness, save, conversationID: id, typed: true)
        try require(answer.text == falseSave && answer.toolActivities.isEmpty,
                    "In \(place.rawValue), after one retry the model's own reply is shown: \(answer.text)")
        try require(judged.value == 2 && (try CompanionClaimSelftest.references(harness)).isEmpty,
                    "In \(place.rawValue), it retries once, then stops, and starts nothing: judged \(judged.value)")
    }

    nonisolated static func kind(_ text: String) -> String {
        text == falseSave ? "{\"kind\": \"work\"}" : text == willSave ? "{\"kind\": \"promise\"}" : "{\"kind\": \"outcome\"}"
    }

    static func mixedRetry(_ place: Place, first: String, then: String) async throws {
        let judged = CompanionTalkBox(0)
        let harness = try harness(judged: judged, verdict: kind) { _, messages in
            let retried = workRetried(messages) || messages.contains { $0.content.contains(NativeCompanionPromise.carryOnNote) }
            return Talk.say(retried ? then : first)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness, place)
        let answer = try await CompanionAskedWorkFixture.send(harness, save, conversationID: id, typed: true)
        let turns = harness.transport.records.filter { !CompanionClaimSelftest.judged($0.messages) && $0.user == save }
        try require(answer.text == then && judged.value == 2 && turns.count == 2,
                    "In \(place.rawValue), a claim then a promise, or the other way round, gets one retry in all: \(answer.text), \(turns.count) turns")
        try require(try CompanionClaimSelftest.references(harness).isEmpty, "In \(place.rawValue), nothing is started after the mixed retry")
    }

    static func retryFailsAfterClaiming(_ place: Place) async throws {
        let judged = CompanionTalkBox(0)
        let harness = try harness(judged: judged, verdict: kind) { _, _ in Talk.say(falseSave) }
        harness.transport.failAfterStreaming { workRetried($0) }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness, place)
        try require(harness.store.sendText(save, conversationID: id, fromComposer: true), "The message is accepted")
        var shown = ""
        try await NativeSessionFixture.eventually("The failed retry settles in \(place.rawValue)") {
            let saved = (try? harness.repository.messages(conversationID: id)) ?? []
            guard let last = saved.last, last.role == .assistant, last.state != .streaming else { return false }
            shown = last.text
            return true
        }
        try require(shown == falseSave,
                    "In \(place.rawValue), a retry that fails after some text shows that text and nothing of the app's own: \(shown)")
    }

    nonisolated static let couldNot = "I couldn't save it: the folder refused the write."

    static func retryClaimsBesideATool(_ place: Place) async throws {
        let judged = CompanionTalkBox(0)
        let harness = try harness(judged: judged, verdict: kind) { _, messages in
            if Talk.answered(messages) { return Talk.say(couldNot) }
            if workRetried(messages) {
                return NativeChatStreamSnapshot(content: falseSave, toolCalls: [Talk.call("write_nowhere", [:])], finishReason: "tool_calls")
            }
            return Talk.say(falseSave)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness, place)
        let answer = try await CompanionAskedWorkFixture.send(harness, save, conversationID: id, typed: true)
        try require(answer.text == falseSave + "\n\n" + couldNot,
                    "In \(place.rawValue), text beside a retry's tool call is shown like any other: \(answer.text)")
    }

    static func retryUnreadable(_ place: Place) async throws {
        let judged = CompanionTalkBox(0)
        let harness = try harness(judged: judged, verdict: { _ in judged.value == 1 ? "{\"kind\": \"work\"}" : "not json" }) { _, _ in
            Talk.say(falseSave)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness, place)
        let answer = try await CompanionAskedWorkFixture.send(harness, save, conversationID: id, typed: true)
        try require(answer.text == falseSave,
                    "In \(place.rawValue), an unreadable verdict on the retry leaves the reply as it is: \(answer.text)")
    }

    static func retryBringsNothing(_ place: Place, _ end: SilentRetryTransport.End) async throws {
        let transport = SilentRetryTransport(end: end)
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository, artifactPersistenceEnabled: false)
        defer { store.conversationTurnLoop?.cancel() }
        if place == .project {
            guard let project = store.createProject(name: "Garden") else { throw NativeTaskFixture.Failure.assertion("The project is made") }
            store.newConversation(inProject: project.id)
        } else {
            store.newConversation()
        }
        try require(store.sendText(save, fromComposer: true), "The message sends")
        try await NativeSessionFixture.eventually("The second try begins") { transport.retries == 1 }
        if end == .waits {
            try await Task.sleep(for: .milliseconds(100))
            try require(store.selected?.messages.last?.text == falseSave, "The first reply stays on screen meanwhile: \(store.selected?.messages.last?.text ?? "-")")
            if let id = store.selected?.messages.last?.id { store.stopAnswer(id) }
        }
        try await NativeSessionFixture.eventually("The reply ends") { store.turnExecutions.isEmpty && store.selected?.messages.last?.state != .streaming }
        let shown = store.selected?.messages.last
        let saved = try repository.messages(conversationID: store.selectedID ?? "").last
        try require(shown?.text == falseSave && saved?.text == falseSave && transport.retries == 1 && (end == .waits || (saved?.state == .complete && saved?.failure == nil)),
                    "In \(place.rawValue), a second try that brings nothing (\(end)) leaves the first reply: \(saved?.text ?? "-") \(saved?.failure ?? "")")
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
        try require(answer.text == CompanionClaimSelftest.unchangedLine
                    && harness.store.ruleResolver(for: id, requestText: "").choice(for: .trash) == .ask,
                    "In \(place.rawValue), a claimed rule change shows the same line as the companion and changes nothing: \(answer.text)")
    }
}
