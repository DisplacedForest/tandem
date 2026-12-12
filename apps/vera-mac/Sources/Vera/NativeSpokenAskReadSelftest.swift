import Foundation

@MainActor
enum NativeSpokenAskReadSelftest {
    typealias Require = NativeSpokenAskSelftest.Require

    nonisolated static let commandsAnswer = #"{"permission": {"ask_first": ["commands"]}}"#
    static let said = "Ask me before you run commands from now on."

    static let earlierInstructions = """
        You are a \(NativePreferenceClassifier.marker). You read one message a person typed to their assistant, together with the standing preferences they have already saved, and decide whether the message changes those preferences.
        A standing preference is how the person wants the assistant to write or behave with them in general, from now on: tone, length, formatting, wording, characters, how to address them, how to structure answers. The person can put it any way at all: an instruction, a like or a dislike, a complaint about how the assistant has been answering, or a description of what suits them. Judge what they mean, not which words they use.
        It is not a standing preference when the wish only covers the current answer, request or moment, when the person is asking a question, when they are quoting or passing on what someone else said or wrote, or when they are describing themselves or the world rather than telling the assistant how to treat them. If the message could be read either way, prefer the reading a careful person would take, and when it is still unsure, do not save it.
        Reply with one JSON object and nothing else, in exactly one of these forms.
        {"preference": null} when the message neither sets nor removes a standing preference.
        {"preference": {"statement": "...", "kind": "style", "strength": "standing", "check": null}} when the person sets a standing preference.
        {"change": {"from": [N], "statement": "...", "kind": "style", "strength": "standing", "check": null}} only when the person states a new standing wish to follow in place of one of their saved preferences, something more than undoing it. statement, kind, strength and check describe the new preference.
        {"remove": [N]} when the person wants one of their saved preferences dropped, including when they say that what it ruled out is fine again or that they no longer want it. Undoing a saved preference is a removal, not a change.
        For change and remove, the list holds the number in the saved list of every saved preference the message could mean. Give one number only when it is clear which one, and every number that could fit when more than one could.
        {"remove": []}, or a change with "from": [], when what the person wants dropped or replaced is not one of their saved preferences. Never give the number of a saved preference the message is not about.
        {"permission": true} when the message asks to change what the assistant may do on the person's behalf, such as acting without asking first or being allowed to send, delete, pay for or connect something. Those are permissions, not preferences, and are never saved here.
        statement: one short sentence addressed to the assistant in plain words that keeps the person's meaning and makes clear it applies from now on.
        kind: "style" for tone, formatting, wording or characters. "action" for habits in how the assistant answers or works, such as always citing sources. "other" for anything else.
        strength: "hard" when the person insists it must always or never happen, or is repeating a correction. "standing" otherwise.
        check: null, or an object with any of "forbidChars" (a list of single characters never to write), "forbidPhrases" (a list of exact phrases never to write), "forbidEmoji" (true to never write emoji), "maxCharacters" (a whole number length limit for every reply). Only include a check the person clearly asked for.
        """

    static func run() async throws {
        let counter = NativeRuleRecordsCounter()
        let require: Require = { condition, name in
            try NativeTaskFixture.require(condition, name)
            counter.bump()
        }
        try classify(require)
        try instructions(require)
        try await companionSaves(require)
        try await ordinaryChatSavesNothing(require)
        try await retrySavesNothing(require)
        try await captureOff(require)
        try await failedRead(require)
        try await askingLoop(require)
        try await askingStart(require)
        try card(require)
        print("NATIVE SPOKEN ASK READ SELFTEST OK (\(counter.value) checks)")
    }

    static func fail(_ message: String) -> NativeTaskFixture.Failure { NativeSpokenAskSelftest.fail(message) }

    static func classify(_ require: Require) throws {
        let C = NativePreferenceClassifier.self
        try require(C.classify(commandsAnswer) == .askFirst([.commands]), "The ask first form reads its kind")
        try require(C.classify(#"{"permission": {"ask_first": ["commands", "file_edits", "network_sends"]}}"#)
                    == .askFirst([.commands, .fileEdits, .networkSends]), "The ask first form reads every kind in order")
        try require(C.classify(#"{"permission": {"ask_first": []}}"#) == .permission, "An empty ask first list is a permission")
        try require(C.classify(#"{"permission": true}"#) == .permission, "The plain permission form reads as before")
        let invalid = [
            #"{"permission": {"ask_first": ["launch_rockets"]}}"#,
            #"{"permission": {"ask_first": ["payments"]}}"#,
            #"{"permission": {"ask_first": ["commands", "commands"]}}"#,
            #"{"permission": {"ask_first": "commands"}}"#,
            #"{"permission": {"ask_first": [1]}}"#,
            #"{"permission": {"ask_first": null}}"#,
            #"{"permission": {"ask_first": ["commands"], "scope": "everywhere"}}"#,
            #"{"permission": {}}"#,
            #"{"permission": false}"#,
            #"{"permission": 1}"#,
            #"{"permission": {"ask_first": ["commands"]}, "preference": null}"#,
        ]
        for raw in invalid {
            try require(C.classify(raw) == .invalid, "An unusable ask first answer is unreadable: \(raw)")
        }
        for kind in NativeActionClass.configurable {
            try require(C.classify(#"{"permission": {"ask_first": ["\#(kind.rawValue)"]}}"#) == .askFirst([kind]),
                        "Every kind in Settings can be named: \(kind.rawValue)")
        }
    }

    static func instructions(_ require: Require) throws {
        let C = NativePreferenceClassifier.self
        try require(C.instructions == earlierInstructions + "\n" + C.askFirstForm, "The earlier instructions are kept byte for byte and the new form is appended")
        for line in earlierInstructions.components(separatedBy: "\n") {
            try require(C.instructions.contains(line), "The instructions still say: \(line)")
        }
        for kind in NativeActionClass.configurable {
            try require(C.askFirstForm.contains("\"\(kind.rawValue)\"") && C.askFirstForm.contains(kind.title) && C.askFirstForm.contains(kind.detail),
                        "The new form names the kind, its title and its detail: \(kind.rawValue)")
        }
        for kind in NativeActionClass.allCases where !NativeActionClass.configurable.contains(kind) {
            try require(!C.instructions.contains("\"\(kind.rawValue)\""), "A kind outside Settings is never offered: \(kind.rawValue)")
        }
        try require(!C.instructions.contains("\u{2014}"), "The instructions carry no em dash")
    }

    static func companionStore(capturing: Bool = true) async throws -> (ChatStore, NativePreferenceStubTransport, String) {
        let transport = NativePreferenceStubTransport(classifierReply: #"{"preference": null}"#)
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport,
                              repository: try LocalChatRepository(inMemory: true), artifactPersistenceEnabled: false)
        store.prepareRuleRecords()
        store.capturesPreferences = capturing
        store.preferenceClassifier = { _ in commandsAnswer }
        store.loadDotProfile()
        store.skipDotSetup()
        store.ensureVeraThread()
        guard let thread = store.veraThreadID else { throw fail("The companion conversation exists") }
        store.openVeraThread()
        try await settled(store)
        return (store, transport, thread)
    }

    static func settled(_ store: ChatStore) async throws {
        try await NativePreferencesSelftest.eventually("The conversation settles") {
            store.conversationTurns.allSatisfy { $0.state != .pending && $0.state != .running }
                && store.selected?.messages.last?.state != .streaming
        }
    }

    static func send(_ store: ChatStore, _ text: String) async throws {
        try NativeTaskFixture.require(store.sendText(text, fromComposer: true), "The message sends: \(text)")
        try await NativePreferencesSelftest.eventually("The reply settles: \(text)") {
            store.selected?.messages.last?.role == .assistant && store.selected?.messages.last?.state != .streaming
                && store.conversationTurns.allSatisfy { $0.state != .pending && $0.state != .running }
        }
    }

    static func spokenRecords(_ store: ChatStore) -> [NativeRuleRecord] {
        store.ruleRecords.filter(NativeSpokenAsk.isSpoken)
    }

    static func listed(_ store: ChatStore, _ record: NativeRuleRecord) -> Bool {
        store.ruleRows().contains { row in
            if case .saved(let id) = row.source { return id == record.id }
            return false
        }
    }

    static func companionSaves(_ require: Require) async throws {
        let (store, transport, thread) = try await companionStore()
        defer { store.conversationTurnLoop?.cancel() }
        try await send(store, said)
        let saved = spokenRecords(store)
        guard let rule = saved.first, saved.count == 1 else { throw fail("Exactly one rule is saved for a typed ask first message") }
        try require(rule.action == .commands && rule.scope == .everywhere && rule.effect == .ask && rule.status == .active,
                    "The saved rule asks first before commands, everywhere")
        try require(rule.originConversationID == thread && rule.quote == said
                    && rule.originMessageID == store.selected?.messages.last(where: { $0.role == .user })?.id.uuidString,
                    "The saved rule keeps the conversation, the message and the typed words")
        try require(listed(store, rule), "The saved rule shows in the saved rules list")
        try require(NativeSpokenAsk.standing(for: .commands, in: store.nativeRuleSource.resolver(for: thread, requestText: "").records,
                                             context: nil, at: Date()) != nil,
                    "The rule reaches the rules the app decides with")
        guard let note = NativeSpokenAskNote.sentence([.commands]), let permission = NativePreferenceCaptureOutcome.permission.note else {
            throw fail("Both notes exist")
        }
        let prompt = transport.systemPrompts.last ?? ""
        try require(prompt.contains(note) && !prompt.contains(permission), "The reply is told the rule is saved, not that nothing was saved")
        try require(note.contains(NativeActionClass.commands.title), "The note names the kind by its title")
        try require(!(store.selected?.messages.last(where: { $0.role == .user })?.text ?? "").contains(note)
                    && !(store.selected?.messages.last?.text ?? "").contains(note), "The note is never saved into the conversation")
        try require(store.activePreferenceStatements().isEmpty, "An ask first message saves no preference")
        try await send(store, said)
        try require(spokenRecords(store).count == 1, "A second identical message saves nothing more")
        try require((transport.systemPrompts.last ?? "").contains(note), "The second reply is still told the rule stands")
    }

    static func ordinaryChatSavesNothing(_ require: Require) async throws {
        let transport = NativePreferenceStubTransport(classifierReply: #"{"preference": null}"#)
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport,
                              repository: try LocalChatRepository(inMemory: true), artifactPersistenceEnabled: false)
        defer { store.conversationTurnLoop?.cancel() }
        store.prepareRuleRecords()
        store.capturesPreferences = true
        store.preferenceClassifier = { _ in commandsAnswer }
        store.newConversation()
        try await send(store, said)
        try require(spokenRecords(store).isEmpty, "In an ordinary chat the answer saves no rule")
        guard let permission = NativePreferenceCaptureOutcome.permission.note, let note = NativeSpokenAskNote.sentence([.commands]) else {
            throw fail("Both notes exist")
        }
        let prompt = transport.systemPrompts.last ?? ""
        try require(prompt.contains(permission) && !prompt.contains(note), "In an ordinary chat the reply is told as for any permission")
    }

    static func retrySavesNothing(_ require: Require) async throws {
        let (store, transport, thread) = try await companionStore()
        defer { store.conversationTurnLoop?.cancel() }
        transport.failReplies = true
        try await send(store, said)
        try require(store.selected?.messages.last?.state == .interrupted, "The reply is interrupted")
        let first = spokenRecords(store)
        guard let rule = first.first, first.count == 1 else { throw fail("The typed message saved one rule before the reply failed") }
        try require(store.revokeRuleRecord(id: rule.id), "The saved rule can be removed")
        transport.failReplies = false
        let prompts = transport.systemPrompts.count
        store.retryLastTurn(conversationID: thread)
        try await NativePreferencesSelftest.eventually("The retried reply settles") {
            transport.systemPrompts.count > prompts && store.selected?.messages.last?.state == .complete
                && store.conversationTurns.allSatisfy { $0.state != .pending && $0.state != .running }
        }
        try require(spokenRecords(store).count == 1 && NativeSpokenAsk.standing(store.ruleRecords, at: Date()).isEmpty,
                    "A retry of the turn saves nothing more")
    }

    static func captureOff(_ require: Require) async throws {
        let (store, transport, thread) = try await companionStore(capturing: false)
        defer { store.conversationTurnLoop?.cancel() }
        try await send(store, said)
        try require(spokenRecords(store).isEmpty, "With capture off nothing is saved")
        let note = NativeSpokenAskNote.sentence([.commands]) ?? ""
        try require(!(transport.systemPrompts.last ?? "").contains(note), "With capture off the reply is told nothing")
        guard let turn = store.conversationTurns.last(where: { $0.conversationID == thread }) else { throw fail("The companion turn is kept") }
        let mark = NativeAskFirstMark()
        try require(store.settleSpokenAsk(.unavailable, turn: turn, text: said, typedHere: true, unread: mark) == nil && !mark.isSet,
                    "With capture off a failed read sets nothing")
        try require(store.settleSpokenAsk(.askFirst([.commands]), turn: turn, text: said, typedHere: true, unread: mark) == nil
                    && !mark.isSet && spokenRecords(store).isEmpty, "With capture off an ask first answer saves nothing")
    }

    static func failedRead(_ require: Require) async throws {
        let (store, _, thread) = try await companionStore()
        defer { store.conversationTurnLoop?.cancel() }
        store.preferenceClassifier = { _ in #"{"preference": null}"# }
        try await send(store, "What goes well with basil?")
        guard let turn = store.conversationTurns.last(where: { $0.conversationID == thread }) else { throw fail("The companion turn is kept") }
        let read = NativeAskFirstMark()
        try require(store.settleSpokenAsk(.unavailable, turn: turn, text: said, typedHere: true, unread: read) == nil && read.isSet,
                    "A typed companion message the check could not read makes the reply ask first")
        let untyped = NativeAskFirstMark()
        _ = store.settleSpokenAsk(.unavailable, turn: turn, text: said, typedHere: false, unread: untyped)
        try require(!untyped.isSet, "A turn that was not typed sets nothing")
        let others: [NativePreferenceCaptureOutcome] = [.none, .saved("Use metric units"), .failed, .full, .tooLong, .removalFailed,
                                                        .changeFailed, .unclear(candidates: [], saved: []), .unchanged(saved: []), .permission]
        for outcome in others {
            let mark = NativeAskFirstMark()
            _ = store.settleSpokenAsk(outcome, turn: turn, text: said, typedHere: true, unread: mark)
            try require(!mark.isSet, "An answer the check could read sets nothing: \(outcome)")
        }
        try require(spokenRecords(store).isEmpty, "None of those saves a rule")

        let chatTransport = NativePreferenceStubTransport(classifierReply: #"{"preference": null}"#)
        let chat = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: chatTransport,
                             repository: try LocalChatRepository(inMemory: true), artifactPersistenceEnabled: false)
        defer { chat.conversationTurnLoop?.cancel() }
        chat.capturesPreferences = true
        chat.preferenceClassifier = { _ in #"{"preference": null}"# }
        chat.newConversation()
        try await send(chat, "What goes well with basil?")
        guard let chatID = chat.selectedID, let chatTurn = chat.conversationTurns.last(where: { $0.conversationID == chatID }) else {
            throw fail("The chat turn is kept")
        }
        let ordinary = NativeAskFirstMark()
        _ = chat.settleSpokenAsk(.unavailable, turn: chatTurn, text: said, typedHere: true, unread: ordinary)
        try require(!ordinary.isSet, "In an ordinary chat a failed read sets nothing")
    }

    static func definition(_ runs: CompanionTalkBox<Int>, effect: NativeToolEffect = .write, action: NativeActionClass? = .commands) -> NativeToolDefinition {
        NativeToolDefinition(id: "fixture-spoken-read", name: "fixture_spoken_read", title: "Fixture step", description: "Runs the fixture step.",
                             parameters: .object(["type": .string("object"), "properties": .object([:]), "required": .array([]),
                                                  "additionalProperties": .bool(false)]), confirmation: .none, effect: effect, action: action,
                             isAvailable: { true }, execute: { _ in
                                 runs.value += 1
                                 return .string("ran")
                             })
    }

    static func looped(_ definition: NativeToolDefinition, mark: NativeAskFirstMark?,
                       arguments: String = "{}") async throws -> (asked: Int, state: NativeToolActivityState?) {
        let asked = CompanionTalkBox(0)
        let transport = ScriptedNativeToolTransport(rounds: [
            [NativeChatStreamSnapshot(content: "", toolCalls: [NativeChatToolCall(id: "c1", name: definition.name, arguments: arguments)],
                                      finishReason: "tool_calls")],
            [NativeChatStreamSnapshot(content: "Done.", toolCalls: [], finishReason: "stop")],
        ])
        var loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: [definition]), confirm: { _ in
            asked.value += 1
            return false
        })
        if let mark { loop = loop.askingFirst(mark) }
        var last: NativeToolTurnSnapshot?
        for try await snapshot in loop.stream(messages: [NativeChatMessage(role: "user", content: "go")], model: "local-model",
                                              enabledToolIDs: [definition.id]) {
            last = snapshot
        }
        return (asked.value, last?.activities.first?.state)
    }

    static func askingLoop(_ require: Require) async throws {
        let plainRuns = CompanionTalkBox(0)
        let plain = try await looped(definition(plainRuns), mark: nil)
        try require(plain.asked == 0 && plainRuns.value == 1, "Without the mark a call that needs no card runs")
        let unsetRuns = CompanionTalkBox(0)
        let unset = try await looped(definition(unsetRuns), mark: NativeAskFirstMark())
        try require(unset.asked == 0 && unsetRuns.value == 1, "An unset mark changes nothing")
        let mark = NativeAskFirstMark()
        mark.set()
        let heldRuns = CompanionTalkBox(0)
        let held = try await looped(definition(heldRuns), mark: mark)
        try require(held.asked == 1 && heldRuns.value == 0 && held.state != .succeeded, "With the mark set a call with a kind asks first")
        let readRuns = CompanionTalkBox(0)
        let read = try await looped(definition(readRuns, effect: .read, action: nil), mark: mark)
        try require(read.asked == 0 && readRuns.value == 1, "With the mark set a call with no kind still runs")
    }

    static func start(_ runs: CompanionTalkBox<Int>) -> NativeToolDefinition {
        NativeToolDefinition(id: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: NativeTaskTools.title, description: "Fixture",
                             parameters: .object(["type": .string("object"),
                                                  "properties": .object(["worker_type": .object(["type": .string("string")]),
                                                                         "objective": .object(["type": .string("string")]),
                                                                         NativeTaskTools.placeKey: .object(["type": .string("string")])])]),
                             confirmation: .none, effect: .read, isAvailable: { true },
                             execute: { _ in
                                 runs.value += 1
                                 return .object(["started": .bool(true)])
                             })
    }

    static let generalStart = #"{"asked_for_in":"document","objective":"Turn on the porch light","worker_type":"general"}"#
    static let replyStart = #"{"asked_for_in":"reply","objective":"A short packing list","worker_type":"document"}"#

    static func askingStart(_ require: Require) async throws {
        let mark = NativeAskFirstMark()
        mark.set()
        let heldRuns = CompanionTalkBox(0)
        let held = try await looped(start(heldRuns), mark: mark, arguments: generalStart)
        try require(held.asked == 1 && heldRuns.value == 0 && held.state != .succeeded,
                    "With the mark set a call that starts general work asks first and starts nothing on Decline")
        let unsetRuns = CompanionTalkBox(0)
        let unset = try await looped(start(unsetRuns), mark: NativeAskFirstMark(), arguments: generalStart)
        try require(unset.asked == 0 && unsetRuns.value == 1, "With the mark unset general work starts as before")
        let plainRuns = CompanionTalkBox(0)
        let plain = try await looped(start(plainRuns), mark: nil, arguments: generalStart)
        try require(plain.asked == 0 && plainRuns.value == 1, "Without a mark general work starts as before")
        let replyRuns = CompanionTalkBox(0)
        let reply = try await looped(start(replyRuns), mark: mark, arguments: replyStart)
        try require(reply.asked == 0 && replyRuns.value == 1, "With the mark set a piece written in the reply still asks nothing")
        let definition = start(CompanionTalkBox(0))
        let activity = NativeToolActivity(id: "a1", toolID: definition.id, name: definition.name, title: definition.title, round: 1,
                                          request: generalStart, result: nil, state: .pending, confirmationRequired: true)
        try require(ChatStore.cardSubject(for: activity, definitions: [definition], asks: true) == nil,
                    "General work has no kind, so its card carries no subject")
        let request = NativeToolConfirmationRequest(activity: activity)
        try require(CardAnswers.chat(request) == CardAnswers(), "The card for general work offers only Decline and Allow")
        try require(CardAnswers().declineTitle == "Decline" && CardAnswers().allowTitle == "Allow", "The two answers read Decline and Allow")
        try require(NativeToolConfirmationBar.sentence(for: request, actor: "Sam") == "Sam wants to start work.",
                    "The card asks in the existing sentence for starting work")
    }

    static func card(_ require: Require) throws {
        var definition = NativeToolDefinition(id: NativeCommandTools.toolID, name: "run_fixture_command", title: "Run a command", description: "",
                                              parameters: .object(["type": .string("object")]), confirmation: .required, effect: .write,
                                              action: .commands, isAvailable: { true }, execute: { _ in .null })
        definition.governed = true
        let activity = NativeToolActivity(id: "a1", toolID: definition.id, name: definition.name, title: definition.title, round: 1,
                                          request: "{\"command\":\"make pdf\"}", result: nil, state: .pending, confirmationRequired: true)
        guard let bare = ChatStore.cardSubject(for: activity, definitions: [definition]),
              let asking = ChatStore.cardSubject(for: activity, definitions: [definition], asks: true) else {
            throw fail("The card subject can be made")
        }
        try require(!bare.spokenAsk && asking.spokenAsk && asking.alwaysAsks, "A failed read marks the card")
        try require(NativeCardChoices.offered(asking, place: .chat(conversationID: "c1")) == NativeSpokenAskCard.choices(),
                    "The card for a failed read offers Decline and Allow")
    }
}
