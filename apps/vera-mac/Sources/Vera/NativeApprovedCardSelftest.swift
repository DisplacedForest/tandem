import Foundation
import GRDB

final class NativeApprovedCardCounts: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [Int] = []

    var all: [Int] { lock.withLock { seen } }
    func add(_ value: Int) { lock.withLock { seen.append(value) } }
}

extension SelfTest {
    @MainActor
    static func runApprovedCard() async throws {
        try await NativeApprovedCardFixture.run()
    }
}

@MainActor
enum NativeApprovedCardFixture {
    typealias Chat = NativeInstructionSpentFixture.Chat
    typealias Tools = (NativeTypedWords, NativeInstructionUses) -> [NativeToolDefinition]

    nonisolated static let typed = "Save this as notes.md"

    struct Folder {
        let base: URL
        let grant: FolderGrant
        var notes: String { grant.path + "/notes.md" }
        var other: String { grant.path + "/other.md" }
    }

    static func run() async throws {
        try await unsureThenApproved()
        try await failedChecksThenApproved()
        try await unsureThenDeclined()
        try await noThenApproved()
        try await tightenedWhileCardUp()
        try await durableRevisionMoved()
        try await approvalStaysWithItsCall()
        try await commandApproved()
        try await closureRules()
        try await storeApproved()
        try await handedOffApproved()
        print("  approved card OK (unsure, unreadable, failed and slow checks then approved, declined, a no then approved, rules tightened while the card is up, saved rules changed, one approval per call, commands, run reason, store, handed-off work)")
    }

    nonisolated static func folder(_ label: String) throws -> Folder {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("approved-card-" + label + "-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return Folder(base: base, grant: try FolderGrant.make(url: base))
    }

    nonisolated static func write(_ id: String, _ path: String, _ content: String) -> NativeChatToolCall {
        NativeChatToolCall(id: id, name: NativeFolderTools.writeName, arguments: "{\"path\":\"\(path)\",\"content\":\"\(content)\"}")
    }

    nonisolated static func counted(_ tool: NativeToolDefinition, _ writes: NativeChatRulesCounter) -> NativeToolDefinition {
        guard tool.name == NativeFolderTools.writeName else { return tool }
        var made = tool
        let inner = tool.execute
        made.execute = { arguments in
            let value = try await inner(arguments)
            writes.hit()
            return value
        }
        return made
    }

    static func tools(_ chat: Chat, _ folder: Folder, writes: NativeChatRulesCounter) -> Tools {
        let rules = chat.rules
        let conversation = chat.turn.conversationID
        let grant = folder.grant
        return { words, uses in
            let said = words.said
            let made = NativeFolderTools.definitions(grants: { [grant] }, ledger: NativeFileChangeLedger(), edits: .ask, trash: .ask,
                live: { rules.resolver(for: conversation, requestText: said, typed: words).decision(for: $0) },
                liveTargets: { ChatStore.folderDecision(rules, conversationID: conversation, requestText: said, typed: words, uses: uses,
                                                        action: $0, subjects: $1) },
                instruction: { ChatStore.folderInstruction(rules, conversationID: conversation, requestText: said, typed: words, uses: uses,
                                                           action: $0, subjects: $1, call: $2) })
            return made.map { counted($0, writes) }
        }
    }

    nonisolated static func spendRows(_ database: DatabaseQueue) throws -> Int {
        try database.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM native_instruction_uses") ?? 0 }
    }

    static func authorizer(_ script: NativeAuthorizationScript, chat: Chat, rows: NativeApprovedCardCounts,
                           deadline: Duration = .seconds(5)) -> NativeRequestAuthorizer {
        let database = chat.repository.database
        let transport: NativeRequestAuthorizer.Transport = { messages in
            if !NativeRequestAuthorizer.asksRestrictions(messages) { rows.add((try? spendRows(database)) ?? -1) }
            return try await script.respond(messages)
        }
        return NativeRequestAuthorizer(transport: transport, deadline: deadline)
    }

    static func reply(_ chat: Chat, check: NativeRequestAuthorizer, calls: [[NativeChatToolCall]], tools: Tools,
                      card: @escaping @Sendable () -> NativeCardChoiceKind) async throws -> [NativeToolActivity] {
        let turn = chat.turn
        guard let attempt = turn.attempt else { throw NativeTaskFixture.Failure.assertion("The reply has an attempt") }
        let words = chat.store.typedWords(for: turn)
        let uses = chat.store.turnInstructionUses(for: turn)
        let definitions = tools(words, uses)
        let ledger = NativeEffectLedgerStore(database: chat.repository.database)
        let effects = NativeChatEffectLedger(ledger: ledger, rules: chat.rules, grants: chat.grants, records: nil, conversationID: turn.conversationID,
                                             turnID: turn.id.uuidString, attempt: attempt.uuidString, userMessageID: turn.userMessageID)
        let hook = NativeChatEffectHook(
            revisions: { effects.revisions() },
            propose: { await effects.propose($0) },
            admit: { await effects.admit($0, decision: $1, answer: $2) },
            decline: { await effects.decline($0, answer: $1) },
            confirm: { _, _ in NativeCardAnswer(kind: card(), byPerson: true) },
            answered: { _, _ in },
            settle: { await effects.settle($0, $1) })
        var rounds: [[NativeChatStreamSnapshot]] = calls.map { [NativeChatStreamSnapshot(content: "", toolCalls: $0, finishReason: "tool_calls")] }
        rounds.append([NativeChatStreamSnapshot(content: "Done.", toolCalls: [], finishReason: "stop")])
        let request = NativeTrustedRequest.typed(words, messageID: turn.userMessageID, conversationID: turn.conversationID)
        let loop = NativeToolLoop(transport: ScriptedNativeToolTransport(rounds: rounds), registry: NativeToolRegistry(definitions: definitions),
                                  executionTimeout: .seconds(5), authorizer: check, request: request, effects: hook)
        var final: NativeToolTurnSnapshot?
        for try await snapshot in loop.stream(messages: [NativeChatMessage(role: "user", content: words.said)], model: "local-model",
                                              enabledToolIDs: Set(definitions.map(\.id))) {
            final = snapshot
        }
        return final?.activities ?? []
    }

    nonisolated static func contents(_ path: String) -> String? {
        try? String(contentsOfFile: path, encoding: .utf8)
    }

    nonisolated static func refusedForWrongReason(_ result: String?) -> Bool {
        let text = result ?? ""
        let uncleared = text.contains(NativeRuleResolver.unclearedMessage)
        let changed = text.contains(NativeRuleResolver.changedMessage)
        return uncleared || changed
    }

    static func approvedThenCleared(_ label: String, first: NativeAuthorizationScript.Reply, deadline: Duration) async throws {
        let require = NativeTaskFixture.require
        let place = try folder("approved")
        defer { try? FileManager.default.removeItem(at: place.base) }
        let chat = try NativeInstructionSpentFixture.chat(typed, rules: [.fileEdits: .ask])
        let writes = NativeChatRulesCounter()
        let cards = NativeChatRulesCounter()
        let rows = NativeApprovedCardCounts()
        let script = NativeAuthorizationScript(first)
        let check = authorizer(script, chat: chat, rows: rows, deadline: deadline)
        let calls: [[NativeChatToolCall]] = [[write("first", place.notes, "one")], [write("second", place.notes, "two")]]
        let steps = try await reply(chat, check: check, calls: calls, tools: tools(chat, place, writes: writes)) {
            cards.hit()
            script.answer(.authorized)
            return .allowOnce
        }
        try require(steps.count == 2, "Both writes were tried: \(label)")
        let approved = steps[0]
        let cleared = steps[1]
        let approvedRan: Bool = approved.state == .succeeded && approved.confirmationRequired
        try require(approvedRan && !refusedForWrongReason(approved.result),
                    "\(label) then approved runs the write with its normal result: \(approved.result ?? "")")
        try require(approved.ranBecause == nil, "\(label) then approved never reads as run because the person asked")
        let clearedRan: Bool = cleared.state == .succeeded && !cleared.confirmationRequired
        try require(clearedRan && cards.count == 1 && cleared.ranBecause == .instruction && script.calls == 2,
                    "\(label): the typed request was still there for the next write, which ran with no card: \(cleared.state)")
        try require(writes.count == 2 && contents(place.notes) == "two", "\(label): each write ran exactly once: \(writes.count)")
        try require(rows.all == [0, 0], "\(label): nothing was spent by the approved write: \(rows.all)")
        let spent = try NativeInstructionSpentFixture.rows(chat)
        try require(spent.count == 1, "\(label): the cleared write spent the typed request once: \(spent)")
    }

    static func unsureThenApproved() async throws {
        try await approvedThenCleared("An unsure answer", first: .unclear, deadline: .seconds(5))
    }

    static func failedChecksThenApproved() async throws {
        try await approvedThenCleared("An unreadable answer", first: .text("{\"run\": true}"), deadline: .seconds(5))
        try await approvedThenCleared("A failed check", first: .failure, deadline: .seconds(5))
        try await approvedThenCleared("A check that ran out of time", first: .silence, deadline: .milliseconds(300))
    }

    static func unsureThenDeclined() async throws {
        let require = NativeTaskFixture.require
        let place = try folder("declined")
        defer { try? FileManager.default.removeItem(at: place.base) }
        let chat = try NativeInstructionSpentFixture.chat(typed, rules: [.fileEdits: .ask])
        let writes = NativeChatRulesCounter()
        let cards = NativeChatRulesCounter()
        let script = NativeAuthorizationScript(.unclear)
        let check = authorizer(script, chat: chat, rows: NativeApprovedCardCounts())
        let steps = try await reply(chat, check: check, calls: [[write("first", place.notes, "one")]], tools: tools(chat, place, writes: writes)) {
            cards.hit()
            return .decline
        }
        let refused: Bool = steps.first?.state == .failed && cards.count == 1
        let untouched: Bool = writes.count == 0 && !FileManager.default.fileExists(atPath: place.notes)
        try require(refused && untouched && (try NativeInstructionSpentFixture.rows(chat)).isEmpty,
                    "An unsure answer then a declined card writes nothing and spends nothing")
    }

    static func noThenApproved() async throws {
        let require = NativeTaskFixture.require
        let place = try folder("refused")
        defer { try? FileManager.default.removeItem(at: place.base) }
        let chat = try NativeInstructionSpentFixture.chat(typed, rules: [.fileEdits: .ask])
        let writes = NativeChatRulesCounter()
        let cards = NativeChatRulesCounter()
        let script = NativeAuthorizationScript(.notAuthorized)
        let check = authorizer(script, chat: chat, rows: NativeApprovedCardCounts())
        let calls: [[NativeChatToolCall]] = [[write("first", place.notes, "one")], [write("second", place.notes, "two")]]
        let steps = try await reply(chat, check: check, calls: calls, tools: tools(chat, place, writes: writes)) {
            cards.hit()
            return cards.count == 1 ? .allowOnce : .decline
        }
        try require(steps.first?.state == .succeeded && steps.first?.ranBecause == nil && contents(place.notes) == "one",
                    "A no then an approval runs the write once and reads as approved")
        let held: Bool = steps.count == 2 && steps[1].confirmationRequired && steps[1].state == .failed
        try require(held && cards.count == 2 && script.calls == 1 && writes.count == 1,
                    "After a no then an approval the same request goes straight to the card with no second check")
        let saved = try NativeInstructionSpentFixture.rows(chat)
        try require(saved == [NativeInstructionUseStore.refusalHolder], "The no is still remembered for the message: \(saved)")
    }

    static func tightenedWhileCardUp() async throws {
        let require = NativeTaskFixture.require
        let place = try folder("tightened")
        defer { try? FileManager.default.removeItem(at: place.base) }
        guard let target = NativeRuleTarget.folder(place.grant.path) else { throw NativeTaskFixture.Failure.assertion("The folder is a target") }
        var handing = NativeRules.defaults
        handing.set(.handOff, for: .fileEdits)
        let handOff = handing
        let never = NativeRuleRecord(scope: .everywhere, action: .fileEdits, toolID: nil, target: target, effect: .forbid, statement: "Never change files here")
        let cases: [(label: String, cause: String, tighten: @Sendable (NativeRuleSource) -> Void)] = [
            ("file edits left to the person", NativeActionClass.fileEdits.title, { $0.setGlobal(handOff) }),
            ("a saved never rule", "Your rule: Never", { $0.setRecords([never]) }),
        ]
        for item in cases {
            let chat = try NativeInstructionSpentFixture.chat(typed, rules: [.fileEdits: .ask])
            let rules = chat.rules
            let writes = NativeChatRulesCounter()
            let script = NativeAuthorizationScript(.unclear)
            let check = authorizer(script, chat: chat, rows: NativeApprovedCardCounts())
            let tighten = item.tighten
            let steps = try await reply(chat, check: check, calls: [[write("first", place.notes, "one")]], tools: tools(chat, place, writes: writes)) {
                tighten(rules)
                return .allowOnce
            }
            let result = steps.first?.result ?? ""
            let untouched: Bool = writes.count == 0 && !FileManager.default.fileExists(atPath: place.notes)
            try require(steps.first?.state == .failed && untouched, "With \(item.label) while the card is up, the approved write does not run: \(result)")
            let changed: Bool = result.contains(NativeRuleResolver.changedMessage)
            let ruled: Bool = steps.first?.why != nil && result.contains(item.cause)
            try require(!result.contains(NativeRuleResolver.unclearedMessage) && (changed || ruled),
                        "With \(item.label) the model is told the real reason: \(result)")
        }
    }

    static func durableRevisionMoved() async throws {
        let require = NativeTaskFixture.require
        let place = try folder("durable")
        defer { try? FileManager.default.removeItem(at: place.base) }
        let repository = try LocalChatRepository(inMemory: true)
        let records = NativeRuleRecordStore(database: repository.database)
        let rules = NativeRuleSource()
        ChatStore.prepareRules(rules, from: records)
        var asking = NativeRules.defaults
        asking.set(.ask, for: .fileEdits)
        rules.setGlobal(asking)
        let chat = "approved-card-durable"
        let words = NativeTypedWords(typed: typed)
        let uses = NativeInstructionUses(messageID: UUID(), conversationID: chat)
        let decided = NativeApprovedCardDecisions()
        let unrelated = NativeRuleRecord(scope: .conversation(chat), action: .networkSends, toolID: "fixture-other", effect: .allow,
                                         statement: "Always post to the garden log here")
        let grant = place.grant
        let made = NativeFolderTools.definitions(grants: { [grant] }, ledger: NativeFileChangeLedger(), edits: .ask, trash: .ask,
            liveTargets: { action, subjects in
                let verdict = ChatStore.folderDecision(rules, store: records, conversationID: chat, requestText: typed, typed: words, uses: uses,
                                                       action: action, subjects: subjects)
                decided.add(verdict.decision)
                if decided.bumps { _ = try? records.add(unrelated) }
                return verdict
            })
        guard let writer = made.first(where: { $0.name == NativeFolderTools.writeName }) else {
            throw NativeTaskFixture.Failure.assertion("The write tool exists")
        }
        let arguments: [String: NativeJSONValue] = ["path": .string(place.notes), "content": .string("one")]
        decided.bumps = true
        var failure: String?
        do {
            _ = try await NativeToolCallContext.$confirmed.withValue(true) { try await writer.execute(arguments) }
        } catch { failure = error.localizedDescription }
        let acting: Bool = decided.all.last == .act(.instruction)
        try require(acting, "The live decision was still to act on the typed request: \(decided.all)")
        try require(failure == NativeRuleResolver.changedMessage && !FileManager.default.fileExists(atPath: place.notes),
                    "A saved rule change between the card and the approval stops the write with the rules changed reason: \(failure ?? "ran")")
        ChatStore.reloadRules(rules, from: records)
        decided.bumps = false
        _ = try await NativeToolCallContext.$confirmed.withValue(true) { try await writer.execute(arguments) }
        try require(contents(place.notes) == "one", "With the saved rules settled the approved write runs")
    }

    static func approvalStaysWithItsCall() async throws {
        let require = NativeTaskFixture.require
        let place = try folder("bound")
        defer { try? FileManager.default.removeItem(at: place.base) }
        var chat = try NativeInstructionSpentFixture.chat(typed, rules: [.fileEdits: .ask])
        let writes = NativeChatRulesCounter()
        let cards = NativeChatRulesCounter()
        let script = NativeAuthorizationScript(.unclear)
        let check = authorizer(script, chat: chat, rows: NativeApprovedCardCounts())
        let calls: [[NativeChatToolCall]] = [[write("first", place.notes, "one")], [write("changed", place.notes, "changed")],
                                             [write("elsewhere", place.other, "one")]]
        let steps = try await reply(chat, check: check, calls: calls, tools: tools(chat, place, writes: writes)) {
            cards.hit()
            return cards.count == 1 ? .allowOnce : .decline
        }
        try require(steps.count == 3 && steps[0].state == .succeeded && writes.count == 1, "The approved write runs")
        let changedAsked: Bool = steps[1].confirmationRequired && steps[1].state == .failed
        let elsewhereAsked: Bool = steps[2].confirmationRequired && steps[2].state == .failed
        try require(changedAsked && elsewhereAsked && cards.count == 3,
                    "Changed arguments and a different file each get their own card and don't ride the earlier approval")
        let kept: Bool = contents(place.notes) == "one" && !FileManager.default.fileExists(atPath: place.other)
        try require(kept, "Nothing but the approved write changed a file")
        try NativeInstructionSpentFixture.retry(&chat)
        let again = try await reply(chat, check: check, calls: [[write("first", place.notes, "replayed")]], tools: tools(chat, place, writes: writes)) {
            cards.hit()
            return .decline
        }
        let replayAsked: Bool = again.first?.confirmationRequired == true && again.first?.state == .failed
        try require(replayAsked && cards.count == 4 && writes.count == 1 && contents(place.notes) == "one",
                    "A replayed reply gets its own card and never runs on the earlier approval")
    }

    static func commandApproved() async throws {
        let require = NativeTaskFixture.require
        let place = try folder("command")
        defer { try? FileManager.default.removeItem(at: place.base) }
        let grant = place.grant
        var asking = NativeRules.defaults
        asking.set(.ask, for: .commands)
        let rules = NativeRuleSource()
        rules.setGlobal(asking)
        let conversation = "approved-card-command"
        let command = "Run `echo hi`"
        let words = NativeTypedWords(typed: command)
        let message = UUID()
        let uses = NativeInstructionUses(messageID: message, conversationID: conversation)
        let recorder = NativeCommandRunRecorder()
        let live = ChatStore.commandLive(rules, store: nil, conversationID: conversation, requestText: command, typed: words, uses: uses)
        let definitions = NativeCommandTools.definitions(grants: { [grant] }, decision: .ask, reason: { _ in nil }, record: { recorder.add($0) },
                                                         live: live.live, liveTargets: live.liveTargets,
                                                         instruction: { typedCommand, action, subjects, call in
                                                             ChatStore.commandInstruction(rules, conversationID: conversation, requestText: command, typed: words,
                                                                                          uses: uses, command: typedCommand, action: action, subjects: subjects,
                                                                                          call: call)
                                                         })
        let script = NativeAuthorizationScript(.unclear)
        let cards = NativeChatRulesCounter()
        let run = NativeChatToolCall(id: "run", name: NativeCommandTools.runName, arguments: "{\"command\":\"echo hi\"}")
        let again = NativeChatToolCall(id: "again", name: NativeCommandTools.runName, arguments: "{\"command\":\"echo hi\"}")
        let rounds: [[NativeChatStreamSnapshot]] = [SelfTest.restrictionRound([run]), SelfTest.restrictionRound([again]), SelfTest.restrictionDone]
        guard let request = NativeTrustedRequest.typed(words, messageID: message, conversationID: conversation) else {
            throw NativeTaskFixture.Failure.assertion("The typed command makes a request")
        }
        let loop = NativeToolLoop(transport: ScriptedNativeToolTransport(rounds: rounds), registry: NativeToolRegistry(definitions: definitions),
                                  confirm: { _ in
                                      cards.hit()
                                      script.answer(.authorized)
                                      return true
                                  }, authorizer: script.authorizer(), request: request)
        var final: NativeToolTurnSnapshot?
        for try await snapshot in loop.stream(messages: [NativeChatMessage(role: "user", content: command)], model: "local-model",
                                              enabledToolIDs: [NativeCommandTools.toolID]) {
            final = snapshot
        }
        let steps = final?.activities ?? []
        let runs = recorder.recorded
        try require(runs.count == 2 && cards.count == 1 && script.calls == 2, "An unsure command then an approval runs once, and the next runs with no card")
        let first = runs[0]
        try require(first.outcome == .ran && first.reason != .instruction && steps.first?.ranBecause == nil,
                    "The approved command is not recorded as run because the person asked: \(String(describing: first.reason))")
        try require(runs[1].reason == .instruction && steps.last?.confirmationRequired == false,
                    "The typed command was still there for the next run, which reads as asked for")
    }

    static func closureRules() async throws {
        let require = NativeTaskFixture.require
        let sent = NativeChatRulesCounter()
        let message = UUID()
        let uses = NativeInstructionUses(messageID: message, conversationID: SelfTest.authorizationChat)
        var asking = NativeRules.defaults
        asking.set(.ask, for: .networkSends)
        let rules = NativeRuleSource()
        rules.setGlobal(asking)
        let told = SelfTest.authorizationTold
        let wrapped = ChatStore.ruled(SelfTest.authorizationSender(sent), rules: rules, store: nil, conversationID: SelfTest.authorizationChat,
                                      requestText: told, typed: NativeTypedWords(typed: told), uses: uses)
        let arguments: [String: NativeJSONValue] = ["to": .string("ana@greenhouse.test"), "body": .string("one")]
        guard let pending = wrapped.instructionFor?(arguments) else { throw NativeTaskFixture.Failure.assertion("The typed send is offered for the check") }
        let signature = pending.signature

        for approval in [false, nil] as [Bool?] {
            var refusal: String?
            do {
                _ = try await NativeToolCallContext.$confirmed.withValue(approval) { try await wrapped.execute(arguments) }
            } catch { refusal = error.localizedDescription }
            try require(refusal == NativeRuleResolver.unclearedMessage && sent.count == 0,
                        "Without an approval or a cleared answer the send is refused as unchecked: \(String(describing: approval)) \(refusal ?? "ran")")
        }

        let approvedSink = NativeToolReasonSink()
        _ = try await NativeToolCallContext.$confirmed.withValue(true) {
            try await NativeToolCallContext.$reason.withValue(approvedSink) { try await wrapped.execute(arguments) }
        }
        try require(sent.count == 1 && approvedSink.value != .instruction, "An approved send runs with no cleared answer and no asked for reason")
        try require(!uses.used(signature), "An approved send leaves the typed request unspent")

        let request = try SelfTest.authorizationRequest(told, message: message)
        let decision = NativeAuthorizationDecision(.authorized, source: .model, request: request, action: pending.action)
        let clearedSink = NativeToolReasonSink()
        _ = try await NativeToolCallContext.$confirmed.withValue(false) {
            try await NativeToolCallContext.$reason.withValue(clearedSink) {
                try await NativeRequestAuthorizer.$cleared.withValue(decision) {
                    try await NativeRequestAuthorizer.bound(wrapped, arguments) { try await wrapped.execute(arguments) }
                }
            }
        }
        try require(sent.count == 2 && clearedSink.value == .instruction && uses.used(signature),
                    "A cleared send still runs as asked for and spends the typed request")
    }

    static func storeApproved() async throws {
        let require = NativeTaskFixture.require
        let config = NativeChatConfig(baseURL: NativeSessionFixture.config.baseURL, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        let posted = NativeChatRulesCounter()
        let text: NativeJSONValue = .object(["type": .string("string")])
        let properties: NativeJSONValue = .object(["to": text, "body": text])
        var send = NativeToolDefinition(id: "capability-send_mail", name: "send_mail", title: "Send mail", description: "Send a short note",
                                        parameters: .object(["type": .string("object"), "properties": properties, "required": .array([.string("to")])]),
                                        confirmation: .none, action: .networkSends, isAvailable: { true },
                                        execute: { _ in posted.hit(); return .object(["sent": .bool(true)]) })
        send.ruleSubjects = { arguments in
            guard case .string(let to)? = arguments["to"], let target = NativeRuleTarget.make(.recipient, to) else { return [] }
            return [[target]]
        }
        send.authorizable = true
        let call = SelfTest.restrictionRound([NativeChatToolCall(id: "post-call", name: "send_mail", arguments: "{\"to\":\"shed@example.com\",\"body\":\"Watered the beans\"}")])
        let store = ChatStore(nativeConfig: config, nativeTransport: ScriptedNativeToolTransport(rounds: [call, SelfTest.restrictionDone]),
                              repository: try LocalChatRepository(inMemory: true), nativeEnabledToolIDs: [send.id],
                              nativeToolRegistry: NativeToolRegistry(definitions: [send]), artifactPersistenceEnabled: false)
        let script = NativeAuthorizationScript(.unclear)
        store.requestAuthorization = script.transport
        await store.connect()
        store.newConversation()
        try require(store.sendText("Send the note to shed@example.com", fromComposer: true), "The typed message is accepted")
        try await NativeSessionFixture.eventually("The card appears") { !store.turnConfirmations.isEmpty }
        try require(posted.count == 0 && script.calls == 1, "An unsure answer waits on the card")
        guard let (messageID, card) = store.turnConfirmations.first.map({ ($0.key, $0.value) }) else {
            throw NativeTaskFixture.Failure.assertion("The card is waiting")
        }
        store.resolveTurnConfirmation(messageID, decision: .allowOnce, requestID: card.id, token: store.turnConfirmationTokens[messageID])
        try await NativeSessionFixture.eventually("The reply completes") {
            store.selected?.messages.last?.role == .assistant && store.selected?.messages.last?.state == .complete
        }
        let step = store.selected?.messages.last?.toolActivities.first
        let ran: Bool = step?.state == .succeeded && step?.ranBecause == nil
        try require(ran && posted.count == 1 && !refusedForWrongReason(step?.result),
                    "Through the store an unsure answer then an approval sends once: \(step?.result ?? "")")
    }

    static func handedOffApproved() async throws {
        let require = NativeTaskFixture.require
        let unclear: @Sendable (String) -> NativeHandedOffModel.Reply = { _ in .text(NativeRequestAuthorizer.refusalCheckReply(.unclear)) }
        let rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .act], script: NativeHandedOffFixture.rounds([[NativeHandedOffFixture.water]]),
                                                 check: unclear)
        let id = try NativeHandedOffFixture.create(rig, said: NativeHandedOffFixture.said, refusals: NativeCarriedRefusals(items: NativeHandedOffFixture.refused))
        let waiting = try await NativeHandedOffFixture.settle(rig)
        try require(waiting.state == .needsDecision && rig.harness.service.count("water_bed") == 0, "An unsure change waits on the card")
        let digest = try rig.harness.decision(waiting)["digest"] as? String
        try rig.harness.reply(waiting, "approve", digest: digest)
        let done = try await NativeHandedOffFixture.settle(rig)
        let told = NativeHandedOffFixture.answer(rig, NativeHandedOffFixture.water.id)
        let completed: Bool = done.state == .completed && rig.harness.service.count("water_bed") == 1
        let effects = try rig.harness.effects(id).filter { $0.state == .completed }
        try require(completed && effects.count == 1 && !refusedForWrongReason(told),
                    "Handed-off work runs an unsure change once after approval with its normal result: \(told ?? "")")

        let large = try await NativeWholeMessageFixture.wireRun(NativeWholeMessageFixture.slashed(160_000), context: 120_000)
        try require(large.record.state == .needsDecision && large.rig.harness.service.count("water_bed") == 0,
                    "A change from a message too large to check waits on the card")
        let largeDigest = try large.rig.harness.decision(large.record)["digest"] as? String
        try large.rig.harness.reply(large.record, "approve", digest: largeDigest)
        let largeDone = try await NativeHandedOffFixture.settle(large.rig)
        let largeTold = NativeHandedOffFixture.answer(large.rig, NativeHandedOffFixture.water.id)
        let largeRan: Bool = largeDone.state == .completed && large.rig.harness.service.count("water_bed") == 1
        let largeEffects = try large.rig.harness.effects(large.id).filter { $0.state == .completed }
        try require(largeRan && largeEffects.count == 1 && !refusedForWrongReason(largeTold),
                    "Handed-off work runs a change from a message too large to check once after approval: \(largeTold ?? "")")
    }
}

final class NativeApprovedCardDecisions: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [NativeRuleDecision] = []
    private var bumping = false

    var all: [NativeRuleDecision] { lock.withLock { seen } }
    var bumps: Bool {
        get { lock.withLock { bumping } }
        set { lock.withLock { bumping = newValue } }
    }
    func add(_ decision: NativeRuleDecision) { lock.withLock { seen.append(decision) } }
}
