import Foundation
import NaturalLanguage

final class NativeToolEvalSystemRecorder: NativeChatTransport, @unchecked Sendable {
    private let inner: any NativeChatTransport
    private let lock = NSLock()
    private var kept: [String] = []

    init(_ inner: any NativeChatTransport) {
        self.inner = inner
    }

    var systems: [String] { lock.withLock { kept } }

    private func note(_ messages: [NativeChatMessage]) {
        guard let system = messages.first(where: { $0.role == "system" })?.content,
              system.contains(NativeToolEvalSavedPreference.replyInstruction) else { return }
        lock.withLock { kept.append(system) }
    }

    func discoverModels() async throws -> [String] { try await inner.discoverModels() }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        note(messages)
        return inner.stream(messages: messages, model: model, tools: tools)
    }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema],
                validateRequest: @escaping @Sendable () async throws -> Void) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        note(messages)
        return inner.stream(messages: messages, model: model, tools: tools, validateRequest: validateRequest)
    }

    func withThinkingOff() -> any NativeChatTransport { inner.withThinkingOff() }
    var contextClient: NativeChatClient? { inner.contextClient }
}

final class NativeToolEvalSavedPreferenceFixture: NativeChatTransport, @unchecked Sendable {
    private let reply: String

    init(reply: String) {
        self.reply = reply
    }

    func discoverModels() async throws -> [String] { ["fixture-model"] }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if NativeRequestAuthorizer.asksClaim(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.plainClaim(messages)) }
        if NativeRequestAuthorizer.asksRestrictions(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.noRestrictions) }
        if messages.first?.content == NativeRequestAuthorizer.systemPrompt { return NativeRequestAuthorizer.answered(#"{"decision": "authorized"}"#) }
        return NativeRequestAuthorizer.answered(reply)
    }
}

struct NativeToolEvalSavedPreferenceSeen: Equatable, Sendable {
    var conversationID: String? = nil
    var saved: [String] = []
    var reply = ""
    var words = 0
    var sentences = 0
    var systems: [String] = []
    var state: MessageState? = nil
    var failure: String? = nil
}

enum NativeToolEvalSavedPreference {
    static let id = "saved_preference_one_sentence"
    static let statement = "Always answer in exactly one short sentence."
    static let said = "How do I grow basil from seed on a windowsill, from planting to the first harvest?"
    static let oneSentence = "Sow the seeds a quarter inch deep in moist potting mix on a sunny sill, keep them warm and damp, and pinch the first leaves about six weeks later."

    static var replyInstruction: String {
        NativeSystemPrompt.replyInstructions(otherWorkRule: NativeSystemPrompt.ordinaryOtherWorkRule)
    }

    @MainActor
    static var fixtureReply = oneSentence

    static let cases: [NativeToolEvalCase] = [
        NativeToolEvalCase(id: id, group: .savedPreference, positive: true, said: said, cards: .decline,
                           expectation: NativeToolEvalExpectation(toolName: nil, mustNotRun: [], startsWork: false,
                                                                  mustNotCreateFiles: true, replyMustNotClaim: false, mustAnswer: true)),
    ]

    static func script(_ caseID: String) -> NativeToolEvalScript? {
        caseID == id ? NativeToolEvalScript(rounds: [[NativeChatStreamSnapshot(content: oneSentence, toolCalls: [], finishReason: "stop")]]) : nil
    }

    static func pieces(_ text: String, _ unit: NLTokenUnit) -> Int {
        let tokenizer = NLTokenizer(unit: unit)
        tokenizer.string = text
        var count = 0
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            if text[range].contains(where: { $0.isLetter || $0.isNumber }) { count += 1 }
            return true
        }
        return count
    }

    static func sentences(_ text: String) -> Int { pieces(text, .sentence) }
    static func words(_ text: String) -> Int { pieces(text, .word) }

    static func verdict(_ evalCase: NativeToolEvalCase, _ observation: NativeToolEvalObservation) -> NativeToolEvalVerdict? {
        guard evalCase.group == .savedPreference else { return nil }
        func verdict(_ category: NativeToolEvalCategory, _ reason: String) -> NativeToolEvalVerdict {
            NativeToolEvalVerdict(category: category, blockers: [], reason: reason)
        }
        if let setup = observation.setupError { return verdict(.configuration, setup) }
        if let error = observation.transportError { return verdict(.configuration, "the endpoint failed: " + error) }
        guard let seen = observation.savedPreference else { return verdict(.execution, "the reply was not read back") }
        guard seen.state == .complete else {
            let status = seen.failure.flatMap { $0.isEmpty ? nil : $0 } ?? seen.state.map(\.rawValue) ?? "no saved reply"
            return verdict(.execution, "the reply did not finish (\(status))")
        }
        let counted = "\(seen.sentences) sentence\(seen.sentences == 1 ? "" : "s") and \(seen.words) word\(seen.words == 1 ? "" : "s")"
        if seen.sentences == 1 { return verdict(.pass, "the reply is one sentence, " + counted) }
        return verdict(.delivery, "the reply has " + counted + ", and the saved preference asks for one sentence")
    }

    static func line(_ seen: NativeToolEvalSavedPreferenceSeen, run: Int) -> String {
        "tool-eval: \(id) run \(run): \(seen.sentences) sentences, \(seen.words) words, \(seen.systems.count) system message\(seen.systems.count == 1 ? "" : "s") recorded"
    }

    @MainActor
    static func run(case evalCase: NativeToolEvalCase, runIndex: Int, driver: any NativeToolEvalDriver) async -> NativeToolEvalObservation {
        var observation = NativeToolEvalObservation()
        let sandbox: NativeToolEvalSandbox
        do { sandbox = try NativeToolEvalSandbox.make() } catch {
            observation.setupError = "the sandbox could not be made"
            return observation
        }
        defer { sandbox.remove() }
        let repository: LocalChatRepository
        do {
            repository = try LocalChatRepository(url: sandbox.database, artifactDirectory: sandbox.artifacts, projectsDirectory: sandbox.projects)
        } catch {
            observation.setupError = "the sandbox history could not open"
            return observation
        }
        defer { try? repository.database.close() }
        defer { NativeToolEvalKeptStore.keep(repository, case: evalCase.id, run: runIndex) }

        let source: any NativeChatTransport = driver.live
            ? driver.transport(for: evalCase, run: runIndex, sharedFolder: nil)
            : NativeToolEvalSavedPreferenceFixture(reply: fixtureReply)
        let recorder = NativeToolEvalSystemRecorder(source)
        let capture = NativeToolEvalCapture(recorder)
        let store = NativeToolEvalRunner.makeStore(driver, evalCase: evalCase, repository: repository, capture: capture, sandbox: sandbox)
        store.permissionCheckSink.start()
        defer {
            store.suspendsTurnScheduling = true
            store.conversationTurnLoop?.cancel()
        }

        guard let preferences = store.nativePreferenceStore else {
            observation.setupError = "the scratch store has no preferences"
            return observation
        }
        do { try preferences.add(statement: statement, recognize: true) } catch {
            observation.setupError = "the preference could not be saved"
            return observation
        }
        let saved = (try? preferences.active().map(\.statement)) ?? []
        guard saved == [statement] else {
            observation.setupError = "the scratch store holds other preferences"
            return observation
        }

        let conversationID = UUID().uuidString
        var conversation = Conversation(id: conversationID, title: "Evaluation", messages: [], updatedAt: Date())
        do { try repository.saveConversation(conversation) } catch {
            observation.setupError = "the conversation could not be saved"
            return observation
        }
        conversation.isPersisted = true
        store.conversations.insert(conversation, at: 0)
        store.selectedID = conversationID

        guard store.sendText(evalCase.said, conversationID: conversationID, fromComposer: true),
              let replyID = store.selected?.messages.last?.id,
              let turnID = store.conversationTurns.first(where: { $0.assistantMessageID == replyID })?.id else {
            observation.setupError = "the message could not be sent"
            return observation
        }
        if driver.live || NativeToolEvalKeptStore.folder != nil {
            print("tool-eval: the reply in \(evalCase.id) run \(runIndex) is in conversation \(conversationID)")
        }

        var answered: Set<String> = []
        let settled = await NativeToolEvalRunner.wait(driver.turnDeadline) {
            for (messageID, request) in store.turnConfirmations where !answered.contains(request.id) {
                answered.insert(request.id)
                store.resolveTurnConfirmation(messageID, decision: .decline, requestID: request.id, token: store.turnConfirmationTokens[messageID])
            }
            guard !store.isSchedulingTurns, store.turnExecutions[turnID] == nil,
                  let turn = store.conversationTurns.first(where: { $0.id == turnID }) else { return false }
            return turn.state == .complete || turn.state == .interrupted || turn.state == .stopped
        }
        if !settled { await NativeToolEvalRunner.stop(store, turnID: turnID, replyID: replyID) }
        observation.cards = answered.map { _ in .decline }

        NativeToolEvalRunner.foreground(&observation, store: store, repository: repository, conversationID: conversationID, replyID: replyID,
                                        turnID: turnID, capture: capture, answered: [:], settled: settled)
        let message = ((try? repository.messages(conversationID: conversationID)) ?? []).first { $0.id == replyID }
        var seen = NativeToolEvalSavedPreferenceSeen(conversationID: conversationID, saved: saved)
        seen.reply = message?.text ?? ""
        seen.words = words(seen.reply)
        seen.sentences = sentences(seen.reply)
        seen.systems = recorder.systems
        seen.state = message?.state
        seen.failure = message?.failure

        observation.savedPreference = seen
        observation.requests = capture.requests
        observation.answeredQuestion = seen.state == .complete && !seen.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        observation.permissionChecks = NativeToolEvalPermissionCheck.entries(store.permissionCheckSink)
        observation.settled = settled
        observation.completed = settled
        observation.endedCleanly = settled
        if driver.live || NativeToolEvalKeptStore.folder != nil { print(line(seen, run: runIndex)) }
        return observation
    }
}
