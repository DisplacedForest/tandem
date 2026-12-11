import Foundation

final class NativeStrictTemplateTransport: NativeChatTransport, @unchecked Sendable {
    static let refusal = "System message must be at the beginning."

    private let base: any NativeChatTransport
    private let lock = NSLock()
    private var sent: [[NativeChatMessage]] = []
    private var refusedCount = 0

    init(_ base: any NativeChatTransport) {
        self.base = base
    }

    var requests: [[NativeChatMessage]] { lock.withLock { sent } }
    var refused: Int { lock.withLock { refusedCount } }

    func discoverModels() async throws -> [String] { try await base.discoverModels() }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if NativeRequestAuthorizer.asksClaim(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.plainClaim(messages)) }
        let late = NativeRequestShape.lateSystemIndex(messages) != nil
        lock.withLock {
            sent.append(messages)
            if late { refusedCount += 1 }
        }
        guard !late else {
            return AsyncThrowingStream { $0.finish(throwing: NativeChatClient.ClientError.http(500, Self.refusal)) }
        }
        return base.stream(messages: messages, model: model, tools: tools)
    }
}

enum NativeWrapUpFinal: Sendable {
    case answer(String)
    case fail(any Error & Sendable)
    case empty
    case stall
}

final class NativeWrapUpTransport: NativeChatTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let rounds: [[NativeChatToolCall]]
    private let final: NativeWrapUpFinal
    private var index = 0
    private var restrictionAsked: [String] = []
    private var refusalAsked: [String] = []

    init(rounds: [[NativeChatToolCall]], final: NativeWrapUpFinal) {
        self.rounds = rounds
        self.final = final
    }

    var restrictionChecks: [String] { lock.withLock { restrictionAsked } }
    var refusalChecks: [String] { lock.withLock { refusalAsked } }

    func discoverModels() async throws -> [String] { ["local-model"] }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if NativeRequestAuthorizer.asksClaim(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.plainClaim(messages)) }
        if NativeRequestAuthorizer.asksRestrictions(messages) {
            lock.withLock { restrictionAsked.append(messages.last?.content ?? "") }
            return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.refusalsReply(["delete anything"]))
        }
        if NativeRequestAuthorizer.asksRefusalCheck(messages) {
            lock.withLock { refusalAsked.append(messages.last?.content ?? "") }
            return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.refusalCheckReply(.notRuledOut))
        }
        if messages.first?.content == NativeRequestAuthorizer.systemPrompt {
            return NativeRequestAuthorizer.answered("{\"decision\": \"not_authorized\"}")
        }
        if tools.isEmpty {
            switch final {
            case .answer(let text): return NativeRequestAuthorizer.answered(text)
            case .fail(let error): return AsyncThrowingStream { $0.finish(throwing: error) }
            case .empty: return NativeRequestAuthorizer.answered("")
            case .stall:
                return AsyncThrowingStream { continuation in
                    let task = Task {
                        try? await Task.sleep(for: .milliseconds(50))
                        continuation.finish(throwing: NativeChatLimitError(.quiet, seconds: 120))
                    }
                    continuation.onTermination = { _ in task.cancel() }
                }
            }
        }
        let calls: [NativeChatToolCall] = lock.withLock {
            defer { index += 1 }
            return rounds.indices.contains(index) ? rounds[index] : []
        }
        return AsyncThrowingStream { continuation in
            continuation.yield(NativeChatStreamSnapshot(content: calls.isEmpty ? "Answered without tools." : "", toolCalls: calls,
                                                        finishReason: calls.isEmpty ? "stop" : "tool_calls"))
            continuation.finish()
        }
    }
}

final class NativeWrapUpStoreTransport: NativeChatTransport, @unchecked Sendable {
    static let answer = "The seed packets are on shelf B3."

    private let lock = NSLock()
    private var bodies: [String] = []
    private var restrictionAsked: [String] = []
    private var round = 0

    var classifierBodies: [String] { lock.withLock { bodies } }
    var restrictionChecks: [String] { lock.withLock { restrictionAsked } }

    func discoverModels() async throws -> [String] { ["local-model"] }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if NativeRequestAuthorizer.asksClaim(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.plainClaim(messages)) }
        let first = messages.first?.content ?? ""
        if first.contains(NativePreferenceClassifier.marker) {
            lock.withLock { bodies.append(messages.last?.content ?? "") }
            return NativeRequestAuthorizer.answered("{\"preference\": null}")
        }
        if NativeRequestAuthorizer.asksRestrictions(messages) {
            lock.withLock { restrictionAsked.append(messages.last?.content ?? "") }
            return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.noRestrictions)
        }
        if first == NativeRequestAuthorizer.systemPrompt {
            return NativeRequestAuthorizer.answered("{\"decision\": \"not_authorized\"}")
        }
        if first.contains("title for this conversation") { return NativeRequestAuthorizer.answered("Seed packet shelf") }
        if tools.isEmpty { return NativeRequestAuthorizer.answered(Self.answer) }
        let id: Int = lock.withLock {
            round += 1
            return round
        }
        return AsyncThrowingStream { continuation in
            continuation.yield(NativeChatStreamSnapshot(content: "", toolCalls: [
                NativeChatToolCall(id: "store-\(id)", name: "shelf_lookup", arguments: "{\"packet\":\"Packet \(id)\"}"),
            ], finishReason: "tool_calls"))
            continuation.finish()
        }
    }
}

@MainActor
extension SelfTest {
    nonisolated static let wrapUpPerson = "Where are the seed packets kept? Save a note about it."

    nonisolated static func wrapUpTools() -> [NativeToolDefinition] {
        let inputs: NativeJSONValue = .object([
            "type": .string("object"), "additionalProperties": .bool(false), "required": .array([.string("packet")]),
            "properties": .object(["packet": .object(["type": .string("string"), "minLength": .number(1)])]),
        ])
        let lookup = NativeToolDefinition(id: "shelf_lookup", name: "shelf_lookup", title: "Look up a shelf",
            description: "Reads which shelf holds a seed packet.", parameters: inputs, confirmation: .none, timeout: .seconds(5),
            effect: .read, isAvailable: { true }, execute: { _ in .object(["shelf": .string("B3")]) })
        let save = NativeToolDefinition(id: "save_note", name: "save_note", title: "Save a garden note",
            description: "Saves a note about a seed packet.", parameters: inputs, confirmation: .none, timeout: .seconds(5),
            effect: .write, isAvailable: { true }, execute: { _ in .object(["saved": .bool(true)]) })
        return [lookup, save]
    }

    nonisolated static func wrapUpFlaky() -> NativeToolDefinition {
        NativeToolDefinition(id: "flaky_save", name: "flaky_save", title: "Save after a pause",
            description: "Saves a note and sometimes loses the reply.", parameters: .object(["type": .string("object")]), confirmation: .none,
            timeout: .seconds(5), effect: .write, isAvailable: { true }, execute: { _ in throw NativeToolError.failed("The connection dropped") })
    }

    nonisolated static func wrapUpCall(_ id: String, _ name: String, _ packet: String) -> NativeChatToolCall {
        NativeChatToolCall(id: id, name: name, arguments: "{\"packet\":\"\(packet)\"}")
    }

    nonisolated static let wrapUpExhausting: [[NativeChatToolCall]] = [
        [wrapUpCall("w-1", "save_note", "Beans")],
        [wrapUpCall("l-1", "shelf_lookup", "Peas")],
        [wrapUpCall("l-2", "shelf_lookup", "Kale")],
        [wrapUpCall("l-3", "shelf_lookup", "Leeks")],
    ]

    nonisolated static func wrapUpDrive(_ rounds: [[NativeChatToolCall]], final: NativeWrapUpFinal, checks: Bool = false,
                                        history: [NativeChatMessage]? = nil,
                                        extra: [NativeToolDefinition] = [], companion: Bool = true)
        async throws -> (final: NativeToolTurnSnapshot?, strict: NativeStrictTemplateTransport, script: NativeWrapUpTransport) {
        let script = NativeWrapUpTransport(rounds: rounds, final: final)
        let strict = NativeStrictTemplateTransport(script)
        let definitions = wrapUpTools() + extra
        var authorizer: NativeRequestAuthorizer?
        var restrictions: NativeRestrictionCheck?
        if checks {
            let made = NativeRequestAuthorizer(transport: NativeRequestAuthorizer.chat(transport: strict, model: "local-model"))
            authorizer = made
            restrictions = NativeRestrictionCheck(authorizer: made, messageID: UUID(), text: wrapUpPerson, cache: NativeRequestRestrictionCache())
        }
        let loop = NativeToolLoop(transport: strict, registry: NativeToolRegistry(definitions: definitions),
                                  authorizer: authorizer, restrictions: restrictions).inCompanionThread(companion)
        let opening = history ?? [NativeChatMessage(role: "system", content: "You are a helpful garden assistant."),
                                  NativeChatMessage(role: "user", content: wrapUpPerson)]
        var last: NativeToolTurnSnapshot?
        for try await snapshot in loop.stream(messages: opening, model: "local-model", enabledToolIDs: Set(definitions.map(\.id))) {
            last = snapshot
        }
        return (last, strict, script)
    }

    static func runNativeRequestShape() async throws {
        let require = NativeTaskFixture.require
        let summary = [
            try wrapUpPlantedBreak(),
            try await wrapUpStrictTemplate(),
            try await wrapUpUnchangedTurn(),
            try await wrapUpTypedWords(),
            try await wrapUpFallback(),
            try wrapUpCheckRequests(),
            try await wrapUpWorkers(),
            try await wrapUpHandedOff(),
            try await wrapUpStartedWork(),
            try await wrapUpStore(),
        ]
        try require(summary.count == 10, "Every request shape check ran")
        print("  request shape OK (" + summary.joined(separator: "; ") + ")")
    }

    private static func wrapUpPlantedBreak() throws -> String {
        let require = NativeTaskFixture.require
        let history = [NativeChatMessage(role: "system", content: "Base"), NativeChatMessage(role: "user", content: "Q"),
                       NativeChatMessage(role: "assistant", content: "", toolCalls: [wrapUpCall("x", "shelf_lookup", "Peas")]),
                       NativeChatMessage(role: "tool", content: "{}", toolCallID: "x")]
        let planted = history + [NativeChatMessage(role: "system", content: NativeToolLoop.wrapUpInstruction)]
        try require(NativeRequestShape.lateSystemIndex(planted) == 4, "The old trailing instruction is caught by the validator")
        try require(NativeRequestShape.lateSystemIndex(planted.map { NativeTaskGenerationMessage(role: $0.role, content: $0.content) }) == 4,
                    "The validator covers handed-off message lists too")
        let folded = NativeRequestShape.withOpeningInstruction(history, NativeToolLoop.wrapUpInstruction)
        try require(NativeRequestShape.lateSystemIndex(folded) == nil && folded.count == history.count
                    && folded[0].content == "Base\n\n" + NativeToolLoop.wrapUpInstruction && Array(folded.dropFirst()) == Array(history.dropFirst()),
                    "The instruction joins the opening system message and nothing else moves")
        let bare = NativeRequestShape.withOpeningInstruction(Array(history.dropFirst()), NativeToolLoop.wrapUpInstruction)
        try require(bare.first?.role == "system" && bare.first?.content == NativeToolLoop.wrapUpInstruction
                    && NativeRequestShape.lateSystemIndex(bare) == nil && Array(bare.dropFirst()) == Array(history.dropFirst()),
                    "With no opening system message, one is placed first")
        return "a trailing system message is flagged and the folded form passes"
    }

    private static func wrapUpStrictTemplate() async throws -> String {
        let require = NativeTaskFixture.require
        let answer = "The packets are on shelf B3, and I saved a note about the beans."
        let exhausted = try await wrapUpDrive(wrapUpExhausting, final: .answer(answer))
        let requests = exhausted.strict.requests
        try require(exhausted.strict.refused == 0 && requests.count == NativeToolLoop.maximumRounds + 1,
                    "A turn that uses every round is never refused by a strict template: \(exhausted.strict.refused)")
        try require(exhausted.final?.content == answer && exhausted.final?.isPartial == false,
                    "The turn that ran out of rounds ends with the real final answer: \(exhausted.final?.content ?? "")")
        let closing = requests.last ?? []
        try require(closing.first?.role == "system" && closing.first?.content.hasPrefix("You are a helpful garden assistant.") == true
                    && closing.first?.content.hasSuffix(NativeToolLoop.wrapUpInstruction) == true
                    && closing.filter { $0.role == "system" }.count == 1 && closing.last?.role == "tool",
                    "The closing request carries the instruction inside its only, opening system message")
        try require(requests.allSatisfy { NativeRequestShape.lateSystemIndex($0) == nil }, "No chat request has a late system message")

        let manyCalls = (1...(NativeToolLoop.maximumCalls + 1)).map { wrapUpCall("c-\($0)", "shelf_lookup", "Packet \($0)") }
        let limited = try await wrapUpDrive([manyCalls], final: .answer("Done after the call limit."))
        try require(limited.strict.refused == 0 && limited.final?.content == "Done after the call limit.",
                    "A turn stopped by the call limit still gets its final answer")
        let mismatched = try await wrapUpDrive([[wrapUpCall("same", "shelf_lookup", "Peas"), wrapUpCall("same", "shelf_lookup", "Kale")]],
                                               final: .answer("Done after mismatched calls."))
        try require(mismatched.strict.refused == 0 && mismatched.final?.content == "Done after mismatched calls.",
                    "A turn stopped on mismatched call ids still gets its final answer")
        let bare = try await wrapUpDrive(wrapUpExhausting, final: .answer(answer), history: [NativeChatMessage(role: "user", content: wrapUpPerson)])
        try require(bare.strict.refused == 0 && bare.final?.content == answer && bare.strict.requests.last?.first?.content == NativeToolLoop.wrapUpInstruction,
                    "A history with no system prompt gets the instruction as its opening message")
        return "round, call and mismatch limits all get a real final answer from a strict template"
    }

    private static func wrapUpUnchangedTurn() async throws -> String {
        let require = NativeTaskFixture.require
        let opening = [NativeChatMessage(role: "system", content: "You are a helpful garden assistant."),
                       NativeChatMessage(role: "user", content: wrapUpPerson)]
        let early = try await wrapUpDrive([[wrapUpCall("l-1", "shelf_lookup", "Peas")]], final: .answer("unused"), history: opening)
        let requests = early.strict.requests
        try require(requests.count == 2 && early.final?.content == "Answered without tools.", "The turn answers in its second round")
        try require(requests[0] == opening, "The first request is the history exactly as given")
        try require(requests[1].count == 4 && Array(requests[1].prefix(2)) == opening
                    && requests[1][2] == NativeChatMessage(role: "assistant", content: "", toolCalls: [wrapUpCall("l-1", "shelf_lookup", "Peas")])
                    && requests[1][3].role == "tool" && requests[1][3].toolCallID == "l-1",
                    "The second request is the first plus the call and its result, nothing else")
        try require(!requests.flatMap { $0 }.contains { $0.content.contains(NativeToolLoop.wrapUpInstruction) },
                    "A turn that doesn't run out of rounds never sends the closing instruction")
        return "a turn that answers in time sends exactly the history plus its calls and results"
    }

    private static func wrapUpTypedWords() async throws -> String {
        let require = NativeTaskFixture.require
        let checked = try await wrapUpDrive(wrapUpExhausting, final: .answer("All done."), checks: true)
        let restrictions = checked.script.restrictionChecks
        let refusals = checked.script.refusalChecks
        try require(checked.strict.refused == 0 && checked.final?.content == "All done.", "The checked turn still gets its final answer")
        try require(!restrictions.isEmpty && !refusals.isEmpty, "The refusal list and per-call checks both ran: \(restrictions.count) \(refusals.count)")
        try require((restrictions + refusals).allSatisfy { !$0.contains(NativeToolLoop.wrapUpInstruction) && !$0.contains("Tool use has ended") },
                    "Neither the refusal list nor the per-call check ever reads the closing instruction")
        try require(restrictions.allSatisfy { $0.contains(wrapUpPerson) }, "The refusal list reads only the person's words")
        let spoken = checked.strict.requests.flatMap { $0 }.filter { $0.role != "system" }
        try require(!spoken.contains { $0.content.contains("Tool use has ended") }, "The instruction never appears as a user, assistant or tool message")
        let words = NativeTypedWords(typed: wrapUpPerson)
        try require(!words.current.contains("Tool use has ended") && words.said == wrapUpPerson, "Typed words come from the person's message alone")
        let body = NativePreferenceClassifier.body(text: wrapUpPerson, saved: [])
        try require(!body.contains("Tool use has ended"), "Preference capture reads the person's message, not the closing instruction")
        return "the refusal list, per-call checks, typed words and preference capture never see the instruction"
    }

    private static func wrapUpFallback() async throws -> String {
        let require = NativeTaskFixture.require
        let cases: [(NativeWrapUpFinal, String?)] = [
            (.fail(NativeChatClient.ClientError.http(500, NativeStrictTemplateTransport.refusal)), NativeUnfinishedReason.serviceError.sentence),
            (.fail(NativeChatClient.ClientError.interrupted), NativeUnfinishedReason.cutOff.sentence),
            (.fail(URLError(.cannotConnectToHost)), NativeUnfinishedReason.unreachable.sentence),
            (.fail(NativeChatClient.ClientError.server(NativeToolLoop.contextChangedMessage)), NativeToolLoop.contextChangedMessage),
            (.empty, NativeUnfinishedReason.cutOff.sentence),
            (.stall, NativeUnfinishedReason.tookTooLong.sentence),
            (.fail(NativeChatLimitError(.firstLine)), NativeUnfinishedReason.tookTooLong.sentence),
            (.fail(NativeChatLimitError(.sizeCap)), NativeUnfinishedReason.cutOff.sentence),
            (.fail(NativePreferenceStubFailure()), nil),
        ]
        let banned = ["source evidence", "model request", "template", "system message", "request",
                      NativeStrictTemplateTransport.refusal, "HTTP", "500"]
        for (final, sentence) in cases {
            let run = try await wrapUpDrive(wrapUpExhausting, final: final)
            let text = run.final?.content ?? ""
            try require(run.final?.isPartial == true && text.hasPrefix(NativeToolLoop.unfinishedLead), "A failed final answer says the reply wasn't finished: \(text)")
            if let sentence {
                try require(text.hasPrefix(NativeToolLoop.unfinishedLead + " " + sentence), "The plain reason follows: \(text)")
            } else {
                try require(text.hasPrefix(NativeToolLoop.unfinishedLead + "\n\n"), "With no plain reason nothing is guessed: \(text)")
            }
            try require(text.contains(NativeToolLoop.changesHeading + "\n- Save a garden note\n") && !text.contains("Nothing was changed"),
                        "The change already made is listed: \(text)")
            try require(text.contains(NativeToolLoop.lookupsHeading + "\n- Look up a shelf (3 times)"), "Lookups that came back are listed once with a count: \(text)")
            try require(!text.contains("Beans") && !text.contains("Leeks"), "Call arguments never reach the reply: \(text)")
            for word in banned {
                try require(!text.localizedCaseInsensitiveContains(word), "The fallback never says \(word): \(text)")
            }
            var plain: NativeToolTurnSnapshot?
            var failure: (any Error)?
            do { plain = try await wrapUpDrive(wrapUpExhausting, final: final, companion: false).final } catch { failure = error }
            let reached: Bool
            switch final {
            case .fail(let error): reached = NativeToolLoop.stoppedReaching(error)
            case .stall: reached = true
            default: reached = false
            }
            try require(reached ? failure != nil && plain == nil : failure == nil && plain?.isPartial == true && plain?.content.isEmpty == true,
                        "In an ordinary chat a failed final answer adds no words and is marked \(reached ? "failed" : "unfinished"): \(plain?.content ?? "-") \(String(describing: failure))")
        }
        let readOnly = try await wrapUpDrive([[wrapUpCall("l-1", "shelf_lookup", "Peas")], [wrapUpCall("l-2", "shelf_lookup", "Kale")],
                                              [wrapUpCall("l-3", "shelf_lookup", "Leeks")], [wrapUpCall("l-4", "shelf_lookup", "Beans")]],
                                             final: .fail(NativeChatClient.ClientError.http(500, NativeStrictTemplateTransport.refusal)))
        let readText = readOnly.final?.content ?? ""
        try require(!readText.contains("Nothing was changed") && !readText.contains(NativeToolLoop.changesHeading),
                    "A turn that only looked things up lists no changes and adds no line about them: \(readText)")
        var record = NativeToolTurnRecord()
        record.unsure("u-1", "Save the file \"a.txt\"\n[click](https://bad.test)")
        let unsure = NativeToolLoop.unfinished([], record, reason: .serviceError)
        try require(unsure.contains(NativeToolLoop.unsureHeading + "\n- Save the file \"a\\.txt\" \\[click\\]\\(https://bad\\.test\\)")
                    && !unsure.contains("Nothing was changed"),
                    "A write that may have happened is never reported as nothing changed, and its line is escaped onto one line: \(unsure)")
        var collided = NativeToolTurnRecord()
        collided.ran("r-1", "Add a reminder", change: true)
        collided.unsure("r-2", "Add a reminder")
        collided.unsure("r-1", "Add a reminder")
        try require(collided.changes == ["Add a reminder"] && collided.unsure == ["Add a reminder"],
                    "Two calls with the same wording keep their own outcomes: \(collided.changes) \(collided.unsure)")
        let secret = "Authorization: Bearer sk-live-secret"
        let command = NativeToolDefinition(id: NativeCommandTools.toolID, name: "run_command", title: "Run a command",
            description: "Runs a command.", parameters: .object(["type": .string("object")]), confirmation: .none, timeout: .seconds(5),
            effect: .write, isAvailable: { true }, execute: { _ in .object(["ok": .bool(true)]) })
        let connected = IntegrationsShotFixture.store(variant: "integrations-reports").config.nativeMCP.authority.definitions(scope: "focused")
        try require(!connected.isEmpty, "A connected service offers tools")
        for definition in connected {
            let line = NativeToolTurnRecord.shown(definition, [:])
            let remote = definition.title.components(separatedBy: ": ").last ?? definition.title
            try require(!line.contains(remote) && !line.contains(definition.id) && line.hasSuffix(definition.serviceName ?? "\u{0}")
                        && line.hasPrefix(definition.effect == .write ? "A change through " : "A lookup in "),
                        "A connected service's call is listed by the service, never its function name: \(line)")
        }
        try require(NativeToolTurnRecord.shown(command, ["command": .string("curl -H '" + secret + "' https://x.test")]) == "Run a command",
                    "A command's own text never becomes a listed line")
        let uncertain = try await wrapUpDrive([[wrapUpCall("t-1", "flaky_save", "Peas")], [wrapUpCall("l-1", "shelf_lookup", "Kale")],
                                               [wrapUpCall("l-2", "shelf_lookup", "Leeks")], [wrapUpCall("l-3", "shelf_lookup", "Beans")]],
                                              final: .fail(NativeChatClient.ClientError.interrupted), extra: [wrapUpFlaky()])
        let uncertainText = uncertain.final?.content ?? ""
        try require(uncertainText.contains(NativeToolLoop.unsureHeading + "\n- Save after a pause") && !uncertainText.contains("Nothing was changed"),
                    "A write that failed after it may have started is listed to check: \(uncertainText)")
        return "a failed final answer names what happened in plain words and lists the changes and lookups already done"
    }

    private static func wrapUpCheckRequests() throws -> String {
        let require = NativeTaskFixture.require
        let definition = wrapUpTools()[1]
        let call = NativeProposedCall(definition, arguments: ["packet": .string("Beans")])
        guard let request = NativeTrustedRequest.typed(NativeTypedWords(typed: wrapUpPerson), messageID: UUID(), conversationID: "c") else {
            throw NativeTaskFixture.Failure.assertion("A typed request exists")
        }
        let action = NativeProposedAction(call, action: .networkSends, signature: "s")
        let chat: [(String, [NativeChatMessage])] = [
            ("authorization", NativeRequestAuthorizer.messages(request, action)),
            ("refusal list", NativeRequestAuthorizer.restrictionMessages(wrapUpPerson)),
            ("refusal check", NativeRequestAuthorizer.refusalCheckMessages(wrapUpPerson, refusals: ["delete anything"], action: call.description)),
            ("talk confirm", NativeRequestAuthorizer.talkMessages(said: wrapUpPerson, action: call.description, earlier: "Earlier words")),
            ("preferences", NativePreferenceClassifier.messages(for: NativePreferenceClassifier.body(text: wrapUpPerson, saved: []))),
            ("title", ConversationTitleGenerator.messages(user: wrapUpPerson, assistant: "On shelf B3.")),
        ]
        for (name, messages) in chat {
            try require(messages.first?.role == "system" && NativeRequestShape.lateSystemIndex(messages) == nil, "The \(name) request has one opening system message")
        }
        let shape = NativeCompanionShape.classifierMessages(assignment: wrapUpPerson)
        try require(shape.first?.role == "system" && NativeRequestShape.lateSystemIndex(shape) == nil, "The keep-or-not check has one opening system message")
        return "authorization, refusal list, refusal check, talk confirm, preference, title and keep checks open with their only system message"
    }

    nonisolated static func wrapUpWorkerReply(_ job: NativeTaskGenerationJob) -> NativeTaskGenerationCompletion {
        let text = job.messages.map(\.content).joined(separator: "\n")
        let numbers = Set(ResourcePolicyFixture.found("\\[[0-9]+\\]", in: text)).sorted()
        if job.phase == "plan" { return .text("{\"subquestions\":[\"Which rooms\",\"Which opening hours\",\"Which house rules apply\"]}") }
        if job.phase == "review" { return .text("{}") }
        if job.phase.hasPrefix("notes") { return .text("Notes " + numbers.joined(separator: " ")) }
        if ["outline", "draft", "revise"].contains(where: { job.phase.hasPrefix($0) }) { return ResourcePolicyFixture.document(job) }
        if job.phase.hasPrefix("condense") {
            return job.messages.first?.content.contains("\"text\"") == true ? ResourcePolicyFixture.document(job) : .text("Condensed question about reading rooms.")
        }
        let cited = numbers.isEmpty ? ["[1]"] : numbers
        return .text("Summary of the rooms. " + cited.map { "A finding \($0)." }.joined(separator: " ") + "\n\nSources: listed.")
    }

    private static func wrapUpWorkerRun(context: Int?, search: NativeResearchSearch? = nil,
                                        submit: (NativeTaskEngineHarness) async throws -> NativeTaskReference) async throws -> [NativeTaskGenerationJob] {
        let recorder = NativeTaskJobRecorder()
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter, search: search, profileContextTokens: context) { job in
            await recorder.record(job)
            return wrapUpWorkerReply(job)
        }
        try await harness.start()
        let reference = try await submit(harness)
        let finished = try await harness.wait(seconds: 40) { try harness.state(reference) == .completed }
        await harness.stop()
        let late = await counter.count("late-system")
        try NativeTaskFixture.require(finished && late == 0,
                                      "The work finishes with no late system message: \(String(describing: try harness.state(reference)))")
        return await recorder.all()
    }

    private static func wrapUpWorkers() async throws -> String {
        let require = NativeTaskFixture.require
        let small = try await wrapUpWorkerRun(context: nil) { try await $0.submit("Where are the seed packets kept?") }
            + (try await wrapUpWorkerRun(context: nil) {
                try await $0.submitDocument(title: "Seed packets", brief: "Write a short note on where the seed packets are kept.", inputs: ["They are on shelf B3."])
            })
        let wide = NativeResearchSearch { query, _ in
            (0..<4).map { index in
                NativeResearchSource(n: 0, title: "Source \(query.count)-\(index)", url: "https://sources.test/\(query.count)/\(index)",
                                     content: "Finding \(query.count)-\(index). " + String(repeating: "Detail about quiet reading rooms. ", count: 60))
            }
        }
        let notes = try await wrapUpWorkerRun(context: 3_000, search: wide) { try await $0.submit("Compare quiet reading rooms") }
        let longQuestion = "Compare quiet reading rooms. " + ResourcePolicyFixture.inputs.prefix(6).joined(separator: " ")
        let researchCondense = try await wrapUpWorkerRun(context: 3_000) { try await $0.submit(longQuestion) }
        let documentCondense = try await wrapUpWorkerRun(context: 6_000) {
            try await $0.submitDocument(title: "Raised beds", brief: "Write a guide to the raised beds.", inputs: ResourcePolicyFixture.inputs)
        }
        func phases(_ jobs: [NativeTaskGenerationJob]) -> Set<String> {
            Set(jobs.map { $0.phase.split(separator: "-").first.map(String.init) ?? $0.phase })
        }
        try require(phases(small).isSuperset(of: ["plan", "review", "synthesize", "outline", "draft", "revise"]), "Every ordinary step was sent: \(phases(small).sorted())")
        try require(phases(notes).contains("notes"), "Research read its sources in notes: \(phases(notes).sorted())")
        try require(phases(researchCondense).contains("condense"), "Research condensed a long question: \(phases(researchCondense).sorted())")
        try require(phases(documentCondense).contains("condense"), "A document condensed long inputs: \(phases(documentCondense).sorted())")
        for job in small + notes + researchCondense + documentCondense {
            try require(job.messages.first?.role == "system" && NativeRequestShape.lateSystemIndex(job.messages) == nil,
                        "The \(job.phase) step has one opening system message")
        }
        return "every research and document step, notes and condensing included, opens with its only system message"
    }

    private static func wrapUpHandedOff() async throws -> String {
        let require = NativeTaskFixture.require
        let working = try NativeCompanionHarness(rules: [:], script: NativeDSHSelftest.garden)
        _ = try working.create()
        _ = try await working.runUntilSettled()
        let finishing = try NativeCompanionHarness(rules: [:]) { messages in
            let refused = NativeCompanionScriptedModel.toolResults(messages).count
            if refused <= NativeToolRepairs.maximumRepairs { return NativeCompanionScriptedModel.call("garden_status", "{broken", id: "broken-\(refused)") }
            return .text("I could not check the beds.")
        }
        _ = try finishing.create()
        _ = try await finishing.runUntilSettled()
        let requests = working.model.allRequests + finishing.model.allRequests
        try require(requests.count >= 4 && requests.contains { $0.contains { $0.role == "tool" } }, "Handed-off work sent requests carrying its results")
        try require(requests.allSatisfy { $0.first?.role == "system" && NativeRequestShape.lateSystemIndex($0) == nil },
                    "Every request for handed-off work opens with its only system message")
        try require(finishing.model.allRequests.contains { $0.first?.content.contains("this work stops here") == true },
                    "The closing request for handed-off work keeps its instruction in the opening system message")
        return "handed-off work keeps one opening system message, closing included"
    }

    private static func wrapUpStartedWork() async throws -> String {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let harness = try NativeTaskEngineHarness.make(repository: repository, counter: NativeTaskEngineCounter()) { _ in "unused" }
        let start = NativeTaskTools.definition(service: harness.service, origin: try NativeTaskFixture.origin(repository), profile: harness.profile,
                                               searchAvailable: { true }, didSave: { _ in })
        let run = try await wrapUpDrive([[NativeChatToolCall(id: "h-1", name: NativeTaskTools.toolName,
                                                             arguments: "{\"worker_type\":\"research\",\"objective\":\"Which shelf holds the packets?\",\"asked_for_in\":\"document\"}")],
                                         [wrapUpCall("l-1", "shelf_lookup", "Kale")], [wrapUpCall("l-2", "shelf_lookup", "Leeks")],
                                         [wrapUpCall("l-3", "shelf_lookup", "Beans")]],
                                        final: .fail(NativeChatClient.ClientError.http(500, NativeStrictTemplateTransport.refusal)), extra: [start])
        let text = run.final?.content ?? ""
        let saved = try repository.taskReferences(conversationID: nil).count
        try require(saved == 1 && run.final?.activities.first?.state == .succeeded, "The work was really saved: \(saved)")
        try require(text.contains(NativeToolLoop.changesHeading + "\n- Start research") && !text.contains("Nothing was changed"),
                    "Started work is listed as a change, never as nothing changed: \(text)")
        let general = NativeTaskTools.definition(service: harness.service, origin: try NativeTaskFixture.origin(repository), profile: harness.profile,
                                                 searchAvailable: { true }, allowedWorkerTypes: { [NativeTaskTools.generalWorkerType] },
                                                 general: { assignment in try NativeResearchTaskRequest(dot: NativeCompanionTaskPayload(assignment: assignment, mode: "manual")) },
                                                 didSave: { _ in })
        let ask = { (id: String) in
            [NativeChatToolCall(id: id, name: NativeTaskTools.toolName,
                                arguments: "{\"worker_type\":\"" + NativeTaskTools.generalWorkerType + "\",\"objective\":\"Water the beds \(id)\",\"asked_for_in\":\"document\"}")]
        }
        let late = try await wrapUpDrive([ask("g-1"), [wrapUpCall("l-1", "shelf_lookup", "Kale")], ask("g-3"), ask("g-4")],
                                         final: .fail(NativeChatClient.ClientError.interrupted), extra: [general])
        let lateText = late.final?.content ?? ""
        let notStarted = (late.final?.activities ?? []).filter { $0.result?.contains("\"started\":false") == true }.count
        try require(notStarted == 2, "Only the first hand-off started, and the ones after a lookup said they didn't: \(notStarted)")
        try require(lateText.contains(NativeToolLoop.changesHeading + "\n- Start") && !lateText.contains("times)"),
                    "Hand-offs that didn't start are never listed as changes: \(lateText)")
        let posting = NativeToolDefinition(id: "post_settings", name: "post_settings", title: "Save the settings",
            description: "Saves settings.", parameters: .object(["type": .string("object")]), confirmation: .none, timeout: .seconds(5),
            effect: .write, isAvailable: { true }, execute: { _ in .object(["saved": .bool(true), "started": .bool(false)]) })
        let ordinary = try await wrapUpDrive([[wrapUpCall("p-1", "post_settings", "Peas")], [wrapUpCall("l-1", "shelf_lookup", "Kale")],
                                              [wrapUpCall("l-2", "shelf_lookup", "Leeks")], [wrapUpCall("l-3", "shelf_lookup", "Beans")]],
                                             final: .fail(NativeChatClient.ClientError.interrupted), extra: [posting])
        let ordinaryText = ordinary.final?.content ?? ""
        try require(ordinaryText.contains(NativeToolLoop.changesHeading + "\n- Save the settings") && !ordinaryText.contains("Nothing was changed"),
                    "An ordinary write whose own result says started false is still a change: \(ordinaryText)")
        return "started work counts as a change in the fallback, work that didn't start doesn't, and other writes keep their own meaning"
    }

    private static func wrapUpStore() async throws -> String {
        let require = NativeTaskFixture.require
        let script = NativeWrapUpStoreTransport()
        let strict = NativeStrictTemplateTransport(script)
        let lookup = wrapUpTools()[0]
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: strict, repository: repository,
                              nativeEnabledToolIDs: [lookup.id], nativeToolRegistry: NativeToolRegistry(definitions: [lookup]),
                              artifactPersistenceEnabled: false)
        store.capturesPreferences = true
        store.newConversation()
        defer { store.conversationTurnLoop?.cancel() }
        try require(store.sendText(wrapUpPerson, fromComposer: true), "The message sends")
        try await NativeSessionFixture.eventually("The reply completes") {
            store.selected?.messages.last?.role == .assistant && store.selected?.messages.last?.state == .complete
        }
        let reply = store.selected?.messages.last?.text ?? ""
        try require(reply == NativeWrapUpStoreTransport.answer, "The chat that ran out of rounds shows the real answer: \(reply)")
        try require(strict.refused == 0 && strict.requests.allSatisfy { NativeRequestShape.lateSystemIndex($0) == nil },
                    "No request from the chat has a late system message")
        let closing = strict.requests.last { $0.first?.content.hasSuffix(NativeToolLoop.wrapUpInstruction) == true }
        try require(closing != nil, "The chat's closing request carries the instruction in its opening system message")
        try require(strict.requests.flatMap { $0 }.filter { $0.role != "system" }.allSatisfy { !$0.content.contains("Tool use has ended") },
                    "The instruction is never sent as a person's message")
        try require(script.classifierBodies.allSatisfy { !$0.contains("Tool use has ended") } && script.restrictionChecks.allSatisfy { !$0.contains("Tool use has ended") },
                    "Preference capture and the refusal list never read the instruction")
        return "a real chat that runs out of rounds gets its answer with no late system message"
    }
}
