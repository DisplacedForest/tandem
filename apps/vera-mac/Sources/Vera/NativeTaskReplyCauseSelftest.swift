import Foundation
import GRDB

final class TaskReplyCauseWire: URLProtocol, @unchecked Sendable {
    static let domain = "causes.test"

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(domain) == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let scenario = url.host?.split(separator: ".").first.map(String.init),
              scenario != "timeout" else { return }
        let (status, body) = Self.reply(scenario)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static let partial = "Partial section that ran out of ro"
    static let privateWord = "private-project-name"
    static let shortKey = "sk-a1B2c3D4e5F6g7H8"

    static func choice(_ content: String, finish: String?, calls: [[String: Any]]? = nil) -> Data {
        var message: [String: Any] = ["role": "assistant", "content": content]
        if let calls { message["tool_calls"] = calls }
        var choice: [String: Any] = ["index": 0, "message": message]
        if let finish { choice["finish_reason"] = finish }
        return (try? JSONSerialization.data(withJSONObject: ["choices": [choice]])) ?? Data()
    }

    static func reply(_ scenario: String) -> (Int, Data) {
        switch scenario {
        case "stop": return (200, choice("{\"text\":\"A complete section.\"}", finish: "stop"))
        case "length": return (200, choice(partial, finish: "length"))
        case "lengthtools": return (200, choice(partial, finish: "length",
                                                calls: [["id": "call-1", "type": "function", "function": ["name": "lookup", "arguments": "{\"q\":"]]]))
        case "secret": return (200, choice("A complete section.", finish: privateWord))
        case "key": return (200, choice("A complete section.", finish: shortKey))
        case "missing": return (200, choice("A complete section.", finish: nil))
        case "filter": return (200, choice("A complete section.", finish: "content_filter"))
        case "odd": return (200, choice("A complete section.", finish: "stopped because of several reasons"))
        case "tools": return (200, choice("", finish: "tool_calls",
                                          calls: [["id": "call-1", "type": "function", "function": ["name": "lookup", "arguments": "{}"]]]))
        case "empty": return (200, choice(" \n ", finish: "stop"))
        case "unreadable": return (200, Data("not a reply".utf8))
        case "error": return (200, (try? JSONSerialization.data(withJSONObject: ["error": ["message": "Upstream failed", "code": 500]])) ?? Data())
        case "large": return (200, choice(String(repeating: "a", count: NativeTaskGenerationCompletion.maximumBytes + 1), finish: "stop"))
        case "huge": return (200, Data(repeating: 32, count: NativeTaskGenerationCompletion.maximumBytes + 100))
        default: return (503, Data("{}".utf8))
        }
    }

    static func binding(_ scenario: String) throws -> NativeTaskProfileBinding {
        NativeTaskProfileBinding(id: UUID().uuidString, profileID: "causes-profile",
            provider: try NativeTaskEngineIdentity(URL(string: "https://\(scenario).\(domain)/v1")!),
            savedModel: "causes-model", executionModel: "causes-model", limits: try NativeTaskGenerationLimits())
    }

    static func complete(_ scenario: String, job: NativeTaskGenerationJob) async throws -> NativeTaskGenerationCompletion {
        let binding = try binding(scenario)
        let config = NativeChatConfig(baseURL: binding.provider.base, apiKey: "causes-key", model: binding.executionModel, chatTemplateKwargs: nil)
        let limits = scenario == "timeout" ? NativeTaskTransportLimits(connectAndSend: 0.3, firstReply: 0.3, replyIdle: 0.3) : NativeTaskTransportLimits()
        return try await NativeTaskProvider.completion(config: config, binding: binding, job: job, limits: limits,
                                                       protocolClasses: [TaskReplyCauseWire.self], diagnostics: { _ in })
    }
}

final class TaskReasoningWire: URLProtocol, @unchecked Sendable {
    static let host = "live.reasoning.test"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var bodies: [Data] = []
    nonisolated(unsafe) private static var cutFirst = false

    static func reset(cutFirst cut: Bool) { lock.withLock { bodies = []; cutFirst = cut } }
    static var seen: [Data] { lock.withLock { bodies } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let body = Self.read(request)
        let cut = Self.lock.withLock { () -> Bool in
            Self.bodies.append(body)
            return Self.cutFirst && Self.bodies.count == 1
        }
        let data = cut ? TaskReplyCauseWire.choice(TaskReplyCauseWire.partial, finish: "length")
            : TaskReplyCauseWire.choice("{\"text\":\"Section from the wire.\"}", finish: "stop")
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func read(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    static func complete(job: NativeTaskGenerationJob, liveReasoning: Bool, limit: Int? = nil) async throws -> NativeTaskGenerationCompletion {
        let binding = NativeTaskProfileBinding(id: "live-binding", profileID: "live-profile",
            provider: try NativeTaskEngineIdentity(URL(string: "https://\(host)/v1")!),
            savedModel: "live-model", executionModel: "live-model", limits: try NativeTaskGenerationLimits())
        var options = NativeChatRequestOptions.none
        if liveReasoning { options.topLevel.append(.init(key: "reasoning", value: .object(["enabled": .bool(true)]), source: .saved)) }
        if let limit { options.topLevel.append(.init(key: "max_tokens", value: .number(Double(limit)), source: .saved)) }
        let config = NativeChatConfig(baseURL: binding.provider.base, apiKey: "live-key", model: binding.executionModel,
                                      chatTemplateKwargs: nil, streaming: false, options: options)
        return try await NativeTaskProvider.completion(config: config, binding: binding, job: job,
                                                       protocolClasses: [TaskReasoningWire.self], diagnostics: { _ in })
    }

    static func request(_ index: Int) -> (reasoning: Bool?, system: String) {
        let all = seen
        guard index < all.count, let object = try? JSONSerialization.jsonObject(with: all[index]) as? [String: Any] else { return (nil, "") }
        let reasoning = (object["reasoning"] as? [String: Any])?["enabled"] as? Bool
        let system = ((object["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
        return (reasoning, system)
    }
}

final class TaskCredentialBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    init(_ value: String?) { self.value = value }
    var current: String? { lock.withLock { value } }
    func set(_ next: String?) { lock.withLock { value = next } }
}

@MainActor
extension SelfTest {
    static func taskReplyCauses() async throws {
        try replyCauseWords()
        try sectionSizing()
        try sizingFieldsSaved()
        try replyCauseCheckpointCompatibility()
        try await replyCauseOldGenerationRow()
        try await replyCauseProvider()
        try await replyCauseSaved()
        try await documentShorterSection()
        try await documentCutShortPause()
        try await documentOutlineCutShortPause()
        try await replyCauseNoInventedCap()
        try await documentUnusableAnswer()
        try await documentModelChanged()
        try await documentCredentialLost()
        try await documentReasoningTurnedOn()
        try await documentReasoningTurnedOff()
        try await resourcePolicy()
    }

    private static func documentCredentialLost() async throws {
        let require = NativeTaskFixture.require
        let saved = NativeEndpointProfile(id: "fixture-profile", name: "Fixture", baseURL: "https://provider.test/v1",
            discoveredModels: ["fixture-model"], selectedModel: "fixture-model", selectionBasis: .user, lastDiscoveryAt: nil)
        var settings = NativeChatSettings.fresh
        settings.profiles = [saved]
        settings.activeProfileID = saved.id
        let box = TaskCredentialBox(nil)
        let configuration = NativeTaskConfiguration(settings: { settings }, credential: { _ in box.current })
        let binding = NativeTaskProfileBinding(id: UUID().uuidString, profileID: saved.id,
            provider: try NativeTaskEngineIdentity(URL(string: saved.baseURL)!), savedModel: saved.selectedModel,
            executionModel: saved.selectedModel, limits: try NativeTaskGenerationLimits(), requiresCredential: true)
        func loadCode() async -> String? {
            do { _ = try await configuration.load(binding); return nil }
            catch let failure as NativeTaskGenerationFailure { return failure.code }
            catch { return "other" }
        }
        var code = await loadCode()
        var available = await configuration.isAvailable(binding)
        try require(code == "credential_unavailable" && !available && configuration.matches(binding),
                    "An unreadable credential with the same model is a credential problem, not a model change")
        box.set("synthetic-key")
        code = await loadCode()
        available = await configuration.isAvailable(binding)
        try require(code == nil && available, "The credential coming back makes the profile usable again")
        settings.profiles[0].selectedModel = "another-model"
        code = await loadCode()
        available = await configuration.isAvailable(binding)
        try require(code == "profile_changed" && !available, "A different model is a model change")
        settings.profiles[0].selectedModel = saved.selectedModel
        box.set(nil)

        let repository = try LocalChatRepository(inMemory: true)
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: NativeTaskEngineCounter()) { job in
            if job.phase == "outline" { return sectionOutline() }
            _ = try await configuration.load(binding)
            return job.phase.hasPrefix("draft") ? .text("{\"text\":\"Draft for \(job.phase).\"}") : revisedReply(job)
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Bench plan", brief: "Workshop notes for the bench", inputs: ["Bench along the wall"])
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .needsDecision }, "A lost credential pauses the document")
        let snapshot = try repository.taskProjection(id: reference.id)!.snapshot!
        let card = try NativeTaskProjection.display(reference: try repository.taskReference(id: reference.id)!, snapshot: snapshot).card
        try require(card.canRetry && card.milestone == NativeTaskWorkerFailures.credentialUnreadableMessage
                    && card.milestone != NativeTaskWorkerFailures.modelChangedMessage && snapshot.checkpoint.failureReason == nil,
                    "The pause names the credential and offers Retry: \(card.milestone)")
        box.set("synthetic-key")
        await harness.tracker.retry(reference.id)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "Retry finishes once the credential is back")
        await harness.stop()
    }

    private static func documentReasoningTurnedOn() async throws {
        let require = NativeTaskFixture.require
        TaskReasoningWire.reset(cutFirst: true)
        let repository = try LocalChatRepository(inMemory: true)
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: NativeTaskEngineCounter(), profileOutputLimit: 1024) { job in
            if job.phase == "outline" { return sectionOutline() }
            if job.phase.hasPrefix("draft") { return try await TaskReasoningWire.complete(job: job, liveReasoning: true) }
            return revisedReply(job)
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Bench plan", brief: "Workshop notes for the bench", inputs: ["Bench along the wall"])
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "Reasoning turned on part way still finishes")
        try require(reference.createRequest.payload.nativeBinding?.reasoning == false, "The document was started with reasoning off")
        let count: Int = TaskReasoningWire.seen.count
        try require(count == 4, "The cut-off section was split in two, and each part was drafted once: \(count)")
        for index in 0..<count {
            let sent = TaskReasoningWire.request(index)
            try require(sent.reasoning == true, "Every request carried the live reasoning setting")
            try require(!sent.system.contains("at most") && !sent.system.contains(" characters"), "No section request names a size")
        }
        let checkpoint = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: try harness.engine.store.get(reference.remoteTaskID!).checkpoint)
        let report = try repository.taskProjection(id: reference.id)?.snapshot?.result?.report ?? ""
        let kept: Bool = checkpoint.revisions.joined().contains(TaskReplyCauseWire.partial) || report.contains(TaskReplyCauseWire.partial)
        try require(checkpoint.drafts == ["", "", ""] && checkpoint.revisions.count == 3 && !kept,
                    "No cut-short text was kept, and each draft is cleared once its section is revised")
        await harness.stop()
    }

    private static func documentReasoningTurnedOff() async throws {
        let require = NativeTaskFixture.require
        TaskReasoningWire.reset(cutFirst: false)
        let repository = try LocalChatRepository(inMemory: true)
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: NativeTaskEngineCounter(), profileReasoning: true,
                                                            profileOutputLimit: 1024) { job in
            if job.phase == "outline" { return sectionOutline() }
            if job.phase.hasPrefix("draft") { return try await TaskReasoningWire.complete(job: job, liveReasoning: false) }
            return revisedReply(job)
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Bench plan", brief: "Workshop notes for the bench", inputs: ["Bench along the wall"])
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "Reasoning turned off part way still finishes")
        let first = TaskReasoningWire.request(0)
        let saved: Bool = reference.createRequest.payload.nativeBinding?.reasoning == true
        try require(saved && first.reasoning == nil && first.system.contains(NativeDocumentWorker.sectionRequest),
                    "The request completes with the plain section request")
        await harness.stop()
    }

    private static func replyCauseWords() throws {
        let require = NativeTaskFixture.require
        typealias Words = NativeTaskWorkerFailures
        try require(Words.sectionCutShortMessage == "This section was too long to finish in one go, even after asking for a shorter one. The sections already written are kept. Try this step again?"
                    && Words.sectionEmptyMessage == "The answer for this section came back empty. The sections already written are kept. Try this step again?"
                    && Words.sectionUnusableMessage == "The answer for this section wasn't something Tandem could use. The sections already written are kept. Try this step again?"
                    && Words.stepCutShortMessage == "This step's answer was too long to finish in one go. Try this step again?"
                    && Words.stepEmptyMessage == "The answer for this step came back empty. Try this step again?"
                    && Words.stepUnusableMessage == "The answer for this step wasn't something Tandem could use. Try this step again?"
                    && Words.modelChangedMessage == "The model this document was using has changed in Settings. Start the document again to use the new one."
                    && Words.shorterSectionNote == "Asking for a shorter section."
                    && Words.credentialUnreadableMessage == "Tandem couldn't read the saved key for this model. Check it in Settings, then try this step again?",
                    "The new sentences read exactly as written")
        try require(Words.pauseMessage("credential_unavailable") == Words.credentialUnreadableMessage
                    && Words.pauseMessage("credential_unavailable", sections: true) == Words.credentialUnreadableMessage
                    && Words.retryPrompt(Words.pauseMessage("credential_unavailable")) == Words.credentialUnreadableMessage
                    && Words.pauseMessage("provider_auth") == "The saved model credential was not accepted.",
                    "An unreadable key has its own question, asked once, and a refused key keeps its line")
        let prefixed = SavedWording.argumentsLead + "The saved model credential is unavailable. Retry this step?"
        let ordinary = "Waiting for your decision. Send the booking request to the inspector?"
        try require(SavedWording.question(prefixed) == prefixed && SavedWording.question(Words.credentialUnreadableMessage) == Words.credentialUnreadableMessage
                    && SavedWording.question(ordinary) == ordinary, "A question is only swapped when the whole of it is an earlier line")
        let chosen = try OngoingWorkFixture.reference(conversationID: "credential-words", title: "Workshop inspection", workerType: "research",
                                                      state: "needs_decision", decision: ["id": "ordinary", "prompt": ordinary, "choices": ["decline", "approve"]])
        let prefixedCard = try OngoingWorkFixture.reference(conversationID: "credential-words", title: "Workshop plan", workerType: "document",
                                                            state: "needs_decision", decision: ["id": "prefixed", "prompt": prefixed, "choices": ["retry"]])
        try require(try NativeTaskProjection.display(reference: chosen, snapshot: chosen.snapshot).card.milestone == ordinary
                    && NativeTaskProjection.display(reference: prefixedCard, snapshot: prefixedCard.snapshot).card.milestone == prefixed,
                    "Cards show any other saved question exactly as saved")
        let scheduled = ChatStore()
        func waitingNote(_ question: String) -> String {
            scheduled.scheduleRunNote(NativeScheduleRun(id: "waiting-" + String(question.count), scheduleID: "credential-words", scheduledFor: Date(),
                                                        outcome: .waiting, detail: question)).plain(name: scheduled.companionName)
        }
        try require(waitingNote(prefixed) == prefixed && waitingNote(ordinary) == ordinary
                    && waitingNote(Words.credentialUnreadableMessage) == Words.credentialUnreadableMessage
                    && waitingNote("The saved model credential is unavailable. Retry this step?") == Words.credentialUnreadableMessage,
                    "A scheduled run waiting on a question shows it as saved, and only a whole earlier question in the new words")
        let finishedNote = scheduled.scheduleRunNote(NativeScheduleRun(id: "finished-note", scheduleID: "credential-words", scheduledFor: Date(),
                                                                         outcome: .failed, detail: NativeScheduler.retiredMissedNote))
        try require(finishedNote.plain(name: scheduled.companionName) == NativeScheduler.missedNote,
                    "A run that isn't waiting keeps the saved-note wording it had")
        for old in ["The saved model credential is unavailable.", "The saved model credential is unavailable. Retry this step?"] {
            try require(SavedWording.current(old) == Words.credentialUnreadableMessage && SavedWording.question(old) == Words.credentialUnreadableMessage,
                        "A saved credential line reads with the current words: \(old)")
            for workerType in ["document", "research"] {
                let waiting = try OngoingWorkFixture.reference(conversationID: "credential-words", title: "Workshop plan", workerType: workerType,
                                                               state: "needs_decision", decision: ["id": "saved", "prompt": old, "choices": ["retry"]])
                let card = try NativeTaskProjection.display(reference: waiting, snapshot: waiting.snapshot).card
                try require(card.milestone == Words.credentialUnreadableMessage && card.canRetry,
                            "A card paused with the earlier credential line shows the current one once: \(card.milestone)")
            }
        }
        try require(Words.outlineCutShortMessage == "The plan for this document was cut off before it finished, even after asking for a shorter one. Try this step again?"
                    && Words.replySentences.contains(Words.outlineCutShortMessage), "The plan line reads exactly as agreed")
        let agreed: [(String, String)] = [
            (Words.sectionUnusableAgainMessage, "The model's replies for this section weren't in a form Tandem could use, even after asking again. The sections already written are kept."),
            (Words.sectionTooLongMessage, "This section is too long for the model to write in one reply. The sections already written are kept."),
            (Words.planUnusableMessage, "The model's replies for the plan weren't in a form Tandem could use, even after asking again."),
            (Words.planTooLongMessage, "The plan is too long for the writing model to carry with each section, even after asking for a shorter one."),
            (Words.planGrewMessage, "The plan grew too long for the writing model to carry with this section. The sections already written are kept."),
            (Words.notesUnusableMessage, "The model's replies for the material weren't in a form Tandem could use, even after asking again."),
            (Words.askingAgainNote, "Asking for that again."),
            (Words.splittingNote, "Splitting a long section."),
        ]
        for (actual, expected) in agreed {
            try require(actual == expected && Words.replySentences.contains(actual), "The card line reads exactly as agreed: \(actual)")
            let prompt: String = Words.retryPrompt(actual)
            try require(prompt.hasSuffix("?"), "The card ends with the Retry question: \(prompt)")
        }
        let forbidden = ["provider_", "response_", "finish_reason", "finish reason", "model request", "\u{2014}"] + CompanionTalkControlFixture.banned
        for sentence in Words.replySentences {
            let lowered = sentence.lowercased()
            try require(!sentence.contains(where: \.isNumber) && !forbidden.contains(where: { lowered.contains($0) }),
                        "A new sentence carries no code, status or internal word: \(sentence)")
        }
        for code in Words.replyCodes {
            try require(!Words.pauseMessage(code, sections: true).contains(code) && !Words.pauseMessage(code).contains(code), "No code reaches the words: \(code)")
        }
        try require(Words.pauseMessage("response_cut_short", sections: true) == Words.sectionCutShortMessage
                    && Words.pauseMessage("response_empty", sections: true) == Words.sectionEmptyMessage
                    && ["response_finish", "response_tool_calls", "response_unreadable", "provider_error", "response_too_large"].allSatisfy {
                        Words.pauseMessage($0, sections: true) == Words.sectionUnusableMessage && Words.pauseMessage($0) == Words.stepUnusableMessage
                    }
                    && Words.pauseMessage("response_cut_short") == Words.stepCutShortMessage
                    && Words.pauseMessage("response_empty") == Words.stepEmptyMessage, "Each cause has its own words")
        try require(Words.pauseMessage("provider_response") == "Tandem couldn't get an answer just now. Try this step again?"
                    && Words.pauseMessage("request_timeout") == "Tandem couldn't get an answer just now. It took too long. Try this step again?",
                    "A missing answer says what happened and what to do")
        try require(Words.retryPrompt(Words.sectionEmptyMessage) == Words.sectionEmptyMessage
                    && Words.retryPrompt(Words.pauseMessage("request_timeout")) == Words.pauseMessage("request_timeout")
                    && Words.retryPrompt("The saved key was not accepted.") == "The saved key was not accepted. Retry this step?", "The question is asked once")
        try require(!Words.retriesAutomatically("response_cut_short") && Words.retriesAutomatically("response_empty")
                    && Words.retriesAutomatically("provider_error"), "Only a cut-short answer skips the one automatic retry")
        try require(Words.replyCodes.isSubset(of: NativeTaskGenerationExchange.failures)
                    && Words.replyCodes.allSatisfy({ NativeTaskTransportTiming.Outcome(rawValue: $0) != nil })
                    && NativeTaskGenerationExchange.failures.contains("provider_response"), "Every new cause is accepted where causes are checked")
    }

    private static func sectionSizing() throws {
        let require = NativeTaskFixture.require
        func binding(_ tokens: Int?, _ reasoning: Bool?) -> NativeTaskAdmissionBinding {
            NativeTaskAdmissionBinding(id: "binding-1", admissionBase: URL(string: "https://provider.test/v1")!,
                                       enrollmentDigest: String(repeating: "a", count: 64), outputTokens: tokens, reasoning: reasoning)
        }
        let request = try NativeResearchTaskRequest(objective: "Workshop notes", deliverables: ["Bench"], workerType: "document", title: "Plan")
        var checkpoint = NativeDocumentCheckpoint()
        checkpoint.phase = "draft"
        checkpoint.outline = [NativeDocumentSection(heading: "A", instructions: "B")]
        let identity = NativeWorkerIdentity(assistantName: nil, ownerName: nil)
        for saved in [binding(1024, false), binding(1024, true), binding(nil, nil), binding(1, false)] {
            let payload = NativeResearchTaskPayload(request: request, nativeBinding: saved)
            let prompt = NativeDocumentWorker.messages(payload: payload, checkpoint: checkpoint, identity: identity).first?.content ?? ""
            try require(prompt.contains(NativeDocumentWorker.sectionRequest) && !prompt.contains("at most"), "The section request names no size")
        }
        let old = try JSONDecoder().decode(NativeTaskAdmissionBinding.self, from: Data(
            "{\"admission_base\":\"https://provider.test/v1\",\"enrollment_digest\":\"\(String(repeating: "a", count: 64))\",\"id\":\"binding-1\"}".utf8))
        let oldWire = String(decoding: try nativeTaskEncoded(old), as: UTF8.self)
        try require(old.outputTokens == nil && old.reasoning == nil && !oldWire.contains("output_tokens") && !oldWire.contains("reasoning"),
                    "A binding saved before the cap was carried reads and writes exactly as before")
        var notes = NativeDocumentCheckpoint()
        notes.phase = "condense"
        let normal = binding(1024, false)
        let full: Int = NativeResourcePolicy(normal).replyCharacters
        try require(NativeDocumentWorker.condenseAllowance(notes, binding: normal) == full, "Notes ask for the reply room first")
        notes.shrinkStep = notes.stepKey
        notes.shrinks = 1
        try require(NativeDocumentWorker.condenseAllowance(notes, binding: normal) == full / 2, "Asking again for notes halves the size")
        notes.shrinks = 2
        let floor: Int = NativeResourcePolicy.shortestSectionCharacters
        try require(NativeDocumentWorker.condenseAllowance(notes, binding: normal) == max(floor, full / 4)
                    && NativeDocumentWorker.condenseAllowance(notes, binding: binding(1024, true)) == floor, "Notes never drop under their floor")
        checkpoint.reaskReason = "not_json"
        let shrinking = try JSONDecoder().decode(NativeTaskCheckpoint.self, from: try checkpoint.encoded())
        checkpoint.shrinkStep = checkpoint.stepKey
        let asking = try JSONDecoder().decode(NativeTaskCheckpoint.self, from: try checkpoint.encoded())
        checkpoint.splitting = true
        let splitting = try JSONDecoder().decode(NativeTaskCheckpoint.self, from: try checkpoint.encoded())
        checkpoint.drafts = ["Done"]
        checkpoint.outline.append(NativeDocumentSection(heading: "C", instructions: "D"))
        let movedOn = try JSONDecoder().decode(NativeTaskCheckpoint.self, from: try checkpoint.encoded())
        try require(NativeTaskProjection.documentMilestone(shrinking) == "Drafting section 1 of 1."
                    && NativeTaskProjection.documentMilestone(movedOn) == "Drafting section 2 of 2.",
                    "A card only says it is asking again while that step is the current one")
        try require(NativeTaskProjection.documentMilestone(asking) == NativeTaskWorkerFailures.askingAgainNote
                    && NativeTaskProjection.documentMilestone(splitting) == NativeTaskWorkerFailures.splittingNote,
                    "The card says it is asking again, or splitting, while it does")
        let longest = String(repeating: "a", count: 50_000)
        let wrapped = String(decoding: try JSONSerialization.data(withJSONObject: ["text": longest]), as: UTF8.self)
        try require(NativeDocumentWorker.parseSectionText(wrapped) == .accepted(longest)
                    && NativeDocumentWorker.parseSectionText(longest) == .accepted(longest), "A section has no size limit, written plainly or in the old object")
    }

    private static func sizingFieldsSaved() throws {
        let require = NativeTaskFixture.require
        func options(_ values: [String: NativeJSONValue]?) -> NativeChatRequestOptions {
            var options = NativeChatRequestOptions.none
            if let values { options.topLevel.append(.init(key: "reasoning", value: .object(values), source: .saved)) }
            return options
        }
        try require(NativeTaskConfiguration.reasoningOn(options(["enabled": .bool(true)]))
                    && !NativeTaskConfiguration.reasoningOn(options(["enabled": .bool(false), "effort": .string("high")]))
                    && NativeTaskConfiguration.reasoningOn(options(["effort": .string("high")]))
                    && !NativeTaskConfiguration.reasoningOn(options(["effort": .string("none")]))
                    && !NativeTaskConfiguration.reasoningOn(options(nil)), "Reasoning counts as on only when the saved settings turn it on")
        let repository = try LocalChatRepository(inMemory: true)
        let provider = try NativeTaskEngineIdentity(URL(string: "https://provider.test/v1")!)
        let thinking = NativeTaskProfileBinding(id: UUID().uuidString, profileID: "sizing-profile", provider: provider,
            savedModel: "sizing-model", executionModel: "sizing-model", limits: try NativeTaskGenerationLimits(),
            reasoning: true, outputLimit: 2048)
        let unlimited = NativeTaskProfileBinding(id: UUID().uuidString, profileID: "sizing-profile", provider: provider,
            savedModel: "sizing-model", executionModel: "sizing-model", limits: try NativeTaskGenerationLimits(), reasoning: true)
        let document = try NativeResearchTaskRequest(objective: "Workshop notes", deliverables: ["Bench"], workerType: "document", title: "Plan")
        let research = try NativeResearchTaskRequest(objective: "What color is the fictional moon Luma?", deliverables: ["A cited answer"])
        let remote = try NativeTaskEngineIdentity(URL(string: "https://server.test/api")!)
        func saved(_ engine: NativeTaskEngineIdentity, _ request: NativeResearchTaskRequest) throws -> NativeTaskAdmissionBinding? {
            try repository.prepareTaskReference(origin: try NativeTaskFixture.origin(repository), engine: engine, request: request,
                                                profile: thinking).createRequest.payload.nativeBinding
        }
        let local = try saved(NativeTaskLocalEngine.identity, document)
        try require(local?.outputTokens == 2048 && local?.reasoning == true
                    && NativeResourcePolicy(local).replyCharacters == 2784, "A local document saves the limit the person set and reasoning")
        let free = try repository.prepareTaskReference(origin: try NativeTaskFixture.origin(repository), engine: NativeTaskLocalEngine.identity,
                                                       request: document, profile: unlimited).createRequest.payload.nativeBinding
        let quarter: Int = NativeResourcePolicy.defaultContextTokens / NativeResourcePolicy.replyShareDivisor
        try require(free?.outputTokens == nil && NativeResourcePolicy(free).replyTokens == quarter,
                    "With no output limit set, a quarter of the context is left for the reply")
        func limit(_ value: NativeJSONValue?) -> Int? {
            var options = NativeChatRequestOptions.none
            if let value { options.topLevel.append(.init(key: "max_tokens", value: value, source: .saved)) }
            return NativeTaskConfiguration.outputLimit(options)
        }
        try require(limit(nil) == nil && limit(.number(4096)) == 4096 && limit(.number(0)) == nil && limit(.number(1.5)) == nil
                    && limit(.string("4096")) == nil && limit(.number(.infinity)) == nil, "Only a whole positive number the person saved counts as a limit")
        let localResearch = try saved(NativeTaskLocalEngine.identity, research)
        try require(localResearch?.contextTokens == NativeResourcePolicy.defaultContextTokens && localResearch?.outputTokens == 2048
                    && local?.contextTokens == NativeResourcePolicy.defaultContextTokens,
                    "Local documents and research save the context size, the documented default when nothing reported one")
        var reported = thinking
        reported.contextTokens = 200_000
        let large = try repository.prepareTaskReference(origin: try NativeTaskFixture.origin(repository), engine: NativeTaskLocalEngine.identity,
                                                        request: document, profile: reported).createRequest.payload.nativeBinding
        try require(large?.contextTokens == 200_000 && NativeResourcePolicy(large).promptBytes > NativeResourcePolicy(local).promptBytes,
                    "A reported context size is saved and gives a larger prompt room")
        for other in [try saved(remote, document), try saved(remote, research)] {
            let wire = try other.map { String(decoding: try nativeTaskEncoded($0), as: UTF8.self) } ?? ""
            try require(other != nil && other?.outputTokens == nil && other?.reasoning == nil && other?.contextTokens == nil
                        && !wire.contains("output_tokens") && !wire.contains("reasoning") && !wire.contains("context_tokens"),
                        "Requests that can reach the server carry no new fields")
        }
    }

    private static func replyCauseCheckpointCompatibility() throws {
        let require = NativeTaskFixture.require
        let old = "{\"attempt\":\"initial\",\"automatic_retry_step\":\"draft:0:0\",\"drafts\":[],\"errors\":[],\"outline\":[{\"heading\":\"A\",\"instructions\":\"B\"}],\"outline_attempts\":0,\"phase\":\"draft\",\"retry\":false,\"revisions\":[]}"
        let decoded = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: Data(old.utf8))
        try require(decoded.pauseCause == nil && decoded.shrinkStep == nil && decoded.shrinks == 0 && decoded.outline.count == 1
                    && decoded.automaticRetryStep == "draft:0:0", "A checkpoint saved before shrinking still decodes")
        var current = decoded
        current.pauseCause = "response_cut_short"
        current.shrinkStep = current.stepKey
        current.shrinks = 2
        let again = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: try current.encoded())
        try require(again == current, "The new checkpoint fields round trip")
        let detail = NativeTaskGenerationFailureDetail(phase: "draft-1", httpStatus: 200, finishReason: "length")
        try require(NativeTaskGenerationFailureDetail.restored(detail.stored()) == detail
                    && detail.stored() == "{\"finish_reason\":\"length\",\"http_status\":200,\"phase\":\"draft-1\"}"
                    && NativeTaskGenerationFailureDetail.restored(nil) == nil
                    && NativeTaskGenerationFailureDetail(phase: "draft-1", finishReason: "a reason with spaces").finishReason == "other"
                    && NativeTaskGenerationFailureDetail(phase: "draft-1", finishReason: TaskReplyCauseWire.privateWord).finishReason == "other"
                    && NativeTaskGenerationFailureDetail(phase: "draft-1", finishReason: TaskReplyCauseWire.shortKey).finishReason == "other"
                    && NativeTaskGenerationFailureDetail(phase: "draft-1").finishReason == nil
                    && NativeTaskGenerationFailureDetail(phase: "not a phase").phase == nil
                    && NativeTaskGenerationFailureDetail.restored("{\"finish_reason\":\"\(TaskReplyCauseWire.privateWord)\"}")?.finishReason == "other"
                    && NativeTaskGenerationFailureDetail(phase: "draft-1", httpStatus: 9000).httpStatus == nil, "The saved detail is small and bounded")
    }

    private static func replyCauseOldGenerationRow() async throws {
        let require = NativeTaskFixture.require
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("chat.sqlite")
        let referenceID = UUID()
        do {
            let old = try DatabaseQueue(path: url.path)
            try LocalChatRepository.migrator().migrate(old, upTo: NativeTaskStore.pauseMigration)
            let columns = try await old.read { db in try db.columns(in: "native_task_generations").map(\.name) }
            try require(!columns.contains("failure_detail"), "The old schema has no detail column")
            try await old.write { db in
                try db.execute(sql: "INSERT INTO native_task_outbox(id, intent_key) VALUES (?, ?)", arguments: [referenceID.uuidString, "old-intent"])
                try db.execute(sql: """
                    INSERT INTO native_task_generations(request_id, generation_key, messages_digest, reserved_until, state, failure)
                    VALUES (?, 'old:draft-0:initial-0', 'digest', 0, 'failed', 'provider_response')
                    """, arguments: [referenceID.uuidString])
            }
        }
        let repository = try LocalChatRepository(url: url)
        let (failure, detail) = try await repository.database.read { db in
            (try String.fetchOne(db, sql: "SELECT failure FROM native_task_generations WHERE request_id = ?", arguments: [referenceID.uuidString]),
             try LocalChatRepository.taskGenerationFailureDetail(db, referenceID: referenceID, key: "old:draft-0:initial-0"))
        }
        try require(failure == "provider_response" && detail == nil, "An old generation row keeps its code and reads with no detail")
    }

    private static func replyCauseJob(_ phase: String) -> NativeTaskGenerationJob {
        let messages = [NativeTaskGenerationMessage(role: "user", content: "Write one section")]
        return NativeTaskGenerationJob(id: UUID().uuidString, taskID: UUID().uuidString, bindingID: UUID().uuidString,
            enrollmentDigest: String(repeating: "a", count: 64), admissionBase: URL(string: "https://causes.test/v1")!,
            phase: phase, attempt: "initial-0", messages: messages, messagesDigest: NativeTaskGenerationJob.digest(messages),
            deadlineSeconds: 20, generation: 1)
    }

    static let replyCauseExpectations: [(scenario: String, code: String, status: Int?, finish: String?)] = [
        ("length", "response_cut_short", 200, "length"),
        ("missing", "response_finish", 200, nil),
        ("filter", "response_finish", 200, "content_filter"),
        ("odd", "response_finish", 200, "other"),
        ("secret", "response_finish", 200, "other"),
        ("key", "response_finish", 200, "other"),
        ("lengthtools", "response_cut_short", 200, "length"),
        ("tools", "response_tool_calls", 200, "tool_calls"),
        ("empty", "response_empty", 200, "stop"),
        ("unreadable", "response_unreadable", 200, nil),
        ("error", "provider_error", 200, nil),
        ("large", "response_too_large", 200, nil),
        ("huge", "response_too_large", 200, nil),
        ("status", "provider_unavailable", 503, nil),
        ("timeout", "request_timeout", nil, nil),
    ]

    private static func replyCauseProvider() async throws {
        let require = NativeTaskFixture.require
        let normal = try await TaskReplyCauseWire.complete("stop", job: replyCauseJob("draft-1"))
        try require(normal.content == "{\"text\":\"A complete section.\"}" && normal.finishReason == "stop", "A normal reply is accepted")
        for expected in replyCauseExpectations {
            do {
                _ = try await TaskReplyCauseWire.complete(expected.scenario, job: replyCauseJob("draft-1"))
                throw NativeTaskFixture.Failure.assertion("The \(expected.scenario) reply must fail")
            } catch let failure as NativeTaskGenerationFailure {
                try require(failure.code == expected.code
                            && failure.detail == NativeTaskGenerationFailureDetail(phase: "draft-1", httpStatus: expected.status, finishReason: expected.finish),
                            "The \(expected.scenario) reply has its own cause: \(failure.code) \(String(describing: failure.detail))")
            }
        }
        let replyKinds = Set(replyCauseExpectations.filter { $0.status == 200 }.map(\.code))
        try require(replyKinds == NativeTaskWorkerFailures.replyCodes, "Each kind of unusable reply has a distinct cause")
    }

    private static func replyCauseSaved() async throws {
        let require = NativeTaskFixture.require
        for expected in replyCauseExpectations {
            let repository = try LocalChatRepository(inMemory: true)
            let scenario = expected.scenario
            let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: NativeTaskEngineCounter()) { job in
                try await TaskReplyCauseWire.complete(scenario, job: job)
            }
            try await harness.start()
            let reference = try await harness.submitDocument(title: "Bench plan", brief: "Workshop notes for the bench", inputs: ["Bench along the wall"])
            let settled = try await harness.wait(seconds: 120) {
                let state = try harness.state(reference)
                return state == .needsDecision || state == .failed
            }
            try require(settled, "The \(scenario) document stops for a reason")
            let rows = try await repository.database.read { db in
                try Row.fetchAll(db, sql: "SELECT generation_key, failure FROM native_task_generations WHERE request_id = ? AND state = 'failed'",
                                 arguments: [reference.id.uuidString]).map { row -> (String?, NativeTaskGenerationFailureDetail?) in
                    (row["failure"], try LocalChatRepository.taskGenerationFailureDetail(db, referenceID: reference.id, key: row["generation_key"]))
                }
            }
            let detail = NativeTaskGenerationFailureDetail(phase: "outline", httpStatus: expected.status, finishReason: expected.finish)
            try require(!rows.isEmpty && rows.allSatisfy { $0.0 == expected.code && $0.1 == detail },
                        "The \(scenario) cause and its detail are saved: \(rows)")
            let raw = try await repository.database.read { db in
                try String.fetchAll(db, sql: """
                    SELECT request_id || generation_key || messages_digest || state || IFNULL(response, '') || IFNULL(failure, '') || IFNULL(failure_detail, '')
                    FROM native_task_generations WHERE request_id = ?
                    """, arguments: [reference.id.uuidString]).joined()
            }
            try require(!raw.contains(TaskReplyCauseWire.privateWord) && !raw.contains(TaskReplyCauseWire.shortKey)
                        && !raw.contains(TaskReplyCauseWire.partial), "No reply text reaches the saved rows for \(scenario)")
            let snapshot = try repository.taskProjection(id: reference.id)?.snapshot
            let events = try harness.engine.store.events(taskID: reference.remoteTaskID!).map { String(decoding: $0.data, as: UTF8.self) }.joined()
            let shown = (snapshot?.decision?.prompt ?? "") + events
            try require(!shown.contains(expected.code) && !shown.contains("finish_reason") && !shown.contains("http_status"),
                        "No cause code or detail reaches what a person sees for \(scenario)")
            await harness.stop()
        }
    }

    nonisolated private static func sectionOutline() -> NativeTaskGenerationCompletion {
        .text("{\"sections\":[{\"heading\":\"Layout\",\"instructions\":\"Describe the bench layout\"},{\"heading\":\"Tools\",\"instructions\":\"List the tools\"}]}")
    }

    private static func documentShorterSection() async throws {
        for scenario in ["length", "lengthtools"] { try await documentShorterSection(scenario) }
    }

    nonisolated static func isSplit(_ job: NativeTaskGenerationJob) -> Bool {
        job.phase == "outline" && job.messages.first?.content.contains("Replace it with two or more narrower sections") == true
    }

    nonisolated static func splitReply(_ tag: String) -> NativeTaskGenerationCompletion {
        let sections: [[String: String]] = [["heading": "First \(tag)", "instructions": "The first half"], ["heading": "Second \(tag)", "instructions": "The second half"]]
        let data = (try? JSONSerialization.data(withJSONObject: ["sections": sections])) ?? Data()
        return .text(String(decoding: data, as: UTF8.self))
    }

    nonisolated static func revisedReply(_ job: NativeTaskGenerationJob) -> NativeTaskGenerationCompletion {
        .text("{\"text\":\"Revised \(job.phase).\"}")
    }

    private static func documentShorterSection(_ scenario: String) async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter) { job in
            await recorder.record(job)
            if isSplit(job) { return splitReply("part") }
            if job.phase == "outline" { return sectionOutline() }
            if job.phase == "draft-0", await counter.count("generate:draft-0") == 1 {
                return try await TaskReplyCauseWire.complete(scenario, job: job)
            }
            if job.phase.hasPrefix("draft") { return .text("{\"text\":\"Draft for \(job.phase).\"}") }
            return revisedReply(job)
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Bench plan", brief: "Workshop notes for the bench", inputs: ["Bench along the wall"])
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "A section cut short once finishes after splitting it")
        let all = await recorder.all()
        let splits = all.filter(isSplit)
        let drafts = all.filter { $0.phase == "draft-0" }
        try require(splits.count == 1 && drafts.count == 2 && drafts[0].attempt != splits[0].attempt, "The cut-off section is split under a fresh attempt")
        let events = try harness.engine.store.events(taskID: reference.remoteTaskID!)
        let messages = events.compactMap { (try? NativeTaskStore.object($0.data))?["message"] as? String }
        try require(messages.contains(NativeTaskWorkerFailures.splittingNote), "The progress line says it is splitting: \(messages)")
        try require(!events.contains { $0.kind == "decision_received" }, "Nothing was asked of the person")
        let report = try repository.taskProjection(id: reference.id)?.snapshot?.result?.report ?? ""
        let order: [String] = ["## First part", "## Second part", "## Tools"]
        let positions: [Int] = order.compactMap { report.range(of: $0).map { report.distance(from: report.startIndex, to: $0.lowerBound) } }
        try require(positions.count == 3 && positions == positions.sorted() && !report.contains("## Layout"), "The split sections take the old one's place in order: \(report)")
        try require(!report.contains(TaskReplyCauseWire.partial), "No cut-short text is kept: \(report)")
        await harness.stop()
    }

    private static func documentCutShortPause() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let release = NativeTaskEngineCounter()
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter) { job in
            await recorder.record(job)
            if isSplit(job) {
                let asked: Int = await counter.count("generate:outline")
                return splitReply(String(asked))
            }
            if job.phase == "outline" { return sectionOutline() }
            if job.phase == "draft-1", await release.count("retry") == 0 {
                return try await TaskReplyCauseWire.complete("length", job: job)
            }
            if job.phase.hasPrefix("draft") { return .text("{\"text\":\"Draft for \(job.phase).\"}") }
            return revisedReply(job)
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Bench plan", brief: "Workshop notes for the bench", inputs: ["Bench along the wall"])
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .needsDecision }, "A section cut short after two splits pauses")
        let snapshot = try repository.taskProjection(id: reference.id)!.snapshot!
        let expected: String = NativeTaskWorkerFailures.retryPrompt(NativeTaskWorkerFailures.sectionTooLongMessage)
        try require(snapshot.decision?.prompt == expected && snapshot.decision?.choices == ["retry"],
                    "The pause gives the too-long line once: \(String(describing: snapshot.decision?.prompt))")
        let card = try NativeTaskProjection.display(reference: try repository.taskReference(id: reference.id)!, snapshot: snapshot).card
        try require(card.milestone == expected && card.canRetry, "The card shows the too-long line with Retry")
        let checkpoint = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: try harness.engine.store.get(reference.remoteTaskID!).checkpoint)
        try require(checkpoint.drafts == ["Draft for draft-0."] && checkpoint.pauseCause == "section_too_long" && checkpoint.currentShrinks == 2,
                    "The earlier section is kept and the cause is saved")
        let tries = await recorder.all().filter { $0.phase == "draft-1" }
        let splits = await recorder.all().filter(isSplit)
        try require(tries.count == 3 && splits.count == 2, "Three tries and two splits before the card: \(tries.count) \(splits.count)")
        await release.bump("retry")
        await harness.tracker.retry(reference.id)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "Retry after the pause finishes the document")
        let report = try repository.taskProjection(id: reference.id)?.snapshot?.result?.report ?? ""
        let firstDrafts = await counter.count("generate:draft-0")
        let after = await recorder.all().filter(isSplit).count
        try require(firstDrafts == 1 && after == 3 && report.contains("Revised revise-0.") && !report.contains(TaskReplyCauseWire.partial),
                    "Retry splits again and keeps the earlier section")
        await harness.stop()
    }

    private static func documentOutlineCutShortPause() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let release = NativeTaskEngineCounter()
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter) { job in
            await recorder.record(job)
            if job.phase == "outline", await release.count("retry") == 0 {
                return try await TaskReplyCauseWire.complete("length", job: job)
            }
            if job.phase == "outline" { return sectionOutline() }
            if job.phase.hasPrefix("draft") { return .text("{\"text\":\"Draft for \(job.phase).\"}") }
            return revisedReply(job)
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Bench plan", brief: "Workshop notes for the bench", inputs: ["Bench along the wall"])
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .needsDecision }, "A plan cut short three times pauses")
        let snapshot = try repository.taskProjection(id: reference.id)!.snapshot!
        try require(snapshot.decision?.prompt == NativeTaskWorkerFailures.outlineCutShortMessage && snapshot.decision?.choices == ["retry"],
                    "The pause gives the plain reason for the plan: \(String(describing: snapshot.decision?.prompt))")
        let card = try NativeTaskProjection.display(reference: try repository.taskReference(id: reference.id)!, snapshot: snapshot).card
        try require(card.milestone == NativeTaskWorkerFailures.outlineCutShortMessage && card.canRetry && card.status == .needsInput,
                    "The card shows the plan line with Retry, not a failure")
        let checkpoint = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: try harness.engine.store.get(reference.remoteTaskID!).checkpoint)
        try require(checkpoint.failureReason == nil && checkpoint.pauseCause == "response_cut_short", "The cause is saved and nothing blames the brief")
        let tries = await recorder.all().filter { $0.phase == "outline" }
        let systems: [String] = tries.map { $0.messages.first?.content ?? "" }
        try require(systems.count == 3, "The plan was asked for three times")
        let reason: String = NativeDocumentWorker.planCutOffReason
        let firstOpen: Bool = !systems[0].contains(reason)
        let laterAsk: Bool = systems[1].contains(reason) && systems[2].contains(reason)
        let numbered: Bool = systems.contains { $0.contains("under") }
        try require(firstOpen && laterAsk && !numbered, "The plan is asked for again with the reason and no number")
        await release.bump("retry")
        await harness.tracker.retry(reference.id)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "Retry after the plan pause finishes the document")
        await harness.stop()
    }

    private static func replyCauseNoInventedCap() async throws {
        let require = NativeTaskFixture.require
        TaskReasoningWire.reset(cutFirst: false)
        let job = replyCauseJob("draft-0")
        _ = try await TaskReasoningWire.complete(job: job, liveReasoning: false)
        _ = try await TaskReasoningWire.complete(job: job, liveReasoning: false, limit: 4096)
        let bodies = TaskReasoningWire.seen.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        try require(bodies.count == 2 && bodies[0]["max_tokens"] == nil && bodies[1]["max_tokens"] as? Int == 4096,
                    "Work done for a document sends no output limit unless the person set one, and then sends theirs")
    }

    private static func documentUnusableAnswer() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter) { job in
            if job.phase == "outline" { return sectionOutline() }
            if job.phase == "draft-0" { return try await TaskReplyCauseWire.complete("empty", job: job) }
            return .text("{\"text\":\"Draft for \(job.phase).\"}")
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Bench plan", brief: "Workshop notes for the bench", inputs: ["Bench along the wall"])
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .needsDecision }, "An empty answer pauses after two more tries")
        let prompt = try repository.taskProjection(id: reference.id)?.snapshot?.decision?.prompt
        let attempts = await counter.count("generate:draft-0")
        let expected: String = NativeTaskWorkerFailures.retryPrompt(NativeDocumentWorker.sectionMissingMessage("Layout"))
        try require(prompt == expected && attempts == 3, "An empty answer shares the asking-again tries and ends at the card naming the section: \(attempts)")
        await harness.stop()
    }

    private static func documentModelChanged() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter) { job in
            if job.phase == "outline" { return sectionOutline() }
            throw NativeTaskGenerationFailure(code: "profile_changed")
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Bench plan", brief: "Workshop notes for the bench", inputs: ["Bench along the wall"])
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .failed }, "A changed model ends the document")
        let snapshot = try repository.taskProjection(id: reference.id)!.snapshot!
        let card = try NativeTaskProjection.display(reference: try repository.taskReference(id: reference.id)!, snapshot: snapshot).card
        let attempts = await counter.count("generate:draft-0")
        try require(card.milestone == NativeTaskWorkerFailures.modelChangedMessage && !card.canRetry && snapshot.decision == nil
                    && snapshot.checkpoint.failureReason == "profile_changed" && attempts == 1,
                    "The ending says the model changed and offers no retry: \(String(describing: card.milestone))")
        await harness.stop()
    }
}
