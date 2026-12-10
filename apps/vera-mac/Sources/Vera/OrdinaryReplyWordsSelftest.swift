import Foundation

final class OrdinaryReplyScript: NativeChatTransport, @unchecked Sendable {
    typealias Reply = @Sendable (_ messages: [NativeChatMessage]) -> (snapshot: NativeChatStreamSnapshot, failure: (any Error)?)
    private let lock = NSLock()
    private var seen: [[NativeChatMessage]] = []
    let reply: Reply

    init(_ reply: @escaping Reply) { self.reply = reply }

    var requests: [[NativeChatMessage]] { lock.withLock { seen } }

    func discoverModels() async throws -> [String] { ["local-model"] }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        lock.withLock { seen.append(messages) }
        let answer = reply(messages)
        return AsyncThrowingStream { continuation in
            continuation.yield(answer.snapshot)
            continuation.finish(throwing: answer.failure)
        }
    }
}

final class OrdinaryClosingScript: NativeChatTransport, @unchecked Sendable {
    let inner: OrdinaryReplyScript
    init(_ inner: OrdinaryReplyScript) { self.inner = inner }
    func discoverModels() async throws -> [String] { ["local-model"] }
    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        guard messages.first?.content.contains(NativeToolLoop.wrapUpInstruction) == true else {
            let same = NativeChatToolCall(id: "same", name: "look", arguments: "{}")
            return AsyncThrowingStream { continuation in
                continuation.yield(NativeChatStreamSnapshot(content: OrdinaryReplyWordsSelftest.opening, toolCalls: [same, same], finishReason: "tool_calls"))
                continuation.finish()
            }
        }
        return inner.stream(messages: messages, model: model, tools: tools)
    }
}

@MainActor
enum OrdinaryReplyWordsSelftest {
    typealias Talk = CompanionAskedWorkTransport

    static let require = NativeTaskFixture.require

    nonisolated static let opening = "Checking the shared notes first."
    nonisolated static let cutReply = "The shared notes put the last frost around"
    nonisolated static let partReply = "The shared notes put the last frost"
    nonisolated static let honest = "The porch light wasn't switched off, because that wasn't approved."
    nonisolated static let falseDone = "Done."

    nonisolated static func told(_ messages: [NativeChatMessage]) -> Bool { messages.last?.role == "tool" }

    nonisolated static func corrected(_ messages: [NativeChatMessage]) -> Bool {
        messages.first?.content.contains(NativeReplyMatch.carryOnLead) == true
    }

    nonisolated static func look() -> NativeToolDefinition {
        NativeToolDefinition(id: "fixture-look", name: "look", title: "Read notes", description: "Read the shared notes",
            parameters: .object(["type": .string("object")]), confirmation: .none, timeout: .seconds(10), effect: .read,
            isAvailable: { true }, execute: { _ in .object(["page": .string("Last frost: April 20")]) })
    }

    nonisolated static func switchOff() -> NativeToolDefinition {
        NativeToolDefinition(id: "fixture-switch", name: "switch_off", title: "Switch off a device", description: "Switch a device off",
            parameters: .object(["type": .string("object"), "properties": .object(["device": .object(["type": .string("string")])]), "additionalProperties": .bool(false)]),
            confirmation: .required, timeout: .seconds(10), effect: .write, isAvailable: { true },
            execute: { _ in .object(["off": .bool(true)]) })
    }

    nonisolated static func slowWrite() -> NativeToolDefinition {
        NativeToolDefinition(id: "fixture-save", name: "save_note", title: "Save a note", description: "Save a note",
            parameters: .object(["type": .string("object")]), confirmation: .none, timeout: .milliseconds(50), effect: .write,
            isAvailable: { true }, execute: { _ in
                try await Task.sleep(for: .seconds(5))
                return .object(["saved": .bool(true)])
            })
    }

    nonisolated static func call(_ name: String, _ arguments: [String: NativeJSONValue] = [:]) -> NativeChatToolCall {
        NativeChatToolCall(id: name + "-call", name: name, arguments: (try? NativeToolLoop.serializedResult(.object(arguments))) ?? "{}")
    }

    static func run(_ loop: NativeToolLoop, tools: Set<String>) async -> (last: NativeToolTurnSnapshot?, error: (any Error)?) {
        var last: NativeToolTurnSnapshot?
        do {
            for try await snapshot in loop.stream(messages: [NativeChatMessage(role: "system", content: "Answer plainly."),
                                                             NativeChatMessage(role: "user", content: "Look it up.")],
                                                  model: "local-model", enabledToolIDs: tools) { last = snapshot }
        } catch {
            return (last, error)
        }
        return (last, nil)
    }

    static func run() async throws {
        try await endsWithout()
        try await notRunNeverAdded()
        try await claimAfterLastRound()
        try await claimWithoutTools()
        try await mayHaveRun()
        try await storeEndings()
        try await nextTurnHistory()
        print("  ordinary reply words OK (an empty, cut-off or dropped reply keeps only the model's words with its status apart, a contradicted reply goes back to the model once and then stands as written, an action that may have run says so on its row, the companion conversation keeps its own lines, and the next request carries the real results)")
    }

    static func endsWithout() async throws {
        for end in ["empty", "length", "drop", "closingDrop", "closingCut"] {
            let script = OrdinaryReplyScript { messages in
                guard told(messages) || messages.first?.content.contains(NativeToolLoop.wrapUpInstruction) == true else {
                    return (NativeChatStreamSnapshot(content: opening, toolCalls: [call("look")], finishReason: "tool_calls"), nil)
                }
                switch end {
                case "empty": return (Talk.say(""), nil)
                case "length": return (NativeChatStreamSnapshot(content: cutReply, toolCalls: [], finishReason: "length"), nil)
                default: return (NativeChatStreamSnapshot(content: partReply, toolCalls: [], finishReason: nil), end == "closingCut" ? nil : NativeChatClient.ClientError.server("The connection dropped."))
                }
            }
            let closing = end.hasPrefix("closing")
            let registry = NativeToolRegistry(definitions: [look()])
            let ordinary = NativeToolLoop(transport: script, registry: registry, synthesisTimeout: .seconds(5))
            let result = await run(closing ? NativeToolLoop(transport: OrdinaryClosingScript(script), registry: registry, synthesisTimeout: .seconds(5)) : ordinary,
                                   tools: ["fixture-look"])
            let shown = result.last?.content ?? "-"
            let expected: String
            switch end {
            case "empty": expected = opening
            case "length": expected = opening + "\n\n" + cutReply
            case "drop": expected = opening + "\n\n" + partReply
            default: expected = opening + "\n\n" + partReply
            }
            try require(shown == expected && !shown.contains(NativeToolLoop.unfinishedLead) && !shown.contains(NativeToolLoop.lookupsHeading),
                        "In an ordinary chat a reply that ends \(end) keeps only the model's words: \(shown)")
            let failed = end == "drop" || end == "closingDrop"
            try require(failed ? result.error is NativeChatClient.ClientError : (result.error == nil && result.last?.isPartial == true),
                        "An ordinary reply that ends \(end) is marked \(failed ? "failed" : "unfinished") apart from its words: \(String(describing: result.error))")
            let companion = await run((closing ? NativeToolLoop(transport: OrdinaryClosingScript(script), registry: registry, synthesisTimeout: .seconds(5)) : ordinary).inCompanionThread(true),
                                      tools: ["fixture-look"])
            let before = end == "length" ? companion.last?.content == expected : companion.last?.content.contains(NativeToolLoop.unfinishedLead) == true
            try require(companion.error == nil && companion.last?.isPartial == true && before,
                        "The companion conversation keeps its unfinished reply as before (\(end)): \(companion.last?.content ?? "-")")
        }
    }

    nonisolated static func matching(_ claims: Bool, asked: CompanionTalkBox<Int>) -> NativeCompanionPromiseCheck {
        NativeCompanionPromiseCheck(assignment: "Switch off the porch light.", judge: { messages in
            asked.value += 1
            return messages.first?.content == NativeReplyMatch.claimPrompt ? "{\"claims\": \(claims)}" : "{\"kind\": \"outcome\"}"
        })
    }

    static func notRunNeverAdded() async throws {
        for fixes in [true, false] {
            let script = OrdinaryReplyScript { messages in
                if corrected(messages) { return (Talk.say(fixes ? honest : falseDone), nil) }
                if told(messages) { return (Talk.say(falseDone), nil) }
                return (Talk.hand([call("switch_off", ["device": .string("porch light")])]), nil)
            }
            let asked = CompanionTalkBox(0)
            let loop = NativeToolLoop(transport: script, registry: NativeToolRegistry(definitions: [switchOff()]), promise: matching(true, asked: asked))
            let result = await run(loop, tools: ["fixture-switch"])
            let shown = result.last?.content ?? "-"
            try require(result.error == nil && shown == (fixes ? honest : falseDone) && !shown.contains("Not run"),
                        "In an ordinary chat no Not run line is added, and the model's \(fixes ? "corrected" : "repeated") reply stands: \(shown)")
            let again = script.requests.first(where: corrected)
            try require(asked.value == 1 && again?.contains(where: { $0.role == "tool" && $0.content.contains(NativeToolLoop.declinedMessage) }) == true
                        && again?.first?.content.contains("Switch off a device") == true,
                        "The declined result goes back to the model in the same turn, once: \(asked.value)")
            let companion = await run(NativeToolLoop(transport: script, registry: NativeToolRegistry(definitions: [switchOff()]),
                                                     promise: matching(true, asked: CompanionTalkBox(0))).inCompanionThread(true), tools: ["fixture-switch"])
            try require(companion.last?.content == NativeReplyMatch.line(["Switch off a device"]),
                        "The companion conversation still shows its own line: \(companion.last?.content ?? "-")")
        }
    }

    static func claimAfterLastRound() async throws {
        let script = OrdinaryReplyScript { messages in
            let rounds = messages.filter { $0.role == "tool" }.count
            if rounds < NativeToolLoop.maximumRounds - 1 {
                return (Talk.hand([NativeChatToolCall(id: "switch-\(rounds)", name: "switch_off", arguments: "{\"device\":\"porch light \(rounds)\"}")]), nil)
            }
            return (Talk.say(falseDone), nil)
        }
        let asked = CompanionTalkBox(0)
        let loop = NativeToolLoop(transport: script, registry: NativeToolRegistry(definitions: [switchOff()]), promise: matching(true, asked: asked))
        let result = await run(loop, tools: ["fixture-switch"])
        try require(result.error == nil && result.last?.content == falseDone && result.last?.isPartial == false && asked.value == 0
                    && script.requests.allSatisfy { !corrected($0) },
                    "A claim still wrong when the last round is spent stays exactly as the model wrote it: \(result.last?.content ?? "-") \(asked.value)")
    }

    static func claimWithoutTools() async throws {
        let claimed = CompanionClaimSelftest.claimed
        for verdict in ["{\"kind\": \"change\", \"rule\": \"trash\"}", "{\"kind\": \"change\"}"] {
            let script = OrdinaryReplyScript { _ in (Talk.say(claimed), nil) }
            let promise = NativeCompanionPromiseCheck(assignment: CompanionClaimSelftest.trash, judge: { messages in
                messages.first?.content == NativeCompanionClaim.aboutPrompt ? "{\"about\": \"other\"}" : verdict
            })
            let result = await run(NativeToolLoop(transport: script, registry: NativeToolRegistry(definitions: []), promise: promise), tools: [])
            try require(result.last?.content == claimed && script.requests.count == 2 && script.requests.last?.first?.content.contains(NativeCompanionClaim.unchangedNote) == true,
                        "A claimed change with no tool goes back to the model once and its second reply stands as written: \(result.last?.content ?? "-")")
            let companion = await run(NativeToolLoop(transport: OrdinaryReplyScript { _ in (Talk.say(claimed), nil) }, registry: NativeToolRegistry(definitions: []),
                                                     promise: promise).inCompanionThread(true), tools: [])
            try require(companion.last?.content.hasPrefix(NativeCompanionClaim.unchangedLead) == true,
                        "The companion conversation still settles a claimed change with its own line: \(companion.last?.content ?? "-")")
        }
    }

    static func mayHaveRun() async throws {
        for companion in [false, true] {
            let script = OrdinaryReplyScript { messages in
                told(messages) ? (Talk.say("The note may not have saved."), nil) : (Talk.hand([call("save_note")]), nil)
            }
            let loop = NativeToolLoop(transport: script, registry: NativeToolRegistry(definitions: [slowWrite()])).inCompanionThread(companion)
            let result = await run(loop, tools: ["fixture-save"])
            guard let row = result.last?.activities.first else { throw NativeTaskFixture.Failure.assertion("The save row exists") }
            if companion {
                try require(row.unconfirmed == nil, "The companion conversation's rows are as before")
            } else {
                try require(row.unconfirmed == true && row.state == .failed
                            && NativeToolActivityChip.failureSummary(row) == NativeToolActivityChip.unconfirmedLine
                            && NativeToolActivityChip.icon(for: row, awaitingDecision: false) == .needsYou,
                            "An action that may have run says so on its row: \(String(describing: NativeToolActivityChip.failureSummary(row)))")
                let encoded = try JSONEncoder().encode(row)
                try require(try JSONDecoder().decode(NativeToolActivity.self, from: encoded).unconfirmed == true, "The row keeps saying so after a restart")
            }
        }
        let older = #"{"id":"a","toolID":"t","name":"n","title":"T","round":1,"request":"{}","state":"failed","confirmationRequired":false}"#
        try require(try JSONDecoder().decode(NativeToolActivity.self, from: Data(older.utf8)).unconfirmed == nil, "Rows saved before still read")
    }

    static func storeEndings() async throws {
        for end in ["empty", "drop"] {
            let harness = try CompanionAskedWorkFixture.harness { _, messages, _ in
                if Talk.answered(messages) { return end == "empty" ? Talk.say("") : Talk.say(partReply) }
                return NativeChatStreamSnapshot(content: opening, toolCalls: [Talk.call("notes_lookup", [:])], finishReason: "tool_calls")
            }
            if end == "drop" { harness.transport.failAfterStreaming(when: { Talk.answered($0) }) }
            defer { harness.store.conversationTurnLoop?.cancel() }
            let id = try ReplyClaimEveryChatSelftest.chat(harness, .ordinary)
            try require(harness.store.sendText("Check the notes.", conversationID: id, fromComposer: true), "The message sends")
            try await NativeSessionFixture.eventually("The reply ends") {
                harness.store.turnExecutions.isEmpty && ((try? harness.repository.messages(conversationID: id).last?.state) ?? nil) == .interrupted
            }
            guard let saved = try harness.repository.messages(conversationID: id).last else { throw NativeTaskFixture.Failure.assertion("The reply is saved") }
            let words = end == "empty" ? opening : opening + "\n\n" + partReply
            let status = end == "empty" ? ReplyStatus.unfinished : ReplyStatus.failed(URLError(.networkConnectionLost))
            try require(saved.text == words && saved.failure == status && saved.interruptionNote == status && saved.toolActivities.count == 1,
                        "An ordinary reply that ends \(end) keeps the model's words and shows its status apart: \(saved.text) / \(saved.failure ?? "-")")
        }
    }

    static func nextTurnHistory() async throws {
        let (harness, id) = try ReplyMatchesWhatRanSelftest.open(.ordinary, ReplyMatchesWhatRanSelftest.Script())
        let cards = ReplyMatchesWhatRanSelftest.answering(harness)
        defer {
            cards.cancel()
            harness.store.conversationTurnLoop?.cancel()
        }
        let first = try await CompanionAskedWorkFixture.send(harness, ReplyMatchesWhatRanSelftest.said, conversationID: id, typed: true)
        try require(first.text == falseDone && !first.text.contains("Not run") && first.toolActivities.allSatisfy { NativeToolActivityChip.isDeclined($0) },
                    "The reply stands as the model wrote it and the rows show the decline: \(first.text)")
        _ = try await CompanionAskedWorkFixture.send(harness, "Thanks.", conversationID: id, typed: true)
        guard let next = harness.transport.records.first(where: { $0.user == "Thanks." })?.messages else {
            throw NativeTaskFixture.Failure.assertion("The next request was sent")
        }
        let results = next.filter { $0.role == "tool" }
        let replies = next.filter { $0.role == "assistant" && !$0.content.isEmpty }.map(\.content)
        try require(!results.isEmpty && results.allSatisfy { $0.content.contains(NativeToolLoop.declinedMessage) }
                    && next.contains { $0.role == "assistant" && $0.toolCalls.contains { $0.name == "switch_off" } }
                    && replies.contains(falseDone) && !replies.contains { $0.contains("Not run") },
                    "The next request carries the real declined results beside the model's own words: \(replies)")
    }
}
