import Foundation

enum NativeTaskBriefSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Assignment brief: " + message) }
    }

    static let typed = "Plan the seed swap for Saturday: list the tables, the sign-up sheet and the volunteers. Oh, and don't email the garden club about it."
    static let origin = NativeTaskBrief.Origin(conversationID: "chat-1", messageID: "message-1", mode: "manual", scheduleID: nil)

    static func brief(words: String? = typed, exclusions: [String]? = ["email the garden club"], checks: [String] = [],
                      services: [String]? = nil, format: String = "report", prior: String? = nil) -> NativeTaskBrief {
        NativeTaskBrief(outcome: "Plan the seed swap", words: words, exclusions: exclusions.map { NativeCarriedRefusals(items: $0) },
                        origin: origin, services: services, rules: ["rule-1"], checks: checks, format: format, prior: prior)
    }

    static func encoded(_ request: NativeResearchTaskRequest) throws -> Data {
        try NativeTaskCreateRequest(request: request, idempotencyKey: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!).encoded()
    }

    static func run() async throws {
        try roundTrip()
        try olderWork()
        try prompts()
        try await companionPrompt()
        try await forgedResources()
        try outcomes()
        try await outcomeReferences()
        try await MainActor.run { try delivery() }
        try fallback()
        try await storeBuilt()
    }

    @MainActor
    static func storeBuilt() async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: NativePreferenceStubTransport(classifierReply: "{}"),
                              repository: repository, artifactPersistenceEnabled: false)
        store.newConversation()
        guard let conversation = store.selectedID else { throw NativeTaskFixture.Failure.assertion("Assignment brief: a chat is open") }
        let saved = store.addRuleRecord(NativeRuleRecord(action: nil, effect: .forbid, statement: "Never email the garden club."))
        let origin = NativeTaskOrigin(conversationID: conversation, userMessageID: UUID(), assistantMessageID: UUID())
        let request = try NativeResearchTaskRequest(objective: "Plan the seed swap", deliverables: ["Tables"], workerType: "document")
        let ordinary = try await store.handOffBrief(origin: origin, said: typed, restrictions: nil)(request, [])
        try require(ordinary?.words == typed && ordinary?.origin.conversationID == conversation && ordinary?.origin.messageID == origin.userMessageID.uuidString
                    && ordinary?.format == "document" && ordinary?.rules == [saved?.id].compactMap { $0 } && ordinary?.valid == true,
                    "research or a document, from either chat, hands off the person's words, where it came from and the rules in force, all set by the app")
        let general = try NativeResearchTaskRequest(dot: NativeCompanionTaskPayload(assignment: "Plan the seed swap", mode: "manual", said: typed))
        let companion = try await store.handOffBrief(origin: origin, said: typed, restrictions: nil)(general, ["A table plan"])
        try require(companion?.words == nil && companion?.checks == ["A table plan"] && companion?.format == "report"
                    && companion?.askedWords(general.dot) == typed,
                    "companion work uses the same brief, with the words kept once in the saved request")
        let read = try JSONDecoder().decode(NativeTaskCreateRequest.self, from: try encoded(try NativeTaskTools.briefed(request, ordinary!)))
        try require(read.payload.brief?.askedWords(nil)?.hasSuffix("don't email the garden club about it.") == true,
                    "the last clause is still there after saving and reading back, as after a restart or a model change")
    }

    static func roundTrip() throws {
        for workerType in ["research", "document"] {
            let request = try NativeResearchTaskRequest(objective: "Plan the seed swap", deliverables: ["Tables", "Sign-up sheet"],
                                                        workerType: workerType, title: "Seed swap", brief: brief(format: workerType == "document" ? "document" : "report"))
            let body = try encoded(request)
            let decoded = try JSONDecoder().decode(NativeTaskCreateRequest.self, from: body)
            try require(decoded.payload.brief == request.brief && (try encoded(request)) == body,
                        "a \(workerType) brief saves and reads back exactly, byte for byte")
            try require(decoded.payload.brief?.required(decoded.payload.deliverables) == ["Tables", "Sign-up sheet"],
                        "the required result for \(workerType) work is the deliverables, kept once")
        }
        let dot = try NativeCompanionTaskPayload(assignment: "Plan the seed swap", mode: "manual", said: typed,
                                                 refusals: NativeCarriedRefusals(items: ["email the garden club"]))
        let companion = try NativeResearchTaskRequest(dot: dot, brief: brief(words: nil, exclusions: nil, checks: ["A table plan"]))
        let body = try encoded(companion)
        let object = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        let payload = object?["payload"] as? [String: Any]
        try require(Set(payload?.keys.map { $0 } ?? []).isSubset(of: NativeCompanionTaskPayload.payloadKeys), "a companion brief uses only allowed keys")
        let read = try JSONDecoder().decode(NativeTaskCreateRequest.self, from: body)
        try require(read.payload.brief?.askedWords(read.payload.dot) == typed && read.payload.brief?.ruledOut(read.payload.dot) == ["email the garden club"],
                    "a companion brief points at the saved words and exclusions instead of copying them")
        try require(read.payload.brief?.checks == ["A table plan"], "the required result the model proposed for companion work survives")
        let leftOut = try NativeCompanionTaskPayload(assignment: "Plan the seed swap", mode: "manual", said: "")
        let fromStore = brief(words: nil, exclusions: nil).section(leftOut, typed: typed)
        try require(fromStore.contains("don't email the garden club about it"),
                    "when the typed words were too long to save with the request, the instructions read the message kept in the conversation")
        let forged = #"{"version":2,"outcome":"x","origin":{"conversation_id":"c","mode":"manual"},"format":"report"}"#
        try require((try? JSONDecoder().decode(NativeTaskBrief.self, from: Data(forged.utf8))) == nil, "a brief from an unknown version is refused")
    }

    static func olderWork() throws {
        let old = try NativeResearchTaskRequest(objective: "Compare quiet reading spaces", deliverables: ["A short comparison"], title: "Quiet reading")
        let body = try encoded(old)
        try require(!String(decoding: body, as: UTF8.self).contains("\"brief\""), "work without a brief saves exactly as before")
        let read = try JSONDecoder().decode(NativeTaskCreateRequest.self, from: body)
        try require(read.payload.brief == nil && (try encoded(old)) == body, "older saved work reads back with no brief and no invented checks")
        let result = #"{"kind":"research_report","query":"q","report":"Done.","sources":[]}"#
        let decoded = try JSONDecoder().decode(NativeResearchTaskResult.self, from: Data(result.utf8))
        try require(decoded.outcome == nil, "an older result reads back without an invented outcome")
    }

    static func prompts() throws {
        let research = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(objective: "Plan the seed swap", deliverables: [], brief: brief()))
        let user = NativeResearchWorker.synthesisUser(research, checkpoint: NativeResearchCheckpoint(), notes: [], policy: NativeResourcePolicy(research.nativeBinding))
        try require(user.contains(NativeTaskBrief.wordsLead) && user.contains("don't email the garden club about it")
                    && user.contains(NativeTaskBrief.ruledOutLead) && user.contains("email the garden club"),
                    "the research report request carries the whole request, its last clause and what was ruled out")
        let document = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(objective: "Plan the seed swap", deliverables: ["Tables"],
                                                                                       workerType: "document", brief: brief(format: "document")))
        let system = NativeDocumentWorker.messages(payload: document, checkpoint: NativeDocumentCheckpoint(), identity: NativeWorkerIdentity(assistantName: nil, ownerName: nil))
        let context = system.last?.content ?? ""
        try require(context.contains("\"asked\"") && context.contains("garden club about it") && context.contains("\"ruled_out\""),
                    "the document request carries the whole request and what was ruled out")
        try require(NativeDocumentWorker.materialSize(document) > NativeResourcePolicy.wireCost("Plan the seed swap") + NativeResourcePolicy.wireCost("Tables"),
                    "the person's words count toward the material that may need condensing")
        var condensed = NativeDocumentCheckpoint()
        condensed.condenseBrief = true
        condensed.condensed = ["Notes restating the brief and the request."]
        let shortened = NativeDocumentWorker.messages(payload: document, checkpoint: condensed, identity: NativeWorkerIdentity(assistantName: nil, ownerName: nil))
        try require(!(shortened.last?.content ?? "").contains("\"asked\"") && (shortened.last?.content ?? "").contains("person's own request are restated")
                    && (shortened.last?.content ?? "").contains("\"ruled_out\""),
                    "once condensed, the words travel in the inputs and are not sent twice, while what was ruled out stays word for word")
        let plain = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(objective: "Plan the seed swap", deliverables: [], workerType: "document"))
        let unchanged = NativeDocumentWorker.messages(payload: plain, checkpoint: NativeDocumentCheckpoint(), identity: NativeWorkerIdentity(assistantName: nil, ownerName: nil))
        try require(!(unchanged.last?.content ?? "").contains("\"asked\"") && !(unchanged.first?.content ?? "").contains("asked field"),
                    "without a brief the document request is unchanged")
    }

    static func created(_ harness: NativeCompanionHarness, _ request: NativeResearchTaskRequest) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try harness.store.create(workerType: "companion", payload: try NativeTaskStore.canonical(try encoder.encode(NativeResearchTaskPayload(request: request))),
                                        idempotencyKey: UUID().uuidString).id
    }

    static func companionPrompt() async throws {
        var harness = try NativeCompanionHarness(rules: [:]) { _ in NativeCompanionScriptedModel.text("Done.\n\nNothing else.") }
        let dot = try NativeCompanionTaskPayload(assignment: "Plan the seed swap", mode: "manual", said: typed,
                                                 refusals: NativeCarriedRefusals(items: ["email the garden club"]))
        _ = try created(harness, try NativeResearchTaskRequest(dot: dot, brief: brief(words: nil, exclusions: nil, checks: ["A table plan"])))
        _ = try await harness.runUntilSettled()
        let systems = harness.model.allRequests.compactMap { $0.first { $0.role == "system" }?.content }
        try require(!systems.isEmpty && systems.allSatisfy { $0.contains("don't email the garden club about it") && $0.contains("- \"email the garden club\"")
                    && $0.contains(NativeTaskBrief.checksLead) },
                    "companion work keeps the whole request, its exclusions and the required result in the instructions it can't lose")
        var plainHarness = try NativeCompanionHarness(rules: [:]) { _ in NativeCompanionScriptedModel.text("Done.\n\nNothing else.") }
        _ = try plainHarness.create("Plan the seed swap", said: typed)
        _ = try await plainHarness.runUntilSettled()
        try require(plainHarness.model.allRequests.compactMap { $0.first { $0.role == "system" }?.content }.allSatisfy { !$0.contains(NativeTaskBrief.wordsLead) },
                    "companion work saved without a brief reads as before")
    }

    static func forgedResources() async throws {
        let harness = try NativeCompanionHarness(rules: [:]) { _ in .text("Done.") }
        let forged = brief(services: ["shell_everything", "garden_status"])
        let dot = try NativeCompanionTaskPayload(assignment: "Plan the seed swap", mode: "manual", connectedToolIDs: ["garden"])
        let id = try created(harness, try NativeResearchTaskRequest(dot: dot, brief: forged))
        let record = try harness.store.get(id)
        let context = await harness.environment.context("manual", ["garden"])
        guard let context else { throw NativeTaskFixture.Failure.assertion("The companion context is ready") }
        let run = NativeCompanionRun(task: record, dot: dot, context: context, environment: harness.environment, model: { _, _, _, _, _, _ in .text("Done.") })
        let plainRecord = try harness.store.get(try created(harness, try NativeResearchTaskRequest(dot: dot)))
        let plain = NativeCompanionRun(task: plainRecord, dot: dot, context: context, environment: harness.environment, model: { _, _, _, _, _, _ in .text("Done.") })
        try require(run.offered == plain.offered && !run.offered.contains { $0.name == "shell_everything" },
                    "a service named in a saved brief grants nothing beyond what is allowed now")
        let schedule = NativeTaskBrief(outcome: "x", words: nil, exclusions: nil,
                                       origin: .init(conversationID: "c", messageID: nil, mode: "free", scheduleID: nil), format: "report")
        try require(!schedule.valid, "a brief can't claim a mode the app doesn't have")
    }

    static func outcomeStatus(_ result: NativeTaskStepResult) throws -> String? {
        guard let data = result.result, let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let outcome = object["outcome"] as? [String: Any] else { return nil }
        return outcome["status"] as? String
    }

    static func outcomes() throws {
        let reference = NativeCompanionWorker.OutcomeReference(task: "work-1", receipts: ["digest-1"], checks: ["A table plan"])
        var checkpoint = NativeCompanionCheckpoint()
        checkpoint.dsh = true
        checkpoint.effects = [NativeCompanionEffectNote(title: "Book the hall", outcome: "done")]
        let finished = try NativeCompanionWorker.report(checkpoint, assignment: "Plan the seed swap", text: "All planned.", reference: reference)
        try require(try outcomeStatus(finished) == "finished", "work that did everything is finished")
        var partly = checkpoint
        partly.effects.append(NativeCompanionEffectNote(title: "Print the sheet", outcome: "not done"))
        try require(try outcomeStatus(try NativeCompanionWorker.report(partly, assignment: "Plan the seed swap", text: "Most of it.", reference: reference)) == "partial",
                    "work with an action left undone is partly finished, not finished")
        let stop = NativeTaskStop(reason: NativeTaskStop.left, step: "Email the club")
        try require(try outcomeStatus(try NativeCompanionWorker.report(checkpoint, assignment: "Plan the seed swap", text: "Left to you.", stop: stop,
                                                                       reference: reference)) == "partial",
                    "work that handed a step back is partly finished")
        var long = NativeCompanionCheckpoint()
        long.dsh = true
        long.note("Update item 1", "declined")
        for index in 2...65 { long.note("Update item \(index)", "done") }
        try require(long.effects.allSatisfy { $0.outcome == "done" } && long.leftUndone == true,
                    "an early declined step has rotated out of the short history, but the run remembers something was left undone")
        try require(try outcomeStatus(try NativeCompanionWorker.report(long, assignment: "Update every item", text: "Updated them.", reference: reference)) == "partial",
                    "work that left something undone early in a long run is still partly finished, not finished")
        var early = checkpoint
        early.dsh = nil
        early.finishing = true
        try require(try outcomeStatus(try NativeCompanionWorker.report(early, assignment: "Plan the seed swap", text: "I ran out of room.", reference: reference)) == "partial",
                    "older work that stopped early because it ran out of room is partly finished")
        try require(try outcomeStatus(try NativeDSHWorker.unfinished(finished)) == "partial", "work that ran out of room is partly finished")
        try require(try outcomeStatus(try NativeCompanionPromise.undone(finished)) == "failed", "work that only promised is failed")
        let shapes: [(NativeTaskState, NativeTaskOutcome.Status)] = [(.needsDecision, .waiting), (.blocked, .waiting), (.canceled, .canceled),
                                                                    (.failed, .failed), (.running, .waiting)]
        for (state, expected) in shapes {
            try require(NativeTaskOutcome.shown(try snapshot(state: state, result: nil)) == expected, "\(state) work reads as \(expected)")
        }
        let claimed = ["kind": "companion_report", "query": "q", "report": "Done.", "sources": [],
                       "outcome": NativeTaskOutcome(status: .finished, summary: "Done.", task: "w").object] as [String: Any]
        let partial = ["kind": "companion_report", "query": "Plan the seed swap", "report": "Most of it.", "sources": [],
                       "outcome": NativeTaskOutcome(status: .partial, summary: "Most of it.", task: "w").object] as [String: Any]
        try require(ChatStore.companionTalkPhase(.completed, snapshot: try snapshot(state: .completed, result: partial)) == .partlyFinished
                    && ChatStore.companionTalkPhase(.completed, snapshot: try snapshot(state: .completed, result: claimed)) == .finished,
                    "asking what finished says partly finished for work that left something undone")
        try require(NativeTaskOutcome.shown(try snapshot(state: .canceled, result: claimed)) == .canceled
                    && NativeTaskOutcome.shown(try snapshot(state: .needsDecision, result: claimed)) == .waiting,
                    "a saved finished outcome can't make stopped or waiting work read as finished")
    }

    static func snapshot(state: NativeTaskState, result: [String: Any]?) throws -> NativeTaskSnapshot {
        let request = try NativeResearchTaskRequest(dot: NativeCompanionTaskPayload(assignment: "Plan the seed swap", mode: "manual"))
        let payload = try JSONSerialization.jsonObject(with: nativeTaskEncoded(NativeResearchTaskPayload(request: request)))
        var object: [String: Any] = ["id": "w", "worker_type": "companion", "payload": payload, "state": state.rawValue, "checkpoint": [:],
                                     "cancel_requested": false, "generation": 1, "updated_at": 1.0]
        object["result"] = result
        return try JSONDecoder().decode(NativeTaskSnapshot.self, from: NativeTaskClient.canonical(object))
    }

    static func outcomeReferences() async throws {
        var harness = try NativeCompanionHarness(rules: [.networkSends: .act], script: NativeDSHSelftest.garden)
        let dot = try NativeCompanionTaskPayload(assignment: "Check the garden and water the north bed", mode: "manual", said: "Check the garden and water the north bed")
        let id = try created(harness, try NativeResearchTaskRequest(dot: dot, brief: brief(words: nil, exclusions: nil, checks: ["The bed is watered"])))
        _ = try await harness.runUntilSettled()
        let record = try harness.store.get(id)
        try require(record.state == .completed, "the run finishes: \(record.state)")
        guard let data = record.result, let result = try? JSONDecoder().decode(NativeResearchTaskResult.self, from: data), let outcome = result.outcome else {
            throw NativeTaskFixture.Failure.assertion("Assignment brief: the finished result has an outcome")
        }
        let receipts = try harness.environment.ledger.records(taskID: id).filter { $0.state == .completed }.map(\.digest)
        try require(!receipts.isEmpty, "the run left a receipt for the change it made")
        try require(outcome.task == id && outcome.receipts == receipts && outcome.sources == result.sources.count
                    && outcome.checks == [NativeTaskOutcome.Check(text: "The bed is watered", verified: false)],
                    "the outcome points at the full result, the actual receipts and the required result, which stays unverified")
        try require(!outcome.summary.isEmpty && outcome.summary.count <= NativeTaskOutcome.summaryCharacters, "the outcome summary is short")
    }

    @MainActor
    static func delivery() throws {
        let repository = try LocalChatRepository(inMemory: true)
        let work = try NativeTaskDeliverySelftest.work(repository, workerType: "companion")
        let partial = try NativeTaskDeliverySelftest.snapshot(work.reference, remote: work.remote, state: "completed", result: [
            "kind": "companion_report", "query": "Compare quiet reading spaces", "title": "Compare quiet reading spaces",
            "report": "Most of it is done.", "summary": "Most of it.", "sources": [],
            "outcome": NativeTaskOutcome(status: .partial, summary: "Most of it.", task: work.remote).object])
        let message = NativeTaskDelivery.resultMessage(reference: work.reference, snapshot: partial, scheduled: false)
        try require(message?.delivery?.finished == false, "a partly finished result is not delivered as finished")
        let whole = try NativeTaskDeliverySelftest.companionResult(work, report: "All done.", keep: false)
        try require(NativeTaskDelivery.resultMessage(reference: work.reference, snapshot: whole, scheduled: false)?.delivery?.finished == true,
                    "a finished result is still delivered as finished")
        _ = try NativeTaskDeliverySelftest.save(repository, work, whole)
        let first = try repository.deliverTaskMessages(id: work.reference.id)
        let again = try repository.deliverTaskMessages(id: work.reference.id)
        let shown = try NativeTaskDeliverySelftest.delivered(repository, work.reference.origin.conversationID)
        try require(shown.filter { $0.delivery?.kind == NativeDeliveredMessage.result }.count == 1 && again.isEmpty && !first.isEmpty,
                    "replaying a result delivers it once to the conversation it came from")
    }

    static func fallback() throws {
        let huge = String(repeating: "Please keep every detail. ", count: 12_000)
        let request = try NativeResearchTaskRequest(objective: "Plan the seed swap", deliverables: [])
        var refused = ""
        do { _ = try NativeTaskTools.briefed(request, brief(words: huge)) } catch let refusal as NativeTaskTools.NotStarted { refused = refusal.message }
        try require(refused == NativeTaskTools.tooLongToCarry, "a request too long to carry whole is refused plainly instead of losing part of it")
        let fits = try NativeTaskTools.briefed(request, brief())
        try require(fits.brief?.words == typed, "words that fit are kept whole")
    }
}
