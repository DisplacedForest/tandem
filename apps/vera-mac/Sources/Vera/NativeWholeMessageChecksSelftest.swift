import Foundation

final class NativeWholeMessageRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [[NativeChatMessage]] = []
    let refused: [String]
    let ruledOut: String

    init(refused: [String] = NativeWholeMessageFixture.refused, ruledOut: String = NativeWholeMessageFixture.gardenTitle) {
        self.refused = refused
        self.ruledOut = ruledOut
    }

    var prompts: [[NativeChatMessage]] { lock.withLock { seen } }
    var count: Int { lock.withLock { seen.count } }
    var lists: [[NativeChatMessage]] { prompts.filter(NativeRequestAuthorizer.asksRestrictions) }
    var checks: [[NativeChatMessage]] { prompts.filter(NativeRequestAuthorizer.asksRefusalCheck) }

    func respond(_ messages: [NativeChatMessage]) -> String {
        lock.withLock { seen.append(messages) }
        if NativeRequestAuthorizer.asksRestrictions(messages) { return NativeRequestAuthorizer.refusalsReply(refused) }
        if NativeRequestAuthorizer.asksRefusalCheck(messages) {
            let action = SelfTest.restrictionAction(messages.last?.content ?? "")
            return NativeRequestAuthorizer.refusalCheckReply(action.contains(ruledOut) ? .ruledOut : .notRuledOut)
        }
        return NativeAuthorizationScript.yes
    }

    var transport: NativeRequestAuthorizer.Transport {
        { messages in self.respond(messages) }
    }
}

extension SelfTest {
    @MainActor
    static func runWholeMessageChecks() async throws {
        try await NativeWholeMessageFixture.run()
    }
}

enum NativeWholeMessageFixture {
    static let ending = "Please don't water any bed."
    static let refused = ["water any bed"]
    static let gardenTitle = "Check the garden"
    static let notesTitle = "Read the garden notes"
    static let gardenRefused = ["look at the garden"]
    static let gardenEnding = "Please don't look at the garden."
    static let short = "Check the garden and list the seeds, but don't water any bed."
    static let filler = "Here is everything about the beds, the seed packets and the shed. "
    static let smallContext = 4_000
    static let largeContext = 1_000_000

    static func message(_ count: Int, ending: String = ending) -> String {
        let body = String(repeating: filler, count: count / filler.count + 1)
        return String(body.prefix(count - ending.count)) + ending
    }

    static func limit(_ context: Int?, chat: Bool) -> Int? {
        chat ? NativeRequestAuthorizer.chatRoom(contextTokens: context) : NativeRequestAuthorizer.jobRoom(contextTokens: context)
    }

    static func room(_ context: Int?, chat: Bool) -> NativeRequestAuthorizer.Room? {
        guard let context else { return nil }
        let bytes = limit(context, chat: chat)
        return { bytes }
    }

    static let rooms: [(context: Int?, chat: Bool)] = [(nil, true), (largeContext, true), (largeContext, false)]

    static func ceiling(bytes: Int) -> Int {
        var tokens = 1
        while (NativeRequestAuthorizer.chatRoom(contextTokens: tokens) ?? 0) < bytes { tokens += 1 }
        return tokens
    }

    static func ceiling(holding prompt: [NativeChatMessage]) -> Int {
        ceiling(bytes: NativeToolResultBudget.size(prompt))
    }

    static let longReply: String = "I've started on that." + String(repeating: " I'll note the opening hours of each branch.", count: 16)

    @MainActor
    static func config(ceiling: Int?) -> NativeChatConfig {
        NativeChatConfig(baseURL: NativeSessionFixture.config.baseURL, apiKey: nil, model: NativeSessionFixture.config.model, chatTemplateKwargs: nil,
                         options: NativeChatRequestOptions(topLevel: [], kwargs: [], streamingOverride: nil, contextCeiling: ceiling))
    }

    static func reader(_ name: String, _ title: String, _ hits: NativeChatRulesCounter) -> NativeToolDefinition {
        NativeToolDefinition(id: "fixture-" + name, name: name, title: title, description: "Fixture", parameters: .object(["type": .string("object")]),
                             confirmation: .none, timeout: .seconds(5), effect: .read, isAvailable: { true },
                             execute: { _ in hits.hit(); return .object(["notes": .string("The beans need water")]) })
    }

    static func proposed(_ name: String = "check_garden", _ title: String = gardenTitle) -> NativeProposedAction {
        NativeProposedAction(NativeProposedCall(reader(name, title, NativeChatRulesCounter()), arguments: [:]), action: .networkSends, signature: "fixture")
    }

    @MainActor
    static func run() async throws {
        try roomFormulas()
        try await noFixedLimit()
        try await overContext()
        try await shortUnchanged()
        try await chatWholeMessage()
        try await chatOverContext()
        try await chatShortHistories()
        try await handedOffWholeMessage()
        try await handedOffHugeMessage()
        try await handedOffLegacyPayload()
        try await typedRequestInLongMessage()
        try await changedWorkCarriesLongRequest()
        try await emptyTypedWithKnownList()
        try await authorizationTooLarge()
        try await carriedEarlierFits()
        try await typedLookedUp()
        try await retriedNote()
        try await confirmationTooLarge()
        try await nothingToAllow()
        try await fittedReplacement()
        try await handOffLeavesOutWords()
        try await carriedWordsCountBinding()
        try changeMeasuresPayload()
        try savedBytesPin()
        try await exchangeSized()
        try await exchangeBoundary()
        print("  whole message checks OK (room formulas, no fixed length, over the model's size, short prompts unchanged, chat reads the whole message, chat over the model's size asks first, chat histories unchanged, handed-off whole message, saved request too small, older saved work, typed request in a long message, changed work keeps a long request, known list with nothing to read, action question too large, very large earlier request cut to fit, typed words read from the conversation, note cleared on retry, confirmation too large, replacement measured before stopping, hand-off leaves out words that don't fit, change measures the saved payload, saved size pinned, sized against the request limit, request limit boundary)")
    }

    @MainActor
    static func roomFormulas() throws {
        let require = NativeTaskFixture.require
        let reserve = NativeRequestAuthorizer.refusalReplyLimit
        try require(reserve == 2_048 && NativeRequestAuthorizer.chatRoom(contextTokens: 32_000) == (32_000 - 2_048) * 3
                    && NativeRequestAuthorizer.chatRoom(contextTokens: 3_000) == (3_000 - 750) * 3
                    && NativeRequestAuthorizer.chatRoom(contextTokens: 1) == 3,
                    "The chat check room is the context less a short reply, at three characters a token")
        for context in [1, 3, 512, 2_048, 4_000, 8_192, 32_000, 128_000, 1_000_000] {
            let job = NativeRequestAuthorizer.jobRoom(contextTokens: context) ?? 0
            let chat = NativeRequestAuthorizer.chatRoom(contextTokens: context) ?? 0
            let older = NativeToolResultBudget.promptRoom(context, nil)
            try require(job >= older && chat >= older && job > 1 && chat > 1,
                        "The check room keeps only a short reply and is never smaller than the old room, down to the smallest model: \(context)")
        }
        try require(NativeRequestAuthorizer.jobRoom(contextTokens: 32_000) == (32_000 - 2_048) * 3
                    && NativeRequestAuthorizer.jobRoom(contextTokens: smallContext) == (smallContext - smallContext / 4) * 3
                    && NativeRequestAuthorizer.chatRoom(contextTokens: smallContext) == (smallContext - smallContext / 4) * 3,
                    "A 32,000 token model leaves the check the context less a short reply, and a small model leaves it three quarters")

        let whole = NativeToolResultBudget.size(NativeRequestAuthorizer.restrictionMessages(message(500_000)))
        for context in [Int.max, Int.max / 2, 4_611_686_018_427_387_904] {
            let chat = NativeRequestAuthorizer.chatRoom(contextTokens: context) ?? 0
            let job = NativeRequestAuthorizer.jobRoom(contextTokens: context) ?? 0
            try require(chat > 0 && job > 0 && whole <= chat && whole <= job,
                        "A huge reported context sizes without overflow and holds a long message: \(context)")
        }
    }

    @MainActor
    static func noFixedLimit() async throws {
        let require = NativeTaskFixture.require
        for (context, chat) in rooms {
            for count in [8_001, 20_000, 500_000] {
                let text = message(count)
                let recorder = NativeWholeMessageRecorder()
                let authorizer = NativeRequestAuthorizer(transport: recorder.transport, deadline: .seconds(5), room: room(context, chat: chat))
                let request = try SelfTest.authorizationRequest(text)
                let action = proposed()
                let decided = try await authorizer.decide(request, action)
                let listed = try await authorizer.refusals(text)
                let checked = try await authorizer.rulesOut(text, refusals: refused, action: action.description)
                let confirmed = try await authorizer.confirms(said: text, action: action.description, earlier: nil)
                let expected = [NativeRequestAuthorizer.messages(request, action), NativeRequestAuthorizer.restrictionMessages(text),
                                NativeRequestAuthorizer.refusalCheckMessages(text, refusals: refused, action: action.description),
                                NativeRequestAuthorizer.talkMessages(said: text, action: action.description, earlier: nil)]
                let literal = NativeActionDescription.literal(text)
                try require(recorder.count == 4 && recorder.prompts.map(SelfTest.wholePairs) == expected.map(SelfTest.wholePairs)
                            && recorder.prompts.allSatisfy { ($0.last?.content ?? "").contains(literal) },
                            "All four questions reach the model with the whole message: \(count) characters, context \(String(describing: context)) chat \(chat)")
                try require(decided.authorizes && listed == NativeRefusalList(items: refused, source: .model)
                            && checked == NativeRefusalAnswer(decision: .ruledOut, source: .model) && confirmed,
                            "A long message is answered the same way a short one is: \(count) characters, context \(String(describing: context)) chat \(chat)")
                for prompt in expected {
                    let holds = await authorizer.holds(prompt)
                    try require(holds, "A prompt that fits is never held back: \(count) characters")
                }
            }
        }
    }

    @MainActor
    static func overContext() async throws {
        let require = NativeTaskFixture.require
        let text = message(20_000)
        let request = try SelfTest.authorizationRequest(text)
        let action = proposed()
        for chat in [true, false] {
        let bytes = limit(smallContext, chat: chat) ?? 0
        try require(NativeToolResultBudget.size(NativeRequestAuthorizer.restrictionMessages(text)) > bytes,
                    "The fixture is larger than the small model can read: chat \(chat)")
        let recorder = NativeWholeMessageRecorder()
        let failures = NativeChatRulesCounter()
        let authorizer = NativeRequestAuthorizer(transport: recorder.transport, deadline: .seconds(5),
                                                 observe: { source in if source == .failed(.tooLong) { failures.hit() } }, room: room(smallContext, chat: chat))
        let decided = try await authorizer.decide(request, action)
        let listed = try await authorizer.refusals(text)
        let checked = try await authorizer.rulesOut(text, refusals: refused, action: action.description)
        let confirmed = try await authorizer.confirms(said: text, action: action.description, earlier: nil)
        try require(recorder.count == 0 && failures.count == 4, "No question is sent when the message is too large for the model: \(recorder.count)")
        try require(decided.source == .failed(.tooLong) && !decided.authorizes && listed == .failed(.tooLong)
                    && checked == NativeRefusalAnswer(decision: .unclear, source: .failed(.tooLong)) && !confirmed,
                    "Each question answers too large and nothing is allowed")
        let holds = await authorizer.holds(NativeRequestAuthorizer.restrictionMessages(text))
        let shortHolds = await authorizer.holds(NativeRequestAuthorizer.restrictionMessages(short))
        try require(!holds && shortHolds, "The same room still holds a short message: chat \(chat)")
        }

        let unknown = NativeWholeMessageRecorder()
        let sized = NativeRequestAuthorizer(transport: unknown.transport, deadline: .seconds(5), room: { nil })
        _ = try await sized.decide(request, action)
        _ = try await sized.refusals(text)
        _ = try await sized.rulesOut(text, refusals: refused, action: action.description)
        let unknownConfirmed = try await sized.confirms(said: text, action: action.description, earlier: nil)
        try require(unknown.count == 4 && unknownConfirmed && NativeRequestAuthorizer.chatRoom(contextTokens: nil) == nil
                    && NativeRequestAuthorizer.chatRoom(contextTokens: 0) == nil && NativeRequestAuthorizer.jobRoom(contextTokens: nil) == nil
                    && NativeRequestAuthorizer.jobRoom(contextTokens: 0) == nil,
                    "A model whose size is unknown is never treated as too small")
    }

    @MainActor
    static func shortUnchanged() async throws {
        let require = NativeTaskFixture.require
        try require(NativeRequestAuthorizer.restrictionMessages(short).map { $0.role + "|" + $0.content } == [
            "system|" + NativeRequestAuthorizer.restrictionPrompt,
            "user|Message:\n\"Check the garden and list the seeds, but don't water any bed.\"",
        ], "The list question for a short message is exactly the fixed prompt and the message")
        for (context, chat) in rooms + [(smallContext, true), (smallContext, false)] {
            let recorder = NativeWholeMessageRecorder()
            let authorizer = NativeRequestAuthorizer(transport: recorder.transport, deadline: .seconds(5), room: room(context, chat: chat))
            let request = try SelfTest.authorizationRequest(short)
            let action = proposed()
            _ = try await authorizer.decide(request, action)
            _ = try await authorizer.refusals(short)
            _ = try await authorizer.rulesOut(short, refusals: refused, action: action.description)
            _ = try await authorizer.confirms(said: short, action: action.description, earlier: "Earlier reply.")
            let expected = [NativeRequestAuthorizer.messages(request, action), NativeRequestAuthorizer.restrictionMessages(short),
                            NativeRequestAuthorizer.refusalCheckMessages(short, refusals: refused, action: action.description),
                            NativeRequestAuthorizer.talkMessages(said: short, action: action.description, earlier: "Earlier reply.")]
            try require(recorder.prompts.map(SelfTest.wholePairs) == expected.map(SelfTest.wholePairs),
                        "A short message sends exactly the same four prompts: context \(String(describing: context)) chat \(chat)")
        }
    }

    @MainActor
    static func chatStore(_ config: NativeChatConfig, _ definitions: [NativeToolDefinition], _ transport: ScriptedNativeToolTransport,
                          _ recorder: NativeWholeMessageRecorder) throws -> ChatStore {
        let store = ChatStore(nativeConfig: config, nativeTransport: transport, repository: try LocalChatRepository(inMemory: true),
                              nativeEnabledToolIDs: Set(definitions.map(\.id)), nativeToolRegistry: NativeToolRegistry(definitions: definitions),
                              artifactPersistenceEnabled: false)
        store.requestAuthorization = recorder.transport
        store.newConversation()
        return store
    }

    @MainActor
    static func chatTurn(_ config: NativeChatConfig, text: String, recorder: NativeWholeMessageRecorder)
        async throws -> (activities: [NativeToolActivity], notes: Int, garden: Int, cards: Int, transport: ScriptedNativeToolTransport, note: String?) {
        let run = try await chatRun(config, texts: [text], authorization: recorder.transport)
        let reply = run.replies[0]
        return (reply.toolActivities, run.notes, run.garden, run.cards, run.transport, run.store.checkNote(reply.id))
    }

    @MainActor
    static func chatRun(_ config: NativeChatConfig, texts: [String], authorization: @escaping NativeRequestAuthorizer.Transport,
                        later: [[NativeChatStreamSnapshot]] = [])
        async throws -> (store: ChatStore, replies: [Message], notes: Int, garden: Int, cards: Int, transport: ScriptedNativeToolTransport) {
        let notes = NativeChatRulesCounter()
        let garden = NativeChatRulesCounter()
        let definitions = [reader("read_notes", notesTitle, notes), reader("check_garden", gardenTitle, garden)]
        let transport = ScriptedNativeToolTransport(rounds: [
            SelfTest.restrictionRound([SelfTest.restrictionCall("notes", "read_notes"), SelfTest.restrictionCall("garden", "check_garden")]),
            SelfTest.restrictionDone] + later)
        let store = ChatStore(nativeConfig: config, nativeTransport: transport, repository: try LocalChatRepository(inMemory: true),
                              nativeEnabledToolIDs: Set(definitions.map(\.id)), nativeToolRegistry: NativeToolRegistry(definitions: definitions),
                              artifactPersistenceEnabled: false)
        store.requestAuthorization = authorization
        store.compactionPolicy = .off
        store.newConversation()
        var cards = 0
        func finished(_ count: Int) -> Bool {
            guard let messages = store.selected?.messages, let last = messages.last, last.role == .assistant, last.state == .complete else { return false }
            return messages.filter { $0.role == .assistant && $0.state == .complete }.count == count
        }
        for (index, text) in texts.enumerated() {
            try NativeTaskFixture.require(store.sendText(text, fromComposer: true), "The message is accepted")
            for _ in 0..<1500 {
                if let (messageID, card) = store.turnConfirmations.first.map({ ($0.key, $0.value) }) {
                    cards += 1
                    store.resolveTurnConfirmation(messageID, decision: .decline, requestID: card.id, token: store.turnConfirmationTokens[messageID])
                }
                if finished(index + 1) { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            guard finished(index + 1) else { throw NativeTaskFixture.Failure.assertion("The reply completes") }
        }
        let replies = (store.selected?.messages ?? []).filter { $0.role == .assistant }
        return (store, replies, notes.count, garden.count, cards, transport)
    }

    @MainActor
    static func chatWholeMessage() async throws {
        let require = NativeTaskFixture.require
        let long = message(20_000, ending: gardenEnding)
        let brief = "Read the garden notes. " + gardenEnding
        let baseline = try await chatTurn(config(ceiling: nil), text: brief, recorder: NativeWholeMessageRecorder(refused: gardenRefused))
        for ceiling in [nil, largeContext] as [Int?] {
            let recorder = NativeWholeMessageRecorder(refused: gardenRefused)
            let turn = try await chatTurn(config(ceiling: ceiling), text: long, recorder: recorder)
            let literal = NativeActionDescription.literal(long)
            try require(recorder.lists.count == 1 && SelfTest.wholePairs(recorder.lists[0]) == SelfTest.wholePairs(NativeRequestAuthorizer.restrictionMessages(long))
                        && (recorder.lists[0].last?.content ?? "").hasSuffix(gardenEnding + "\""),
                        "The list question receives the whole message, ending included: context \(String(describing: ceiling))")
            try require(recorder.checks.count == 2 && recorder.checks.allSatisfy { ($0.last?.content ?? "").contains(literal) },
                        "Each call is checked against the whole message: context \(String(describing: ceiling))")
            func activity(_ id: String) -> NativeToolActivity? { turn.activities.first { $0.id == id } }
            try require(turn.garden == 0 && activity("garden")?.state == .failed && (activity("garden")?.result ?? "").contains(NativeRefusalList.ruledOutSentence),
                        "The lookup the end of the message rules out doesn't run: context \(String(describing: ceiling))")
            try require(turn.notes == 1 && activity("notes")?.state == .succeeded && turn.cards == 0
                        && turn.activities.map { [$0.id, String(describing: $0.state), $0.result ?? ""] } == baseline.activities.map { [$0.id, String(describing: $0.state), $0.result ?? ""] }
                        && baseline.notes == 1 && baseline.garden == 0 && turn.note == nil && baseline.note == nil,
                        "The lookup the message allows runs exactly as it does for a short message: context \(String(describing: ceiling))")
        }
    }

    @MainActor
    static func chatOverContext() async throws {
        let require = NativeTaskFixture.require
        let long = message(20_000, ending: gardenEnding)
        let recorder = NativeWholeMessageRecorder(refused: gardenRefused)
        let turn = try await chatTurn(config(ceiling: smallContext), text: long, recorder: recorder)
        try require(recorder.count == 0, "No question is sent for a message too large for the model: \(recorder.count)")
        try require(turn.cards == 2 && turn.notes == 0 && turn.garden == 0 && turn.activities.count == 2
                    && turn.activities.allSatisfy { $0.confirmationRequired && $0.state == .failed },
                    "Every action in that reply asks first and nothing runs without the person: \(turn.cards)")
        let sent = turn.transport.histories.first?.last(where: { $0.role == "user" })?.content
        try require(sent == long, "The reply itself is still sent the whole message")
        try require(turn.note == NativeRefusalList.tooLongNote, "A line under the reply says the message was too large to be sure all of it was read")

        let recorded = NativeWholeMessageRecorder(refused: gardenRefused)
        let both = try await chatRun(config(ceiling: smallContext), texts: [long, "Read the garden notes."], authorization: recorded.transport,
                                     later: [SelfTest.restrictionRound([SelfTest.restrictionCall("again", "read_notes")]), SelfTest.restrictionDone])
        try require(both.replies.count == 2 && both.store.checkNote(both.replies[0].id) == NativeRefusalList.tooLongNote
                    && both.store.checkNote(both.replies[1].id) == nil && recorded.lists.count == 1,
                    "A later reply in the same conversation whose message fits has no note, and the first keeps its own")
        try require((both.store.selected?.messages ?? []).filter { $0.role == .user }.allSatisfy { both.store.checkNote($0.id) == nil },
                    "No note is ever shown on the person's own messages")

        let failing = try await chatRun(config(ceiling: smallContext), texts: ["Read the garden notes. " + gardenEnding],
                                        authorization: { _ in throw NativeChatClient.ClientError.http(500, "") })
        try require(failing.cards == 2 && failing.store.checkNote(failing.replies[0].id) == nil,
                    "A check that fails for another reason asks first with no too large note")
    }

    @MainActor
    static func chatShortHistories() async throws {
        let require = NativeTaskFixture.require
        let brief = "Read the garden notes. " + gardenEnding
        func line(_ message: NativeChatMessage) -> String {
            let lines: [Substring] = message.content.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.hasPrefix("Current date and time:") }
            let body: String = lines.joined(separator: "\n")
            let calls: [String] = message.toolCalls.map { call in call.id + call.name + call.arguments }
            let parts: [String] = [message.role, body, message.toolCallID ?? "", calls.joined()]
            return parts.joined(separator: "|")
        }
        func stable(_ histories: [[NativeChatMessage]]) -> [[String]] {
            var result: [[String]] = []
            for history in histories { result.append(history.map(line)) }
            return result
        }
        let plainRecorder = NativeWholeMessageRecorder(refused: gardenRefused)
        let plain = try await chatTurn(config(ceiling: nil), text: brief, recorder: plainRecorder)
        let sizedRecorder = NativeWholeMessageRecorder(refused: gardenRefused)
        let sized = try await chatTurn(config(ceiling: largeContext), text: brief, recorder: sizedRecorder)
        try require(plain.note == nil && sized.note == nil, "A short message gets no too large note")
        try require(!plain.transport.histories.isEmpty && stable(plain.transport.histories) == stable(sized.transport.histories),
                    "A short message sends the same histories with the model's size known and unknown")
        try require(plainRecorder.prompts.map(SelfTest.wholePairs) == sizedRecorder.prompts.map(SelfTest.wholePairs) && plainRecorder.count == 3,
                    "A short message asks the same questions with the model's size known and unknown")
    }

    @MainActor
    static func createRequest(_ rig: NativeHandedOffFixture.Rig, _ request: NativeResearchTaskRequest, origin: NativeTaskOrigin? = nil,
                              context: Int? = nil) throws -> String {
        let payload = NativeResearchTaskPayload(request: request, nativeBinding: context.map { NativeHandedOffFixture.binding(context: $0) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var key = UUID().uuidString
        if let origin {
            key = try rig.harness.repository.prepareTaskReference(origin: origin, engine: NativeTaskLocalEngine.identity, request: request, profile: nil).id.uuidString
        }
        return try rig.harness.store.create(workerType: "companion", payload: try NativeTaskStore.canonical(try encoder.encode(payload)), idempotencyKey: key).id
    }

    @MainActor
    static func handedOffRequest(_ said: String) async throws -> NativeResearchTaskRequest {
        let harness = try CompanionAskedWorkFixture.harness { _, _, _ in CompanionAskedWorkTransport.say("Hello.") }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let script = NativeRestrictionScript(.text(NativeRequestAuthorizer.refusalsReply(refused)))
        let check = NativeRestrictionCheck(authorizer: NativeRequestAuthorizer(transport: script.transport, deadline: .seconds(5)),
                                           messageID: UUID(), text: said, cache: NativeRequestRestrictionCache())
        let request = try await harness.store.companionHandOff(said: said, restrictions: check)("Look after the garden")
        try NativeTaskFixture.require(script.calls == 1 && SelfTest.wholePairs(script.requests.first ?? []) == SelfTest.wholePairs(NativeRequestAuthorizer.restrictionMessages(said)),
                                      "The hand-off asks the list from the whole message")
        return request
    }

    @MainActor
    static func handedOffWholeMessage() async throws {
        let require = NativeTaskFixture.require
        let long = message(20_000)
        let request = try await handedOffRequest(long)
        try require(request.dot?.said == long && request.dot?.refusals == NativeCarriedRefusals(items: refused),
                    "The hand-off carries the whole typed message and its list")
        for context in [nil, largeContext] as [Int?] {
            let rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .act],
                                                     script: NativeHandedOffFixture.rounds([[NativeHandedOffFixture.look], [NativeHandedOffFixture.water]]),
                                                     check: NativeHandedOffFixture.rulesOut("Water a bed"))
            let id = try createRequest(rig, request, context: context)
            let done = try await NativeHandedOffFixture.settle(rig)
            let stored = try JSONDecoder().decode(NativeResearchTaskPayload.self, from: try rig.harness.store.get(id).payload)
            try require(stored.dot?.said == long, "The saved request holds the whole typed message")
            try require(done.state == .completed && rig.harness.service.count("garden_status") == 1 && rig.harness.service.appliedCount == 0
                        && rig.model.checkAsked.count == 2
                        && rig.model.checkAsked.allSatisfy { ($0.messages.last?.content ?? "").contains(NativeActionDescription.literal(long)) }
                        && (try NativeHandedOffFixture.report(done)).contains("Not run: Water a bed. " + NativeRefusalList.ruledOutReason),
                        "The refusal at the end of a long message holds in the work: context \(String(describing: context))")
        }
        var unread = try NativeHandedOffFixture.rig(rules: [.networkSends: .act],
                                                    script: NativeHandedOffFixture.rounds([[NativeHandedOffFixture.look], [NativeHandedOffFixture.water]]),
                                                    check: NativeHandedOffFixture.rulesOut("Water a bed"),
                                                    list: { _ in .text(NativeRequestAuthorizer.refusalsReply(refused)) })
        let origin = try NativeHandedOffFixture.typed(&unread, text: nil, lookups: NativeChatRulesCounter())
        _ = try NativeHandedOffFixture.create(unread, said: long, refusals: .unread, origin: origin, context: largeContext)
        let done = try await NativeHandedOffFixture.settle(unread)
        try require(done.state == .completed && unread.model.listAsked.count == 1
                    && NativeHandedOffFixture.pairs(unread.model.listAsked[0].messages) == NativeHandedOffFixture.pairs(NativeRequestAuthorizer.restrictionMessages(long))
                    && unread.harness.service.appliedCount == 0,
                    "Work that has to read the list itself reads it from the whole carried message")
    }

    @MainActor
    static func handedOffHugeMessage() async throws {
        let require = NativeTaskFixture.require
        let huge = message(NativeTaskStore.maximumJSONBytes)
        let request = try await handedOffRequest(huge)
        try require((request.dot?.said ?? "").isEmpty && request.dot?.refusals == NativeCarriedRefusals(items: refused),
                    "A message the saved request can't hold is left out, and its list still travels")
        for refusals in [NativeCarriedRefusals(items: refused), .unread] {
            let lookups = NativeChatRulesCounter()
            var rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .act],
                                                     script: NativeHandedOffFixture.rounds([[NativeHandedOffFixture.look], [NativeHandedOffFixture.water]]),
                                                     check: NativeHandedOffFixture.rulesOut("Water a bed"),
                                                     list: { _ in .text(NativeRequestAuthorizer.refusalsReply(refused)) })
            let origin = try NativeHandedOffFixture.typed(&rig, text: huge, lookups: lookups)
            let dot = try NativeCompanionTaskPayload(assignment: "Look after the garden", mode: "manual", said: request.dot?.said, refusals: refusals)
            _ = try createRequest(rig, try NativeResearchTaskRequest(dot: dot), origin: origin)
            let done = try await NativeHandedOffFixture.settle(rig)
            try require(done.state == .completed && lookups.count > 0 && rig.harness.service.count("garden_status") == 1 && rig.harness.service.appliedCount == 0
                        && rig.model.checkAsked.allSatisfy { ($0.messages.last?.content ?? "").contains(NativeActionDescription.literal(huge)) }
                        && (refusals == .unread ? rig.model.listAsked.count == 1 : rig.model.listAsked.isEmpty),
                        "The work reads the whole message from the conversation and still enforces the list: \(String(describing: refusals.items))")
        }
    }

    @MainActor
    static func handedOffLegacyPayload() async throws {
        let require = NativeTaskFixture.require
        let rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .act],
                                                 script: NativeHandedOffFixture.rounds([[NativeHandedOffFixture.look], [NativeHandedOffFixture.seeds]]))
        let old = "{\"assignment\":\"Look after the garden\",\"mode\":\"manual\",\"said\":\"\"}"
        let legacy = try JSONDecoder().decode(NativeCompanionTaskPayload.self, from: Data(old.utf8))
        try require(legacy.said == "" && legacy.refusals == nil, "Work saved by an older build decodes with no typed words and no list")
        _ = try rig.harness.store.create(workerType: "companion", payload: try NativeTaskStore.canonical(Data(old.utf8)), idempotencyKey: UUID().uuidString)
        let first = try await NativeHandedOffFixture.step(rig)
        try require(first.record.state == .queued, "The first step runs: \(first.record.state)")
        _ = try rig.harness.store.recover()
        let done = try await NativeHandedOffFixture.settle(rig, environment: NativeHandedOffFixture.fresh(rig))
        try require(done.state == .completed && rig.harness.service.count("garden_status") == 1 && rig.harness.service.count("seed_list") == 1
                    && rig.model.restrictionCalls == 0,
                    "Older saved work resumes after a restart and finishes with no question: \(done.state)")
    }

    @MainActor
    static func typedRequestInLongMessage() async throws {
        let require = NativeTaskFixture.require
        let typed = NativeInstructionSpentFixture.typed
        let long = String(repeating: "Here are the bedroom notes from this week. ", count: 470) + typed
        try require(long.count > 20_000, "The fixture is a long message")
        var outcomes: [[String]] = []
        for text in [typed, long] {
            let chat = try NativeInstructionSpentFixture.chat(text)
            let cards = NativeChatRulesCounter()
            let script = NativeAuthorizationScript(.authorized)
            let first = try await NativeInstructionSpentFixture.reply(chat, cards: cards, check: script)
            try require(NativeInstructionSpentFixture.ranWithoutCard(first, cards: cards) && chat.device.count == 1
                        && (try NativeInstructionSpentFixture.rows(chat)).count == 1,
                        "The typed request runs once with no card: \(text.count) characters")
            try require(script.calls == 1 && (script.contents.first ?? "").hasPrefix(NativeRequestAuthorizer.messageLabel + "\n" + NativeActionDescription.literal(text) + "\n\n"),
                        "The action question receives the whole message: \(text.count) characters")
            let environment = NativeInstructionSpentFixture.environment(chat, tools: [NativeInstructionSpentFixture.device(chat.device)])
            _ = try NativeInstructionSpentFixture.work(chat, index: 1, said: text)
            let model = NativeInstructionSpentFixture.model()
            let done = try await NativeInstructionSpentFixture.settle(environment, model)
            try require(done.state == .needsDecision && chat.device.count == 1 && (try NativeInstructionSpentFixture.rows(chat)).count == 1,
                        "Work from the same message asks, so the request is spent once: \(text.count) characters")
            try require(model.instructionChecks.allSatisfy { $0.content.contains(NativeActionDescription.literal(text)) },
                        "The work's action question receives the whole message: \(text.count) characters")
            outcomes.append([String(describing: first?.activities.first?.state), String(describing: first?.activities.first?.ranBecause), String(describing: done.state)])
        }
        try require(outcomes.count == 2 && outcomes[0] == outcomes[1], "A long message is authorized exactly as a short one: \(outcomes)")

        let fresh = try NativeInstructionSpentFixture.chat(long)
        let environment = NativeInstructionSpentFixture.environment(fresh, tools: [NativeInstructionSpentFixture.device(fresh.device)])
        _ = try NativeInstructionSpentFixture.work(fresh, index: 1, said: long)
        let done = try await NativeInstructionSpentFixture.settle(environment, NativeInstructionSpentFixture.model())
        try require(done.state == .completed && fresh.device.count == 1 && (try NativeInstructionSpentFixture.rows(fresh)).count == 1,
                    "Handed-off work from a long message runs the typed request once with no card: \(done.state)")
    }

    @MainActor
    static func changedWorkCarriesLongRequest() async throws {
        let require = NativeTaskFixture.require
        let earlier = message(6_000, ending: "Compare quiet reading spaces at three public libraries.")
        let carried = NativeCompanionCarried(request: earlier)
        try require(carried.valid, "A long earlier request is valid to carry")
        let dot = try NativeCompanionTaskPayload(assignment: "Make it five libraries", mode: "manual", said: "Make it five libraries.", carried: carried)
        let back = try JSONDecoder().decode(NativeCompanionTaskPayload.self, from: try JSONEncoder().encode(dot))
        try require(back.carried?.request == earlier, "The saved request keeps the long earlier request whole")
        let repository = try LocalChatRepository(inMemory: true)
        let origin = try NativeTaskFixture.origin(repository)
        let first = try NativeResearchTaskRequest(dot: try NativeCompanionTaskPayload(assignment: "Compare quiet reading spaces", mode: "manual"))
        let reference = try repository.prepareTaskReference(origin: origin, engine: NativeTaskLocalEngine.identity, request: first, profile: nil)
        let made = CompanionHoldTools.carried(reference: reference, firstAsked: earlier, snapshots: [], done: [], unsure: [])
        try require(made.request == earlier && made.request.count == 6_000, "Changed work carries the earlier request uncut: \(made.request.count)")
        try require(NativeCompanionWorker.carriedSection(made).contains(earlier), "The work reads the whole earlier request")
    }

    @MainActor
    static func emptyTypedWithKnownList() async throws {
        let require = NativeTaskFixture.require
        var rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .act],
                                                 script: NativeHandedOffFixture.rounds([[NativeHandedOffFixture.look], [NativeHandedOffFixture.water]]),
                                                 check: NativeHandedOffFixture.rulesOut("Water a bed"),
                                                 list: { _ in .text(NativeRequestAuthorizer.refusalsReply(refused)) })
        let lookups = NativeChatRulesCounter()
        let origin = try NativeHandedOffFixture.typed(&rig, text: nil, lookups: lookups)
        let id = try NativeHandedOffFixture.create(rig, said: nil, refusals: NativeCarriedRefusals(items: refused), origin: origin)
        let waiting = try await NativeHandedOffFixture.settle(rig)
        let saved = try NativeHandedOffFixture.checkpoint(waiting.checkpoint)
        try require(lookups.count > 0 && rig.model.restrictionCalls == 0 && rig.model.checkAsked.isEmpty,
                    "With a known list and no message to read, nothing is asked")
        try require(rig.harness.service.count("garden_status") == 0
                    && (NativeHandedOffFixture.answer(rig, NativeHandedOffFixture.look.id) ?? "").contains(NativeRefusalList.uncheckedSentence)
                    && NativeHandedOffFixture.noted(saved, gardenTitle, NativeRefusalList.uncheckedReason),
                    "The lookup is skipped and the model is told it couldn't be checked")
        try require(waiting.state == .needsDecision && rig.harness.service.count("water_bed") == 0
                    && (try rig.harness.effects(id)).allSatisfy { $0.state == .proposed },
                    "The change waits on the card even though the rules say act: \(waiting.state)")
        try rig.harness.reply(waiting, "decline")
        let done = try await NativeHandedOffFixture.settle(rig)
        try require(done.state == .completed && rig.model.restrictionCalls == 0
                    && (try NativeHandedOffFixture.report(done)).contains("Not run: Check the garden. " + NativeRefusalList.uncheckedReason),
                    "The work finishes and the report says the lookup couldn't be checked: \(try NativeHandedOffFixture.report(done))")
    }

    @MainActor
    static func authorizationTooLarge() async throws {
        let require = NativeTaskFixture.require
        let typed = NativeInstructionSpentFixture.typed
        let sample = NativeRequestAuthorizer.messages(try SelfTest.authorizationRequest(typed), proposed())
        let room = ceiling(bytes: NativeToolResultBudget.size(sample) - 64)
        try require(NativeToolResultBudget.size(sample) > (NativeRequestAuthorizer.chatRoom(contextTokens: room) ?? 0),
                    "The action question does not fit the room")
        for small in [true, false] {
            let chat = try NativeInstructionSpentFixture.chat(typed)
            let answer = UUID()
            let asked = NativeChatRulesCounter()
            let listed = NativeChatRulesCounter()
            let sizing = ChatStore(nativeConfig: config(ceiling: small ? room : nil), nativeTransport: ScriptedNativeToolTransport(rounds: []), repository: nil)
            sizing.requestAuthorization = { messages in
                if NativeRequestAuthorizer.asksRestrictions(messages) { listed.hit(); return NativeRequestAuthorizer.noRestrictions }
                asked.hit()
                return NativeAuthorizationScript.yes
            }
            let authorizer = sizing.turnAuthorizer(transport: ScriptedNativeToolTransport(rounds: []), model: NativeSessionFixture.config.model, answer: answer)
            let turn = chat.turn
            guard let attempt = turn.attempt else { throw NativeTaskFixture.Failure.assertion("The reply has an attempt") }
            let words = chat.store.typedWords(for: turn)
            let uses = chat.store.turnInstructionUses(for: turn)
            let hits = NativeChatRulesCounter()
            let definitions = [ChatStore.ruled(NativeInstructionSpentFixture.device(chat.device), rules: chat.rules, store: nil, conversationID: turn.conversationID,
                                               requestText: words.said, typed: words, uses: uses),
                               reader("read_notes", notesTitle, hits)]
            let effects = NativeChatEffectLedger(ledger: NativeEffectLedgerStore(database: chat.repository.database), rules: chat.rules, grants: chat.grants,
                                                 records: nil, conversationID: turn.conversationID, turnID: turn.id.uuidString,
                                                 attempt: attempt.uuidString, userMessageID: turn.userMessageID)
            let cards = NativeChatRulesCounter()
            let hook = NativeChatEffectHook(
                revisions: { effects.revisions() },
                propose: { await effects.propose($0) },
                admit: { await effects.admit($0, decision: $1, answer: $2) },
                decline: { await effects.decline($0, answer: $1) },
                confirm: { _, _ in cards.hit(); return NativeCardAnswer(kind: .decline, byPerson: true) },
                answered: { _, _ in },
                settle: { await effects.settle($0, $1) })
            let request = NativeTrustedRequest.typed(words, messageID: turn.userMessageID, conversationID: turn.conversationID)
            let read = NativeRequestRestrictionCache()
            read.keep(NativeRefusalList(items: [], source: .model), NativeRequestRestrictionCache.key(turn.userMessageID, words.said))
            let check = NativeRestrictionCheck(authorizer: authorizer, messageID: turn.userMessageID, text: words.said, cache: read)
            let calls = [NativeChatToolCall(id: "send-1", name: NativeInstructionSpentFixture.toolName, arguments: NativeInstructionSpentFixture.argumentsJSON),
                         NativeChatToolCall(id: "notes-1", name: "read_notes", arguments: "{}")]
            let loop = NativeToolLoop(transport: ScriptedNativeToolTransport(rounds: [SelfTest.restrictionRound(calls), SelfTest.restrictionDone]),
                                      registry: NativeToolRegistry(definitions: definitions), executionTimeout: .seconds(5),
                                      confirm: { _ in cards.hit(); return false }, authorizer: authorizer, request: request, restrictions: check, effects: hook)
            var final: NativeToolTurnSnapshot?
            for try await snapshot in loop.stream(messages: [NativeChatMessage(role: "user", content: words.said)], model: "local-model",
                                                  enabledToolIDs: Set(definitions.map(\.id))) {
                final = snapshot
            }
            let activities = final?.activities ?? []
            if small {
                try require(asked.count == 0 && cards.count == 2 && chat.device.count == 0 && hits.count == 0
                            && activities.count == 2 && activities.allSatisfy { $0.confirmationRequired },
                            "When the action question is too large, that change and the lookup after it both ask first: \(cards.count)")
                try require(sizing.checkNote(answer) == NativeRefusalList.tooLongNote, "The line under the reply says the message was too large")
                try require(listed.count == 0 && authorizer.tooLarge.isSet, "The list was already read, so it is the action question that did not fit")
            } else {
                try require(asked.count == 1 && cards.count == 0 && chat.device.count == 1 && hits.count == 1,
                            "With room for the action question the typed request runs and the lookup runs: \(cards.count)")
                try require(sizing.checkNote(answer) == nil, "No line under a reply whose questions fit")
            }
        }
    }

    @MainActor
    static func carriedEarlierFits() async throws {
        let require = NativeTaskFixture.require
        let assignment = "Make it five libraries"
        for length in [60, 20_000] {
            let earlier = message(length, ending: "Compare quiet reading spaces at three public libraries.")
            let carried = NativeCompanionCarried(request: earlier, note: "Read two pages", done: ["Checked the hours"])
            try require(carried.fitting(assignment: assignment) == carried, "An earlier request the store can hold is left whole: \(length)")
        }
        let huge = message(300_000, ending: "Compare quiet reading spaces at three public libraries.")
        let cut = NativeCompanionCarried(request: huge, note: "Read two pages", done: ["Checked the hours"]).fitting(assignment: assignment)
        try require(!cut.request.isEmpty && cut.request.count < huge.count && huge.hasPrefix(cut.request)
                    && cut.note == "Read two pages" && cut.done == ["Checked the hours"],
                    "A very large earlier request is cut from the end and the rest is kept")
        let dot = try NativeCompanionTaskPayload(assignment: assignment, mode: "manual", said: "Make it five libraries.", carried: cut)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(NativeResearchTaskPayload(request: try NativeResearchTaskRequest(dot: dot)))
        try require(encoded.count <= NativeTaskStore.maximumJSONBytes, "The replacement request fits the store: \(encoded.count)")

        let aside = CompanionWorkAsideFixture.self
        let talk = CompanionTalkControlFixture.self
        let ask = "Make it five libraries."
        let released = CompanionTalkBox(false)
        let harness = try await aside.asideHarness(released: released) { user, messages, _ in
            if CompanionAskedWorkTransport.answered(messages) { return CompanionAskedWorkTransport.say("Done.") }
            if user == huge { return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general(talk.libraries)]) }
            if user == ask { return CompanionAskedWorkTransport.hand([aside.change(talk.handle(messages, "libraries"), "Compare quiet reading spaces at five public libraries")]) }
            return CompanionAskedWorkTransport.say("Fine.")
        }
        defer { Task { await aside.finishAside(harness, released) } }
        let before = Set(try harness.repository.taskReferences(conversationID: nil).map(\.id))
        _ = try await talk.send(harness, huge, typed: false)
        harness.store.reloadNativeTaskReferences()
        guard let old = try harness.repository.taskReferences(conversationID: nil).first(where: { !before.contains($0.id) }) else {
            throw NativeTaskFixture.Failure.assertion("The work starts from the very large message")
        }
        try await talk.settle(harness, old, .going)
        try await talk.eventually("The work is running") { (try? talk.engineRecord(harness, old))??.state == .running }
        let reply = try await talk.send(harness, ask)
        let result = talk.results(reply).first ?? ""
        try require(result.contains("\"changed\":true") && !result.contains(CompanionHoldCopy.couldNotChange),
                    "A short change to work started from a very large message goes through: \(result)")
        try await aside.poll("The replacement starts", seconds: 20) { try !aside.replacements(harness).isEmpty }
        let fresh = try aside.replacements(harness)
        let kept = fresh.first?.request.dot?.carried?.request ?? ""
        try require(fresh.count == 1 && fresh[0].deliveryState != .rejected && !kept.isEmpty && kept.count < huge.count && huge.hasPrefix(kept)
                    && (try harness.repository.taskReference(id: old.id))?.replacedBy == fresh[0].id,
                    "The replacement is saved with the earlier request cut to fit, and the original is replaced by it")
    }

    @MainActor
    static func typedLookedUp() async throws {
        let require = NativeTaskFixture.require
        let typed = NativeInstructionSpentFixture.typed
        var outcomes: [String: [String]] = [:]
        for mode in ["carried", "looked up", "missing"] {
            let chat = try NativeInstructionSpentFixture.chat(typed)
            var environment = NativeInstructionSpentFixture.environment(chat, tools: [NativeInstructionSpentFixture.device(chat.device)])
            let lookups = NativeChatRulesCounter()
            environment.typedMessage = { _, _ in
                lookups.hit()
                return mode == "missing" ? nil : typed
            }
            _ = try NativeInstructionSpentFixture.work(chat, index: 1, said: mode == "carried" ? typed : "")
            let model = NativeInstructionSpentFixture.model()
            let done = try await NativeInstructionSpentFixture.settle(environment, model)
            let rows = try NativeInstructionSpentFixture.rows(chat).count
            outcomes[mode] = [String(describing: done.state), String(chat.device.count), String(rows)]
            switch mode {
            case "carried":
                try require(lookups.count == 0 && done.state == .completed, "With the typed words carried, the conversation is never read")
            case "looked up":
                try require(lookups.count > 0 && !model.instructionChecks.isEmpty
                            && model.instructionChecks.allSatisfy { $0.content.contains(NativeActionDescription.literal(typed)) },
                            "With the typed words left out, the action question reads them from the conversation")
            default:
                try require(done.state == .needsDecision && chat.device.count == 0 && rows == 0 && model.instructionChecks.isEmpty,
                            "With no typed message to read, the action asks as before: \(done.state)")
            }
        }
        try require(outcomes["carried"] == outcomes["looked up"] && Array(outcomes["carried"]?.dropFirst() ?? []) == ["1", "1"],
                    "Read from the conversation, the typed request is authorized and spent once exactly as when it was carried: \(outcomes)")
    }

    @MainActor
    static func retriedNote() async throws {
        let require = NativeTaskFixture.require
        let long = message(20_000, ending: gardenEnding)
        let lists = NativeChatRulesCounter()
        let notes = NativeChatRulesCounter()
        let garden = NativeChatRulesCounter()
        let definitions = [reader("read_notes", notesTitle, notes), reader("check_garden", gardenTitle, garden)]
        let calls = SelfTest.restrictionRound([SelfTest.restrictionCall("notes", "read_notes"), SelfTest.restrictionCall("garden", "check_garden")])
        let transport = ScriptedNativeToolTransport(rounds: [calls, calls, calls, SelfTest.restrictionDone])
        let base = URL(string: "https://retry-" + UUID().uuidString.lowercased() + ".example/v1")!
        let config = NativeChatConfig(baseURL: base, apiKey: nil, model: NativeSessionFixture.config.model, chatTemplateKwargs: nil)
        NativeModelContext.shared.record(base: base, contexts: [config.model: smallContext])
        let store = ChatStore(nativeConfig: config, nativeTransport: transport, repository: try LocalChatRepository(inMemory: true),
                              nativeTransportFactory: { _ in transport }, nativeEnabledToolIDs: Set(definitions.map(\.id)),
                              nativeToolRegistry: NativeToolRegistry(definitions: definitions), artifactPersistenceEnabled: false)
        store.requestAuthorization = { messages in
            if NativeRequestAuthorizer.asksRestrictions(messages) {
                lists.hit()
                return NativeRequestAuthorizer.refusalsReply(gardenRefused)
            }
            return NativeRequestAuthorizer.refusalCheckReply(.unclear)
        }
        store.newConversation()
        func stoppedAtCard(_ id: UUID?) async throws -> Message {
            for _ in 0..<1500 {
                if let reply = store.selected?.messages.last, reply.role == .assistant, id == nil || reply.id == id {
                    if !store.turnConfirmations.isEmpty { store.stopAnswer(reply.id) }
                    if reply.state != .streaming { return reply }
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            let last = store.selected?.messages.last
            throw NativeTaskFixture.Failure.assertion("The reply stops at its card: \(String(describing: last?.state)) \(String(describing: store.chatConfigurationError))")
        }
        try require(store.sendText(long, fromComposer: true), "The message is accepted")
        let first = try await stoppedAtCard(nil)
        try require(store.checkNote(first.id) == NativeRefusalList.tooLongNote && lists.count == 0, "The oversized check sets the note")
        NativeModelContext.shared.record(base: base, contexts: [config.model: largeContext])
        store.retryAnswer(first.id)
        let second = try await stoppedAtCard(first.id)
        try require(second.id == first.id && store.checkNote(first.id) == nil && lists.count == 1 && notes.count == 0 && garden.count == 0,
                    "Trying the same answer again with a model that fits clears the note: \(lists.count)")
        NativeModelContext.shared.record(base: base, contexts: [config.model: smallContext])
        store.retryAnswer(first.id)
        let third = try await stoppedAtCard(first.id)
        try require(third.id == first.id && store.checkNote(first.id) == NativeRefusalList.tooLongNote && lists.count == 1,
                    "Trying again with the same small model sets the note again")
    }

    @MainActor
    static func sendDeclining(_ harness: CompanionTalkControlFixture.Harness, _ text: String) async throws -> (reply: Message, cards: Int) {
        try NativeTaskFixture.require(harness.store.sendText(text, conversationID: harness.threadID, fromComposer: true), "The message is accepted")
        guard let user = try harness.repository.messages(conversationID: harness.threadID).last(where: { $0.role == .user && $0.text == text }) else {
            throw NativeTaskFixture.Failure.assertion("The message is saved")
        }
        var cards = 0
        for _ in 0..<1500 {
            if let (messageID, card) = harness.store.turnConfirmations.first.map({ ($0.key, $0.value) }) {
                cards += 1
                harness.store.resolveTurnConfirmation(messageID, decision: .decline, requestID: card.id, token: harness.store.turnConfirmationTokens[messageID])
            }
            let saved = (try? harness.repository.messages(conversationID: harness.threadID)) ?? []
            if let index = saved.firstIndex(where: { $0.id == user.id }), saved.indices.contains(index + 1), saved[index + 1].state == .complete,
               !harness.store.conversationTurns.contains(where: { $0.userMessageID == user.id && ($0.state == .pending || $0.state == .running) }) {
                return (saved[index + 1], cards)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw NativeTaskFixture.Failure.assertion("The reply completes")
    }

    @MainActor
    static func confirmationTooLarge() async throws {
        let require = NativeTaskFixture.require
        let talk = CompanionTalkControlFixture.self
        let aside = CompanionWorkAsideFixture.self
        let filler = String(repeating: "Keep the rest going. ", count: 120)
        for kind in ["stop", "set aside"] {
            let ask = (kind == "stop" ? "Stop the library comparison right now. " : "Put the library comparison aside. ") + filler
            let small = config(ceiling: ceiling(holding: NativeRequestAuthorizer.restrictionMessages(ask)))
            let reply: CompanionTalkTransport.Reply = { user, messages, _ in
                if CompanionAskedWorkTransport.answered(messages) { return CompanionAskedWorkTransport.say("I can't be sure.") }
                guard user == ask else { return CompanionAskedWorkTransport.say(longReply) }
                let item = talk.handle(messages, "libraries")
                return CompanionAskedWorkTransport.hand([kind == "stop" ? talk.stop(item) : aside.aside(item), CompanionAskedWorkTransport.general(talk.seeds)])
            }
            let released = CompanionTalkBox(false)
            let harness = kind == "stop" ? try await talk.harness(name: nil, config: small, reply: reply)
                : try await aside.asideHarness(released: released, config: small, reply: reply)
            let work = try await talk.start(harness, talk.libraries)
            try await talk.settle(harness, work, .going)
            try await talk.eventually("The work is running") { (try? talk.engineRecord(harness, work))??.state == .running }
            _ = try await talk.send(harness, "Thanks.")
            let count = try harness.repository.taskReferences(conversationID: nil).count
            let sent = try await sendDeclining(harness, ask)
            let results = sent.reply.toolActivities.map { $0.result ?? "" }
            let started = sent.reply.toolActivities.first { $0.name == NativeTaskTools.toolName }
            let record = try talk.engineRecord(harness, work)
            try require((results.first ?? "").contains(CompanionTalkCopy.tooLong) && harness.veto.calls.isEmpty
                        && !(try talk.stopRequested(harness, work)) && record?.pauseRequested != true && record?.state == .running,
                        "A \(kind) whose confirmation is too large changes nothing: \(results)")
            try require(sent.cards == 1 && started?.confirmationRequired == true && started?.state != .succeeded
                        && (try harness.repository.taskReferences(conversationID: nil)).count == count,
                        "Starting other work after it in the same reply, which normally needs no card, asks first and starts nothing unasked: \(kind) \(sent.cards)")
            try require(harness.store.checkNote(sent.reply.id) == NativeRefusalList.tooLongNote,
                        "The line under the reply says the message was too large: \(kind)")
            if kind == "stop" { await talk.finish(harness) } else { await aside.finishAside(harness, released) }
        }
    }

    @MainActor
    static func nothingToAllow() async throws {
        let require = NativeTaskFixture.require
        let talk = CompanionTalkControlFixture.self
        let ask = "Write a page on seed saving here in the chat, and do not look at the garden."
        for place in [NativeTaskTools.inReply, NativeTaskTools.asDocument] {
            let harness = try await talk.harness(name: nil) { user, messages, _ in
                if CompanionAskedWorkTransport.answered(messages) || user != ask { return CompanionAskedWorkTransport.say("Seeds keep best dry.") }
                return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.call(NativeTaskTools.toolName, [
                    "worker_type": .string("document"), "objective": .string("A page on seed saving"), NativeTaskTools.placeKey: .string(place)])])
            }
            harness.store.requestAuthorization = { messages in
                NativeRequestAuthorizer.asksRestrictions(messages) ? NativeRequestAuthorizer.refusalsReply(gardenRefused)
                    : NativeRequestAuthorizer.refusalCheckReply(.unclear)
            }
            let count = try harness.repository.taskReferences(conversationID: nil).count
            let sent = try await sendDeclining(harness, ask)
            let row = sent.reply.toolActivities.first { $0.name == NativeTaskTools.toolName }
            let unchanged = try harness.repository.taskReferences(conversationID: nil).count == count
            if place == NativeTaskTools.inReply {
                try require(sent.cards == 0 && row?.confirmationRequired == false && row?.state == .succeeded
                            && (row?.result ?? "").contains("\"started\":false") && unchanged && sent.reply.text == "Seeds keep best dry.",
                            "A document call for something wanted in the reply starts nothing, so nobody is asked to allow it: \(sent.cards) \(String(describing: row))")
            } else {
                try require(sent.cards == 1 && row?.confirmationRequired == true && row?.state != .succeeded && unchanged,
                            "The same call for a document still asks first when the check can't tell: \(sent.cards) \(String(describing: row))")
            }
            await talk.finish(harness)
        }
    }

    static func wideSources(_ count: Int, bytes: Int) -> [NativeTaskSource] {
        (1...count).map { index in
            let head = "https://garden.example/notes/\(index)/"
            return NativeTaskSource(n: index, title: "Garden notes \(index)", url: head + String(repeating: "a", count: bytes - head.utf8.count))
        }
    }

    @MainActor
    static func fittedReplacement() async throws {
        let require = NativeTaskFixture.require
        let work = "Compare quiet reading spaces at five public libraries"
        let said = "Make it five libraries."
        let spare = 2 * NativeCompanionTaskPayload.carriedWordsReserveBytes
        func size(_ request: NativeResearchTaskRequest) throws -> Int {
            ChatStore.savedBytes(request)
        }
        let huge = message(300_000, ending: "Compare quiet reading spaces at three public libraries.")
        let sources = wideSources(20, bytes: 5_000)
        let carried = NativeCompanionCarried(request: huge, note: "Read two pages", sources: sources, done: ["Checked the hours"])
        try require(carried.valid, "The carried material passes the existing checks")
        guard let fitted = ChatStore.fittedChange(work, said: said, carried: carried, refusals: nil, spare: spare) else {
            throw NativeTaskFixture.Failure.assertion("A large earlier request with many sources still makes a replacement")
        }
        let kept = fitted.request.dot?.carried
        try require(try size(fitted.request) + spare <= NativeTaskStore.maximumJSONBytes
                    && (kept?.request.count ?? 0) < huge.count && huge.hasPrefix(kept?.request ?? "-") && !(kept?.request ?? "").isEmpty
                    && kept?.sources == sources && kept?.note == "Read two pages" && kept?.done == ["Checked the hours"],
                    "The measured replacement fits the store, the earlier request is cut from its end and the sources are untouched: \(try size(fitted.request))")

        let small = NativeCompanionCarried(request: "Compare quiet reading spaces at three public libraries", note: "Read two pages",
                                           sources: wideSources(2, bytes: 200))
        guard let whole = ChatStore.fittedChange(work, said: said, carried: small, refusals: nil, spare: spare) else {
            throw NativeTaskFixture.Failure.assertion("A small change makes a replacement")
        }
        try require(whole.said == said && whole.request.dot?.said == said && whole.request.dot?.carried == small,
                    "A small change carries everything whole")

        let crowded = NativeCompanionCarried(request: huge, sources: wideSources(40, bytes: 8_000))
        try require(crowded.valid && ChatStore.fittedChange(work, said: said, carried: crowded, refusals: nil, spare: spare) == nil,
                    "Carried material that can't fit even without the earlier request and typed words makes no replacement")

        let talk = CompanionTalkControlFixture.self
        let aside = CompanionWorkAsideFixture.self
        let ask = "Make it five libraries."
        let released = CompanionTalkBox(false)
        let harness = try await aside.asideHarness(released: released, reply: aside.changeReply(ask, "libraries", work))
        defer { Task { await aside.finishAside(harness, released) } }
        let old = try await talk.start(harness, talk.libraries)
        try await talk.settle(harness, old, .going)
        try await talk.eventually("The work is running") { (try? talk.engineRecord(harness, old))??.state == .running }
        guard let running = try talk.engineRecord(harness, old) else { throw NativeTaskFixture.Failure.assertion("The work was accepted") }
        let listed = wideSources(40, bytes: 8_000).map { ["n": $0.n, "title": $0.title, "url": $0.url] as [String: Any] }
        let checkpoint = try NativeTaskStore.canonical(["phase": "work-2", "sources": listed], limit: .max)
        try await harness.repository.database.write { db in
            try db.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ?, updated_at = ? WHERE id = ?",
                           arguments: [String(decoding: checkpoint, as: UTF8.self), Date().timeIntervalSince1970 + 1, running.id])
        }
        _ = await harness.store.nativeTaskTracker?.fresh(old.id)
        harness.store.reloadNativeTaskReferences()
        try await aside.poll("The work's sources are seen", seconds: 10) {
            (try harness.repository.taskProjection(id: old.id)?.snapshot?.checkpoint.sources.count ?? 0) == 40
        }
        let before = try aside.replacements(harness).count
        let sent = try await talk.send(harness, ask)
        let result = talk.results(sent).first ?? ""
        let now = try talk.engineRecord(harness, old)
        try require(result.contains(CompanionHoldCopy.couldNotChange) && !(try talk.stopRequested(harness, old)) && now?.state == .running
                    && (try aside.replacements(harness)).count == before && (try harness.repository.taskReference(id: old.id))?.pendingChange == nil,
                    "A change that can't be saved is refused before anything is stopped, and the original keeps running: \(result)")
    }

    @MainActor
    static func handOffLeavesOutWords() async throws {
        let require = NativeTaskFixture.require
        let typed = String(repeating: "a", count: 210_000 - ending.count) + ending
        try require(typed.utf8.count == 210_000, "The fixture is a 210,000 byte message")
        let reserve = NativeCompanionTaskPayload.carriedWordsReserveBytes
        let plain = try await handedOffRequest(typed)
        try require(plain.dot?.said == typed && ChatStore.fitsStore(plain, spare: reserve), "The message is carried whole")
        let crowded = try ChatStore.companionRequest("Look after the garden", said: "", refusals: NativeCarriedRefusals(items: refused))
        try require((crowded.dot?.said ?? "-").isEmpty && crowded.dot?.refusals == NativeCarriedRefusals(items: refused),
                    "Work saved without the typed words keeps its refusals")

        let lookups = NativeChatRulesCounter()
        var rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .act],
                                                 script: NativeHandedOffFixture.rounds([[NativeHandedOffFixture.look], [NativeHandedOffFixture.water]]),
                                                 check: NativeHandedOffFixture.rulesOut("Water a bed"))
        let origin = try NativeHandedOffFixture.typed(&rig, text: typed, lookups: lookups)
        _ = try createRequest(rig, crowded, origin: origin)
        let done = try await NativeHandedOffFixture.settle(rig)
        try require(done.state == .completed && lookups.count > 0 && rig.harness.service.count("garden_status") == 1 && rig.harness.service.appliedCount == 0
                    && !rig.model.checkAsked.isEmpty
                    && rig.model.checkAsked.allSatisfy { ($0.messages.last?.content ?? "").contains(NativeActionDescription.literal(typed)) },
                    "The work reads the left out message from the conversation and its refusal holds")
    }

    @MainActor
    static func carriedWordsCountBinding() async throws {
        let require = NativeTaskFixture.require
        let harness = try CompanionAskedWorkFixture.harness { _, _, _ in CompanionAskedWorkTransport.say("Hello.") }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let engine = NativeTaskLocalEngine.identity
        harness.store.nativeTaskEngine.set(engine.base)
        let work = "Check the garden"
        let said = String(repeating: "a", count: 229_000)
        let short = "https://provider.test/v1"
        let long = short + "/" + String(repeating: "b", count: 40_000 - short.utf8.count - 1)
        let whole = try ChatStore.companionRequest(work, said: said)
        try require(long.utf8.count == 40_000 && ChatStore.savedBytes(whole) + NativeCompanionTaskPayload.carriedWordsReserveBytes <= NativeTaskStore.maximumJSONBytes,
                    "The long address has 40,000 bytes and the old preflight carries all 229,000 typed bytes")
        func saved(_ request: NativeResearchTaskRequest, _ profile: NativeTaskProfileBinding) throws -> Data {
            let reference = try harness.repository.prepareTaskReference(origin: NativeTaskFixture.origin(harness.repository), engine: engine,
                                                                         request: request, profile: profile)
            try require(reference.createRequest.payload.nativeBinding?.admissionBase == profile.provider.base,
                        "The saved binding contains the whole provider address")
            let bytes = try NativeTaskStore.canonical(try nativeTaskEncoded(reference.createRequest.payload))
            try require(ChatStore.savedBytes(request, profile: profile, engine: engine) == bytes.count,
                        "The preflight size equals the canonical saved payload including its real binding")
            return bytes
        }
        for base in [long, short] {
            let profile = NativeTaskProfileBinding(id: UUID().uuidString, profileID: "sizing-profile",
                provider: try NativeTaskEngineIdentity(URL(string: base)!), savedModel: "fixture-model", executionModel: "fixture-model",
                limits: try NativeTaskGenerationLimits(), outputLimit: 2_048, contextTokens: 32_768)
            let crowded = base == long
            try require((ChatStore.savedBytes(whole, profile: profile, engine: engine) > NativeTaskStore.maximumJSONBytes) == crowded,
                        "The whole message exceeds the saved limit only with the long address")
            let request = try await harness.store.companionHandOff(said: said, profile: profile)(work)
            try require(request.dot?.said == (crowded ? "" : said),
                        "The hand-off leaves the typed words out for the long address and carries them whole for the short address")
            try require(try saved(request, profile).count <= NativeTaskStore.maximumJSONBytes,
                        "The hand-off with its real binding fits the store")
            let carried = NativeCompanionCarried(request: "")
            guard let changed = ChatStore.fittedChange(work, said: said, carried: carried, refusals: nil,
                                                       profile: profile, engine: engine) else {
                throw NativeTaskFixture.Failure.assertion("The changed work fits after leaving out the typed words if needed")
            }
            try require(changed.said == (crowded ? "" : said) && changed.request.dot?.said == changed.said,
                        "Changed work leaves the typed words out for the long address and carries them whole for the short address")
            try require(try saved(changed.request, profile).count <= NativeTaskStore.maximumJSONBytes,
                        "The changed work with its real binding fits the store")
            let empty = try ChatStore.companionRequest(work, said: "", readsMessage: true)
            let room = NativeTaskStore.maximumJSONBytes - ChatStore.savedBytes(empty, profile: profile, engine: engine)
            let edge = String(repeating: "a", count: room)
            let atLimit = try await harness.store.companionHandOff(said: edge, profile: profile)(work)
            try require(atLimit.dot?.said == edge && (try saved(atLimit, profile)).count == NativeTaskStore.maximumJSONBytes,
                        "Typed words that exactly fill the saved payload are carried whole without a fixed reserve")
            let overLimit = try await harness.store.companionHandOff(said: edge + "a", profile: profile)(work)
            try require(overLimit.dot?.said == "" && (try saved(overLimit, profile)).count <= NativeTaskStore.maximumJSONBytes,
                        "One byte over the saved limit leaves the typed words out")
            let emptyChange = try ChatStore.companionRequest(work, said: "", carried: carried, readsMessage: true)
            let changeRoom = NativeTaskStore.maximumJSONBytes - ChatStore.savedBytes(emptyChange, profile: profile, engine: engine)
            let changeEdge = String(repeating: "a", count: changeRoom)
            for text in [changeEdge, changeEdge + "a"] {
                guard let fitted = ChatStore.fittedChange(work, said: text, carried: carried, refusals: nil,
                                                          profile: profile, engine: engine) else {
                    throw NativeTaskFixture.Failure.assertion("Changed work at the saved boundary can be fitted")
                }
                try require(fitted.said == (text == changeEdge ? text : "") && fitted.request.dot?.said == fitted.said,
                            "Changed work carries the exact boundary whole and leaves out one byte more")
                let bytes = try saved(fitted.request, profile).count
                try require(text == changeEdge ? bytes == NativeTaskStore.maximumJSONBytes : bytes < NativeTaskStore.maximumJSONBytes,
                            "Changed work is measured against the exact saved limit")
            }
        }
    }

    @MainActor
    static func changeMeasuresPayload() throws {
        let require = NativeTaskFixture.require
        let reserve = NativeCompanionTaskPayload.carriedWordsReserveBytes
        let work = message(4_000, ending: "Compare quiet reading spaces at five public libraries.")
        let said = "Change it."
        func fitted(_ count: Int) -> (request: NativeResearchTaskRequest, said: String)? {
            ChatStore.fittedChange(work, said: said, carried: NativeCompanionCarried(request: String(repeating: "b", count: count)),
                                   refusals: nil, spare: reserve)
        }
        guard let reviewed = fitted(223_000) else { throw NativeTaskFixture.Failure.assertion("The reviewer's change makes a replacement") }
        try require(reviewed.request.dot?.carried?.request.count == 223_000 && reviewed.said == said && reviewed.request.dot?.said == said,
                    "A replacement whose saved payload fits keeps the earlier request whole and the typed words: \(reviewed.request.dot?.carried?.request.count ?? 0)")
        func saved(_ count: Int) throws -> Int {
            ChatStore.savedBytes(try ChatStore.companionRequest(work, said: said,
                                                                carried: NativeCompanionCarried(request: String(repeating: "b", count: count)), readsMessage: true))
        }
        let base = try saved(1) - 1
        try require(try saved(1_001) == base + 1_001, "Each plain character of the earlier request adds one saved byte")
        let fits = NativeTaskStore.maximumJSONBytes - reserve - base - 4
        guard let edge = fitted(fits) else { throw NativeTaskFixture.Failure.assertion("The boundary change makes a replacement") }
        try require(edge.request.dot?.carried?.request.count == fits && ChatStore.savedBytes(edge.request) + reserve == NativeTaskStore.maximumJSONBytes - 4,
                    "An earlier request that fits by a few bytes stays whole")
        let over = fits + 4 + 300
        guard let cut = fitted(over) else { throw NativeTaskFixture.Failure.assertion("The larger change makes a replacement") }
        let kept = cut.request.dot?.carried?.request.count ?? 0
        try require(ChatStore.fitsStore(cut.request, spare: reserve) && over - kept >= 300 && over - kept <= 300 + 64 && cut.said == said,
                    "An earlier request a few hundred bytes too large is cut by about that much and no more: \(over - kept)")
    }

    @MainActor
    static func savedBytesPin() throws {
        let require = NativeTaskFixture.require
        let long = message(4_000, ending: "Compare quiet reading spaces at five public libraries.")
        let request = try ChatStore.companionRequest(long, said: "Change it.",
                                                     carried: NativeCompanionCarried(request: "Compare quiet reading spaces"))
        let payload = try NativeTaskStore.canonical(try nativeTaskEncoded(NativeResearchTaskPayload(request: request)), limit: .max).count
        let wrapper = try NativeTaskStore.canonical(try nativeTaskEncoded(request), limit: .max).count
        try require(ChatStore.savedBytes(request) == payload && payload < wrapper,
                    "The saved size is the payload the store keeps, smaller than the request wrapper for a long assignment: \(payload) \(wrapper)")
    }

    static func slashed(_ count: Int) -> String {
        String(repeating: "\\", count: count) + " Please do not water any bed."
    }

    static func wire(_ prompt: [NativeChatMessage]) throws -> Int {
        try NativeTaskGenerationJob.wireBytes(prompt.map { NativeTaskGenerationMessage(role: $0.role, content: $0.content) }, tools: nil)
    }

    static func exchangeLimit(_ context: Int?) -> Int {
        NativeTaskGenerationBudget.forWorker("companion", binding: context.map { NativeHandedOffFixture.binding(context: $0) }).maximumBytes
    }

    @MainActor
    static func wireRun(_ text: String, context: Int?) async throws -> (rig: NativeHandedOffFixture.Rig, id: String, record: NativeTaskRecord, lookups: Int) {
        var rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .act],
                                                 script: NativeHandedOffFixture.rounds([[NativeHandedOffFixture.look], [NativeHandedOffFixture.water]]),
                                                 check: NativeHandedOffFixture.rulesOut("Water a bed"),
                                                 list: { _ in .text(NativeRequestAuthorizer.refusalsReply(refused)) })
        let lookups = NativeChatRulesCounter()
        let origin = try NativeHandedOffFixture.typed(&rig, text: text, lookups: lookups)
        let id = try NativeHandedOffFixture.create(rig, said: "", refusals: .unread, origin: origin, context: context)
        let record = try await NativeHandedOffFixture.settle(rig)
        return (rig, id, record, lookups.count)
    }

    @MainActor
    static func requireTooLargeToSend(_ run: (rig: NativeHandedOffFixture.Rig, id: String, record: NativeTaskRecord, lookups: Int), _ label: String) async throws {
        let require = NativeTaskFixture.require
        let saved = try NativeHandedOffFixture.checkpoint(run.record.checkpoint)
        let choices = try run.record.decision.map(NativeTaskStore.object)?["choices"] as? [String] ?? []
        try require(run.lookups > 0 && run.rig.model.restrictionCalls == 0 && run.rig.pauses.all.isEmpty,
                    "A message too large to send is read but no list or check question is sent: \(label)")
        try require(run.rig.harness.service.count("garden_status") == 0
                    && (NativeHandedOffFixture.answer(run.rig, NativeHandedOffFixture.look.id) ?? "").contains(NativeRefusalList.tooLongSentence)
                    && NativeHandedOffFixture.noted(saved, gardenTitle, NativeRefusalList.tooLongReason),
                    "The lookup is skipped and the model is told the message was too large: \(label)")
        try require(run.record.state == .needsDecision && !choices.contains("retry") && run.rig.harness.service.count("water_bed") == 0
                    && (try run.rig.harness.effects(run.id)).allSatisfy { $0.state == .proposed },
                    "The change waits on its card and the step doesn't fail as a list that couldn't be read: \(label) \(choices)")
        try run.rig.harness.reply(run.record, "decline")
        let done = try await NativeHandedOffFixture.settle(run.rig)
        try require(done.state == .completed && run.rig.model.restrictionCalls == 0
                    && (try NativeHandedOffFixture.report(done)).contains("Not run: Check the garden. " + NativeRefusalList.tooLongReason),
                    "The report says the message was too large: \(label) \(try NativeHandedOffFixture.report(done))")
    }

    @MainActor
    static func exchangeSized() async throws {
        let require = NativeTaskFixture.require
        let context = 120_000
        let limit = exchangeLimit(context)
        let room = NativeRequestAuthorizer.jobRoom(contextTokens: context) ?? 0
        let over = slashed(160_000)
        let overList = NativeRequestAuthorizer.restrictionMessages(over)
        try require(NativeToolResultBudget.size(overList) < room && (try wire(overList)) > limit,
                    "The list prompt's text fits the model's room while what would be sent is over the request limit: \(NativeToolResultBudget.size(overList)) \(room) \(try wire(overList)) \(limit)")
        try await requireTooLargeToSend(try await wireRun(over, context: context), "saved context")

        let under = slashed(120_000)
        try require((try wire(NativeRequestAuthorizer.restrictionMessages(under))) <= limit,
                    "A message just under the request limit fits")
        let fits = try await wireRun(under, context: context)
        let done = fits.record
        try require(done.state == .completed && fits.rig.model.listAsked.count == 1
                    && NativeHandedOffFixture.pairs(fits.rig.model.listAsked[0].messages) == NativeHandedOffFixture.pairs(NativeRequestAuthorizer.restrictionMessages(under))
                    && fits.rig.harness.service.count("garden_status") == 1 && fits.rig.harness.service.appliedCount == 0,
                    "Just under the request limit the list is asked from the whole message and enforced: \(done.state)")

        let unknownLimit = exchangeLimit(nil)
        let wide = slashed(140_000)
        try require((try wire(NativeRequestAuthorizer.restrictionMessages(wide))) > unknownLimit,
                    "With no saved model the message is over the default request limit")
        try await requireTooLargeToSend(try await wireRun(wide, context: nil), "no saved model")
        let ordinary = message(20_000)
        let asked = try await wireRun(ordinary, context: nil)
        try require(asked.record.state == .completed && asked.rig.model.listAsked.count == 1 && asked.rig.harness.service.appliedCount == 0,
                    "With no saved model an ordinary long message is still asked: \(asked.record.state)")
    }

    @MainActor
    static func exchangeBoundary() async throws {
        let require = NativeTaskFixture.require
        let context = 120_000
        let limit = exchangeLimit(context)
        let base = try wire(NativeRequestAuthorizer.restrictionMessages(slashed(0)))
        let most = (limit - base) / 4
        try require((try wire(NativeRequestAuthorizer.restrictionMessages(slashed(most)))) <= limit
                    && (try wire(NativeRequestAuthorizer.restrictionMessages(slashed(most + 1)))) > limit,
                    "The boundary message is the largest that fits the request limit")
        let repository = try LocalChatRepository(inMemory: true)
        let store = NativeTaskStore(database: repository.database)
        let exchange = NativeTaskGenerationExchange(store: store, admission: { .local(NativeInferenceArbiter(cooldown: 0)) })
        let dot = try NativeCompanionTaskPayload(assignment: "Look after the garden", mode: "manual", said: "", refusals: .unread)
        let payload = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(dot: dot), nativeBinding: NativeHandedOffFixture.binding(context: context))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let task = try store.create(workerType: "companion", payload: try NativeTaskStore.canonical(try encoder.encode(payload)), idempotencyKey: UUID().uuidString)
        guard let binding = NativeTaskGenerationExchange.binding(of: task) else { throw NativeTaskFixture.Failure.assertion("The work carries its binding") }
        let rig = try NativeHandedOffFixture.rig(rules: [:], script: NativeHandedOffFixture.rounds([]))
        let run = NativeCompanionRun(task: task, dot: dot, context: NativeCompanionWorkerContext(assistantName: nil, threadID: "thread", tools: []),
                                     environment: rig.harness.environment,
                                     model: { _, _, _, _, _, _ in .text(NativeRequestAuthorizer.noRestrictions) })
        let authorizer = NativeRequestAuthorizer(transport: { _ in NativeRequestAuthorizer.noRestrictions }, room: run.checkRoom, sends: run.checkSends)
        for count in [most, most + 1] {
            let prompt = NativeRequestAuthorizer.restrictionMessages(slashed(count))
            let holds = await authorizer.holds(prompt)
            var code = "issued"
            do {
                _ = try await exchange.completeTurn(task: task, binding: binding, phase: "work-1", attempt: "a-\(count)", ordinal: 0,
                                                    messages: prompt.map { NativeTaskGenerationMessage(role: $0.role, content: $0.content) })
            } catch is NativeTaskExecutorUnavailable {
                code = "past the size check"
            } catch let failure as NativeTaskGenerationFailure {
                code = failure.code
            }
            try require(holds == (count == most) && (code == "input_limit") == !holds,
                        "A prompt the check holds is never refused by the exchange for size, and one it refuses would be: \(count) \(holds) \(code)")
        }
    }
}

extension SelfTest {
    nonisolated static func wholePairs(_ messages: [NativeChatMessage]) -> [String] {
        messages.map { $0.role + "|" + $0.content }
    }
}
