import Foundation
import GRDB

final class NativeDSHStartCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    var value: Data? { lock.withLock { data } }
    func set(_ next: Data) { lock.withLock { data = next } }
}

@MainActor
enum NativeDSHSelftest {
    static func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !value() { throw NativeTaskFixture.Failure.assertion(message) }
    }

    static func step(_ harness: NativeCompanionHarness, commit: Bool = true,
                     driver: @escaping NativeDSHWorker.Driver = NativeDSHWorker.drive) async throws -> NativeTaskRecord {
        guard let task = try harness.store.claim(workerTypes: ["companion"]) else { throw NativeTaskFixture.Failure.assertion("A step is queued") }
        let model = harness.model
        let result = try await NativeDSHWorker.step(task, environment: harness.environment, driver: driver) { phase, attempt, ordinal, messages, tools, _ in
            try model.complete(phase, attempt + "-\(ordinal)", messages, tools)
        }
        return commit ? try harness.store.commitStep(task.id, generation: task.generation, step: result) : task
    }

    static func queue(_ harness: NativeCompanionHarness, contextTokens: Int?, outputTokens: Int?) throws {
        let dot = try NativeCompanionTaskPayload(assignment: "Check the garden", mode: "manual")
        let binding = NativeTaskAdmissionBinding(id: "reserve", admissionBase: URL(string: "https://provider.test/v1")!, enrollmentDigest: "digest",
                                                 outputTokens: outputTokens, contextTokens: contextTokens)
        let payload = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(dot: dot), nativeBinding: binding)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        _ = try harness.store.create(workerType: "companion", payload: try NativeTaskStore.canonical(try encoder.encode(payload)),
                                     idempotencyKey: UUID().uuidString)
    }

    static func startMessage(contextTokens: Int?, outputTokens: Int?) async throws -> [String: Any] {
        let harness = try NativeCompanionHarness(rules: [:]) { _ in .text("unused") }
        try queue(harness, contextTokens: contextTokens, outputTokens: outputTokens)
        let seen = NativeDSHStartCapture()
        _ = try await step(harness, driver: { data, _ in
            seen.set(data)
            throw NativeDSHFailure(code: "unavailable")
        })
        guard let data = seen.value, let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NativeTaskFixture.Failure.assertion("The runtime receives a start message")
        }
        return object
    }

    static func shown(_ harness: NativeCompanionHarness, _ record: NativeTaskRecord,
                      assignment: String = "Water the north bed") throws -> (card: NativeTaskCardPresentation, snapshot: NativeTaskSnapshot, reference: NativeTaskReference) {
        let request = try NativeResearchTaskRequest(dot: NativeCompanionTaskPayload(assignment: assignment, mode: "manual"))
        var reference = try harness.repository.prepareTaskReference(origin: NativeTaskFixture.origin(harness.repository),
            engine: NativeTaskLocalEngine.identity, request: request, profile: nil)
        reference.remoteTaskID = record.id
        let snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: record.snapshotJSON())
        return (try NativeTaskProjection.display(reference: reference, snapshot: snapshot).card, snapshot, reference)
    }

    static func settle(_ harness: NativeCompanionHarness) async throws -> NativeTaskRecord {
        for _ in 0..<20 {
            let record = try await step(harness)
            if record.state != .queued { return record }
        }
        throw NativeTaskFixture.Failure.assertion("The scripted work finishes")
    }

    nonisolated static func garden(_ messages: [NativeTaskGenerationMessage]) -> NativeTaskGenerationCompletion {
        let replies = messages.filter { $0.role == "tool" }
        if replies.isEmpty { return NativeCompanionScriptedModel.call("garden_status", "{}", id: "lookup") }
        if !replies.contains(where: { $0.toolCallID == "water" }) {
            return NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"north\"}", id: "water")
        }
        return .text("The lookup and requested decision are recorded.")
    }

    static func run() async throws {
        try NativeCompanionReachSelftest.run()
        try await CompanionDelegationSelftest.run()
        try NativeDSHRuntimePathsSelftest.run()
        try require(NativeDSHWorker.defaultOutputTokens(contextTokens: 32768) == 16384, "Small contexts retain input capacity")
        try require(NativeDSHWorker.defaultOutputTokens(contextTokens: 262144) == 65536, "Large contexts retain the full output allowance")
        try require(NativeDSHWorker.generationAttempt(String(repeating: "a", count: 70), nonce: NativeCompanionCheckpoint.freshAttempt()).count == 32, "Renewed authorization requests fit the generation key contract")
        let messages = [NativeTaskGenerationMessage(role: "user", content: "Check the saved allowance")]
        let job = NativeTaskGenerationJob(id: UUID().uuidString, taskID: UUID().uuidString, bindingID: "wire",
            enrollmentDigest: String(repeating: "a", count: 64), admissionBase: URL(string: "https://live.reasoning.test/v1")!,
            phase: "work-0", attempt: "initial", messages: messages, messagesDigest: NativeTaskGenerationJob.digest(messages), deadlineSeconds: 20, generation: 1)
        for context in [32768, 262144] {
            for saved in [nil, 4096] as [Int?] {
                let binding = NativeTaskProfileBinding(id: "wire", profileID: "wire", provider: try NativeTaskEngineIdentity(URL(string: "https://live.reasoning.test/v1")!),
                    savedModel: "wire-model", executionModel: "wire-model", limits: try NativeTaskGenerationLimits(), outputLimit: saved, contextTokens: context)
                var options = NativeChatRequestOptions.none
                options.topLevel.append(.init(key: "reasoning_effort", value: .string("xhigh"), source: .saved))
                if let saved { options.topLevel.append(.init(key: "max_tokens", value: .number(Double(saved)), source: .saved)) }
                let config = NativeChatConfig(baseURL: binding.provider.base, apiKey: nil, model: binding.executionModel, chatTemplateKwargs: nil, options: options)
                TaskReasoningWire.reset(cutFirst: false)
                _ = try await NativeTaskProvider.completion(config: config, binding: binding, job: job, protocolClasses: [TaskReasoningWire.self], diagnostics: { _ in })
                let body = try JSONSerialization.jsonObject(with: TaskReasoningWire.seen[0]) as! [String: Any]
                try require(body["reasoning_effort"] as? String == "xhigh" && body["thinking_budget"] == nil,
                    "The provider receives the saved effort without a separate thinking cap")
                if let saved {
                    try require(body["max_tokens"] as? Int == saved, "A saved output limit is sent exactly as saved")
                } else {
                    try require(body["max_tokens"] == nil && body["max_completion_tokens"] == nil, "Work sends no output limit when none is saved")
                }
                let started = try await startMessage(contextTokens: context, outputTokens: saved)
                try require(started["contextTokens"] as? Int == context
                    && started["outputTokens"] as? Int == saved ?? NativeDSHWorker.defaultOutputTokens(contextTokens: context)
                    && (started["outputTokens"] as? Int ?? 0) > 0,
                    "The runtime starts with the saved limit or the planning reserve for the same window")
            }
        }
        let unsized = try await startMessage(contextTokens: nil, outputTokens: nil)
        try require(unsized["contextTokens"] as? Int == 131072 && unsized["outputTokens"] as? Int == 65536, "Work without a reported window keeps its planning reserve")
        let denied = try NativeCompanionHarness(rules: [.networkSends: .ask], script: garden)
        _ = try denied.create()
        let waiting = try await settle(denied)
        try require(waiting.state == .needsDecision, "An injected tool result cannot authorize a write")
        try require(denied.service.count("garden_status") == 1 && denied.service.appliedCount == 0, "The read runs and the write waits")
        try denied.reply(waiting, "decline")
        let declined = try await settle(denied)
        try require(declined.state == .completed && denied.service.appliedCount == 0, "Declining stops work without executing the write")
        let checkpoint = try NativeDSHWorker.restored(declined.checkpoint)
        try require(checkpoint.dsh == true && checkpoint.dshRevision != nil, "The actual DSH session is retained")

        let approved = try NativeCompanionHarness(rules: [.networkSends: .ask], withReconcile: true, script: garden)
        _ = try approved.create()
        let question = try await settle(approved)
        try approved.reply(question, "approve", digest: try approved.decision(question)["digest"] as? String)
        _ = try await step(approved, commit: false)
        try require(approved.service.appliedCount == 1, "The approved action ran before the simulated process loss")
        _ = try approved.store.recover()
        let recovered = try await settle(approved)
        try require(NativeDSHWorker.restored(recovered.checkpoint).transcript.isEmpty, "The completed checkpoint does not duplicate the execution transcript")
        try require(recovered.state == .completed && approved.service.count("water_bed") == 1, "Recovery uses the persisted effect receipt without repeating the action")

        var paused = try NativeCompanionHarness(rules: [.networkSends: .act], withReconcile: true) { messages in
            if !messages.contains(where: { $0.role == "tool" }) {
                return NativeTaskGenerationCompletion(content: "", toolCalls: [
                    .init(id: "water", name: "water_bed", arguments: "{\"bed\":\"north\"}"),
                    .init(id: "read", name: "garden_status", arguments: "{}")], finishReason: "tool_calls")
            }
            return .text("The requested action and verification finished.")
        }
        let pausedID = try paused.create()
        let pausedService = paused.service
        let pausedStore = paused.store
        var pausedTools = NativeCompanionHarness.tools(pausedService, reconcile: true)
        pausedTools[0].execute = { _ in
            pausedService.bump("garden_status")
            if pausedService.count("garden_status") == 1 {
                _ = try pausedStore.pause(pausedID)
                throw CancellationError()
            }
            return .object(["verified": .bool(true)])
        }
        let toolsAfterPause = pausedTools
        paused.environment.context = { _ in
            NativeCompanionWorkerContext(assistantName: "Ada", threadID: "companion-thread-1", tools: toolsAfterPause)
        }
        _ = try await step(paused)
        let held = try await step(paused)
        try require(held.state == .paused && pausedService.appliedCount == 1, "Pause interrupts the batch after its confirmed write: \(held.state) held=\(held.pauseRequested) applied=\(pausedService.appliedCount) read=\(pausedService.count("garden_status"))")
        _ = try pausedStore.unpause(pausedID)
        let resumed = try await settle(paused)
        try require(resumed.state == .completed && pausedService.count("water_bed") == 1, "Pause recovery preserves the write receipt while renewing model requests")

        var watched = try NativeCompanionHarness(rules: [.networkSends: .act], script: garden)
        let seenTurns = NativeDSHOrdinal()
        watched.environment.modelObserved = { _, _ in _ = seenTurns.next() }
        let unwatched = try NativeCompanionHarness(rules: [.networkSends: .act], script: garden)
        _ = try watched.create()
        _ = try unwatched.create()
        let watchedEnd = try await settle(watched)
        let unwatchedEnd = try await settle(unwatched)
        var watchedCheckpoint = try NativeDSHWorker.restored(watchedEnd.checkpoint)
        var unwatchedCheckpoint = try NativeDSHWorker.restored(unwatchedEnd.checkpoint)
        watchedCheckpoint.dshRevision = nil
        unwatchedCheckpoint.dshRevision = nil
        try require(unwatched.environment.modelObserved == nil && watchedEnd.state == unwatchedEnd.state && watchedEnd.result == unwatchedEnd.result
            && watchedCheckpoint == unwatchedCheckpoint && watched.service.appliedCount == unwatched.service.appliedCount
            && watched.model.callCount == unwatched.model.callCount && seenTurns.next() > watched.model.callCount,
            "Work runs the same with and without a model turn observer, and the observer sees every turn")

        let malformed = try NativeCompanionHarness(rules: [:]) { messages in
            if NativeCompanionScriptedModel.toolResults(messages).isEmpty {
                return NativeCompanionScriptedModel.call("garden_status", "{broken", id: "broken")
            }
            return .text("The invalid arguments were rejected.")
        }
        _ = try malformed.create()
        let fixed = try await settle(malformed)
        try require(fixed.state == .completed && malformed.service.count("garden_status") == 0, "Malformed arguments receive corrective tool feedback without execution")

        let unavailable = try NativeCompanionHarness(rules: [:]) { _ in .text("unused") }
        _ = try unavailable.create()
        let failed = try await step(unavailable, driver: { _, _ in throw NativeDSHFailure(code: "unavailable") })
        try require(failed.state == .failed, "A missing runtime does not silently use the previous backend")
        let missingRequest = try NativeResearchTaskRequest(dot: NativeCompanionTaskPayload(assignment: "Water the north bed", mode: "manual"))
        var missingReference = try unavailable.repository.prepareTaskReference(origin: NativeTaskFixture.origin(unavailable.repository),
            engine: NativeTaskLocalEngine.identity, request: missingRequest, profile: nil)
        missingReference.remoteTaskID = failed.id
        let missingSnapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: failed.snapshotJSON())
        let missingCard = try NativeTaskProjection.display(reference: missingReference, snapshot: missingSnapshot).card
        try require(missingCard.milestone == NativeDSHWorker.unavailableMessage, "Missing or damaged files show the recovery action in the conversation")

        let corrected = try NativeCompanionHarness(rules: [:]) { messages in
            switch NativeCompanionScriptedModel.toolResults(messages).count {
            case 0: return NativeCompanionScriptedModel.call("garden_status", "{broken", id: "broken")
            case 1: return NativeCompanionScriptedModel.call("garden_status", "{}", id: "mended")
            default: return .text("The beds were checked once.")
            }
        }
        _ = try corrected.create()
        let mended = try await settle(corrected)
        try require(mended.state == .completed && corrected.service.count("garden_status") == 1, "A corrected call runs exactly once after its malformed attempt is refused")

        let exhausted = try NativeCompanionHarness(rules: [:]) { messages in
            let refused = NativeCompanionScriptedModel.toolResults(messages).count
            if refused <= NativeToolRepairs.maximumRepairs {
                return NativeCompanionScriptedModel.call("garden_status", "{broken", id: "broken-\(refused)")
            }
            return .text("I could not check the beds.")
        }
        _ = try exhausted.create()
        let unfinished = try await settle(exhausted)
        let unfinishedShown = try shown(exhausted, unfinished)
        let unfinishedReport = unfinishedShown.snapshot.result?.report ?? ""
        try require(unfinished.state == .failed && exhausted.service.count("garden_status") == 0, "Work that runs out of repairs ends as not finished without running the call")
        try require(unfinishedReport.hasPrefix("I could not check the beds.") && unfinishedReport.contains("Not run: ") && !unfinishedReport.contains(NativeToolRepair.notCorrected),
                    "The closing report keeps what the model said and names what never ran, with no reason or advice")
        try require(unfinishedShown.card.status == .failed && unfinishedShown.card.milestone == NativeTaskProjection.couldNotFinish
                    && unfinishedShown.card.answer == nil
                    && unfinishedShown.snapshot.checkpoint.effects.contains { $0.reason == NativeToolRepair.notCorrected },
                    "The card says only that the work couldn't finish, while the reason stays on the saved step")

        let batched = try NativeCompanionHarness(rules: [.networkSends: .ask]) { messages in
            let answered = NativeCompanionScriptedModel.toolResults(messages).count
            if answered < NativeToolRepairs.maximumRepairs {
                return NativeCompanionScriptedModel.call("garden_status", "{broken", id: "early-\(answered)")
            }
            if answered == NativeToolRepairs.maximumRepairs {
                return NativeTaskGenerationCompletion(content: "", toolCalls: [
                    NativeTaskGenerationToolCall(id: "last-broken", name: "garden_status", arguments: "{broken"),
                    NativeTaskGenerationToolCall(id: "late-water", name: "water_bed", arguments: "{\"bed\":\"north\"}"),
                ], finishReason: "tool_calls")
            }
            return .text("Nothing was watered.")
        }
        _ = try batched.create()
        let batchedRecord = try await settle(batched)
        let batchedShown = try shown(batched, batchedRecord)
        try require(batchedRecord.state == .failed && batched.service.appliedCount == 0 && batched.service.count("water_bed") == 0
                    && batchedShown.card.milestone == NativeTaskProjection.couldNotFinish
                    && (batchedShown.snapshot.result?.report ?? "").hasPrefix("Nothing was watered."),
                    "A write sent beside the call that ran out of repairs is not asked about or run, and the work ends not finished")

        let approvalHeld = try NativeCompanionHarness(rules: [.networkSends: .ask]) { messages in
            NativeCompanionScriptedModel.toolResults(messages).isEmpty
                ? NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"north\"}", id: "held-water")
                : .text("Nothing was watered.")
        }
        _ = try approvalHeld.create()
        let heldApproval = try await settle(approvalHeld)
        try require(heldApproval.state == .needsDecision, "The write waits for an answer before the saved work is marked as closing")
        var closingCheckpoint = try NativeTaskStore.object(heldApproval.checkpoint)
        closingCheckpoint["finishing"] = true
        let closingData = try NativeTaskStore.canonical(closingCheckpoint)
        try await approvalHeld.repository.database.write { db in
            try db.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ? WHERE id = ?",
                           arguments: [String(decoding: closingData, as: UTF8.self), heldApproval.id])
        }
        try approvalHeld.reply(heldApproval, "approve", digest: try approvalHeld.decision(heldApproval)["digest"] as? String)
        let closedOut = try await settle(approvalHeld)
        try require(closedOut.state == .failed && approvalHeld.service.appliedCount == 0 && approvalHeld.service.count("water_bed") == 0,
                    "An approval answered after the work started closing runs nothing, and the work ends not finished")

        var picky = try NativeCompanionHarness(rules: [.networkSends: .ask]) { messages in
            let answered = NativeCompanionScriptedModel.toolResults(messages).count
            if answered <= NativeToolRepairs.maximumRepairs {
                return NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"bed-\(answered)\"}", id: "picky-\(answered)")
            }
            return .text("No bed could be watered.")
        }
        let pickyBase = picky
        var pickyTools = NativeCompanionHarness.tools(pickyBase.service, reconcile: false)
        for index in pickyTools.indices where pickyTools[index].name == "water_bed" {
            pickyTools[index].executeWithKey = { _, _ in
                pickyBase.service.bump("water_bed")
                throw NativeToolError.invalidArguments("That bed can't be watered")
            }
        }
        let offeredPicky = pickyTools
        picky.environment = NativeCompanionWorkerEnvironment(
            context: { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: pickyBase.thread.current, tools: offeredPicky) },
            authority: { conversation, request in
                NativeCompanionWorkerAuthority(resolver: pickyBase.rules.resolver(for: conversation, requestText: request), grantsRevision: pickyBase.grants.revision)
            },
            ledger: pickyBase.ledger, tasks: pickyBase.store, now: { pickyBase.clock.now }, pause: { _ in }, defaultToolSeconds: 2)
        _ = try picky.create()
        var pickyRecord = try await settle(picky)
        for attempt in 0...NativeToolRepairs.maximumRepairs {
            try require(pickyRecord.state == .needsDecision, "Each write asks before it runs")
            try picky.reply(pickyRecord, "approve", digest: try picky.decision(pickyRecord)["digest"] as? String)
            if attempt == NativeToolRepairs.maximumRepairs {
                let saved = try await step(picky)
                let savedCheckpoint = try NativeDSHWorker.restored(saved.checkpoint)
                try require(saved.state == .queued && savedCheckpoint.finishing == true && savedCheckpoint.stoppedOnRepairs,
                            "Running out of repairs is saved before the closing request starts, so an interruption can't lose it")
            }
            pickyRecord = try await settle(picky)
        }
        let pickyShown = try shown(picky, pickyRecord)
        try require(pickyRecord.state == .failed && picky.service.count("water_bed") == NativeToolRepairs.maximumRepairs + 1
                    && picky.service.appliedCount == 0 && pickyShown.card.milestone == NativeTaskProjection.couldNotFinish
                    && (pickyShown.snapshot.result?.report ?? "").hasPrefix("No bed could be watered."),
                    "Repairs that run out while an approved step is refused still end the work as not finished")

        let stubborn = try NativeCompanionHarness(rules: [:]) { messages in
            NativeCompanionScriptedModel.call("garden_status", "{broken", id: "broken-\(NativeCompanionScriptedModel.toolResults(messages).count)-\(messages.count)")
        }
        _ = try stubborn.create()
        let fallback = try await settle(stubborn)
        let fallbackShown = try shown(stubborn, fallback)
        let fallbackReport = fallbackShown.snapshot.result?.report ?? ""
        try require(fallback.state == .failed && stubborn.service.count("garden_status") == 0
                    && fallbackReport == "" && fallbackShown.card.milestone == NativeTaskProjection.couldNotFinish,
                    "A closing turn that asks for tools again ends unfinished with no words made up for it")
        let fallbackMessage = NativeTaskDelivery.resultMessage(reference: fallbackShown.reference, snapshot: fallbackShown.snapshot, scheduled: false)
        try require(fallbackMessage?.text == "" && fallbackMessage?.delivery?.unseen == NativeTaskProjection.couldNotFinish,
                    "Its delivered message is hidden and only tells the model the work couldn't finish")

        var lines: [String] = []
        for (code, message) in [("response_cut_short", NativeDSHWorker.cutShortMessage), ("response_empty", NativeDSHWorker.emptyMessage),
                                ("report_limit", NativeDSHWorker.reportLimitMessage), ("protocol", NativeDSHWorker.stoppedMessage)] {
            let harness = try NativeCompanionHarness(rules: [:]) { _ in .text("unused") }
            _ = try harness.create()
            let record = try await step(harness, driver: { _, _ in throw NativeDSHFailure(code: code) })
            let line = try shown(harness, record).card.milestone
            try require(record.state == .failed && line == message, "A \(code) failure shows its own line")
            lines.append(line)
        }
        try require(Set(lines + [NativeDSHWorker.unavailableMessage, NativeDSHWorker.outputLimitMessage]).count == 6, "Each failure has a different line")

        let cut = try NativeCompanionHarness(rules: [:]) { _ in
            NativeTaskGenerationCompletion(content: "The beds were", toolCalls: [], finishReason: "length")
        }
        _ = try cut.create()
        let cutRecord = try await settle(cut)
        try require(cutRecord.state == .failed && (try shown(cut, cutRecord).card.milestone) == NativeDSHWorker.cutShortMessage, "A reply cut short by the model says so")

        let empty = try NativeCompanionHarness(rules: [:]) { _ in .text("  ") }
        _ = try empty.create()
        let emptyRecord = try await settle(empty)
        try require(emptyRecord.state == .failed && (try shown(empty, emptyRecord).card.milestone) == NativeDSHWorker.emptyMessage, "An empty reply says so")

        let offeredJob = NativeTaskGenerationJob(id: UUID().uuidString, taskID: UUID().uuidString, bindingID: "wire",
            enrollmentDigest: String(repeating: "a", count: 64), admissionBase: URL(string: "https://live.reasoning.test/v1")!,
            phase: "work-0", attempt: "initial", messages: messages, messagesDigest: NativeTaskGenerationJob.digest(messages), deadlineSeconds: 20, generation: 1,
            tools: [NativeToolSchema(name: "garden_status", description: "Read the beds", parameters: .object(["type": .string("object")]))], toolChoice: "auto")
        var emptyCode: String?
        do { _ = try NativeTaskGenerationCompletion.text(" ").validated(for: offeredJob) }
        catch let failure as NativeTaskGenerationFailure { emptyCode = failure.code }
        try require(emptyCode == "response_empty"
                    && NativeTaskWorkerFailures.pauseMessage("response_empty") == NativeTaskWorkerFailures.stepEmptyMessage
                    && NativeTaskWorkerFailures.pauseMessage("response_cut_short") == NativeTaskWorkerFailures.stepCutShortMessage
                    && NativeTaskWorkerFailures.stepEmptyMessage != NativeTaskWorkerFailures.stepCutShortMessage,
                    "An empty reply with tools offered is reported as empty, and the retry question says so")

        let oversized = try NativeCompanionHarness(rules: [:]) { _ in .text("unused") }
        let started = NativeDSHStartCapture()
        try queue(oversized, contextTokens: 32768, outputTokens: 32768)
        let refusedStart = try await step(oversized, driver: { data, _ in
            started.set(data)
            throw NativeDSHFailure(code: "unavailable")
        })
        try require(refusedStart.state == .failed && started.value == nil
                    && (try shown(oversized, refusedStart, assignment: "Check the garden").card.milestone) == NativeDSHWorker.outputLimitMessage,
                    "A saved output limit as large as the model's window stops before the runtime starts and says where to change it")


        let falseFinal = try NativeCompanionHarness(rules: [:]) { _ in .text("unused") }
        _ = try falseFinal.create()
        let invalid = try await step(falseFinal, driver: { _, _ in
            Data("{\"type\":\"final\",\"snapshot\":{},\"content\":\"<tool_call>not executed</tool_call>\"}".utf8)
        })
        try require(invalid.state == .failed, "Unexecuted tool envelopes cannot become successful answers")

        try require(!NativeDSHWorker.containsUnexecutedCall("Example:\n```xml\n<tool_call>example</tool_call>\n```"), "Quoted syntax is ordinary explanatory text")

        let retry = try NativeCompanionHarness(rules: [:], script: NativeCompanionScriptedModel.looked("Recovered after retry."))
        _ = try retry.create()
        let first = try retry.store.claim(workerTypes: ["companion"])!
        let firstResult = try await NativeDSHWorker.step(first, environment: retry.environment) { _, _, _, _, _, _ in
            throw NativeTaskGenerationFailure(code: "provider_unavailable")
        }
        let retryRecord = try retry.store.commitStep(first.id, generation: first.generation, step: firstResult)
        let retryCheckpoint = try NativeDSHWorker.restored(retryRecord.checkpoint)
        try require(retryCheckpoint.dshAttempt != nil && retryCheckpoint.attempt == "initial", "Model retries renew their cache identity without changing effect keys")
        if retryRecord.state == .needsDecision { try retry.reply(retryRecord, "retry") }
        let retried = try await settle(retry)
        try require(retried.state == .completed, "The real DSH loop can recover after model failure")

        let fullText = String(repeating: "A complete paragraph with verified details.\n\n", count: 24000)
        let large = try NativeCompanionHarness(rules: [:], script: NativeCompanionScriptedModel.looked(fullText))
        _ = try large.create()
        let largeResult = try await settle(large)
        let report = try largeResult.result.map(NativeTaskStore.object)?["report"] as? String
        try require(report == fullText.trimmingCharacters(in: .whitespacesAndNewlines), "Long final answers survive the DSH loop, checkpoint and result storage without clipping")
        let wire = try largeResult.snapshotJSON()
        try NativeTaskJSON.validate(wire, maximumBytes: NativeTaskStore.maximumSnapshotBytes)
        let decoded = try JSONDecoder().decode(NativeTaskSnapshot.self, from: wire)
        try require(decoded.state == .completed, "Long results survive the app snapshot boundary")
        let request = try NativeResearchTaskRequest(dot: NativeCompanionTaskPayload(assignment: "Water the north bed", mode: "manual"))
        var reference = try large.repository.prepareTaskReference(origin: NativeTaskFixture.origin(large.repository),
            engine: NativeTaskLocalEngine.identity, request: request, profile: nil)
        reference.remoteTaskID = largeResult.id
        let shown = try NativeTaskProjection.display(reference: reference, snapshot: decoded)
        try require((shown.card.answer ?? shown.artifact?.report) == report, "The complete long answer reaches the conversation projection")


        let cancellation = Task {
            let paths = try NativeDSHRuntimePaths.resolve()
            let request = try nativeTaskEncoded(NativeDSHStart(snapshot: nil, toolResults: [], systemPrompt: "Test", prompt: "Wait", tools: [], contextTokens: 131072, outputTokens: 65536))
            return try await NativeDSHProcess().run(request, executable: paths.executable, script: paths.script) { _ in
                try await Task.sleep(for: .seconds(60))
                return Data()
            }
        }
        try await Task.sleep(for: .milliseconds(500))
        cancellation.cancel()
        do { _ = try await cancellation.value; throw NativeTaskFixture.Failure.assertion("Cancellation must stop the sidecar") }
        catch is CancellationError {}

        let silentDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: silentDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: silentDirectory) }
        let silentScript = silentDirectory.appendingPathComponent("silent.mjs")
        try Data("process.stdin.resume()\n".utf8).write(to: silentScript)
        let bundledPaths = try NativeDSHRuntimePaths.resolve()
        let silent = Task {
            try await NativeDSHProcess().run(Data("{}".utf8), executable: bundledPaths.executable, script: silentScript) { _ in Data() }
        }
        try await Task.sleep(for: .milliseconds(200))
        silent.cancel()
        do { _ = try await silent.value; throw NativeTaskFixture.Failure.assertion("A silent process must cancel") }
        catch is CancellationError {}

        let saved = NativeDSHStateStore(database: approved.repository.database)
        let done = try NativeDSHWorker.restored(recovered.checkpoint)
        let data = try saved.load(done.dshRevision!, taskID: recovered.id)
        try require(!data.isEmpty, "A restartable DSH snapshot is stored separately")
        do { _ = try saved.load(done.dshRevision!, taskID: declined.id); throw NativeTaskFixture.Failure.assertion("Snapshots are scoped to their owner") }
        catch NativeTaskStoreError.invalid {}
        try await handedOffRestrictions()
        print("DSH SELFTEST OK: real loop, host authority, decline, effect recovery, malformed calls, missing runtime, truthful finish, cancellation, snapshot isolation")
    }

    nonisolated static func handedOffDriver(_ log: NativeHandedOffDriverLog) -> NativeDSHWorker.Driver {
        { request, model in
            guard let start = try JSONSerialization.jsonObject(with: request) as? [String: Any] else { throw NativeDSHFailure(code: "protocol") }
            let results = start["toolResults"] as? [[String: Any]] ?? []
            log.record(results.compactMap { $0["content"] as? String })
            let turn = ((start["snapshot"] as? [String: Any])?["turn"] as? Int ?? 0) + 1
            let messages: [[String: Any]] = [["role": "system", "content": start["systemPrompt"] as? String ?? ""],
                                             ["role": "user", "content": start["prompt"] as? String ?? ""]] + results
            let ask: [String: Any] = ["id": "turn-\(turn)", "messages": messages, "tools": start["tools"] ?? [], "toolChoice": "auto"]
            let raw = try await model(try JSONSerialization.data(withJSONObject: ask))
            guard let reply = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else { throw NativeDSHFailure(code: "protocol") }
            let calls = reply["tool_calls"] as? [[String: Any]] ?? []
            let snapshot: [String: Any] = ["turn": turn]
            let boundary: [String: Any] = calls.isEmpty
                ? ["type": "final", "snapshot": snapshot, "content": reply["content"] as? String ?? ""]
                : ["type": "boundary", "snapshot": snapshot, "toolCalls": calls]
            return try JSONSerialization.data(withJSONObject: boundary)
        }
    }

    static func handedOffStep(_ environment: NativeCompanionWorkerEnvironment, _ model: NativeHandedOffModel, _ log: NativeHandedOffDriverLog,
                              commit: Bool = true) async throws -> (result: NativeTaskStepResult, record: NativeTaskRecord?) {
        guard let task = try environment.tasks.claim(workerTypes: ["companion"]) else { throw NativeTaskFixture.Failure.assertion("A step is queued") }
        let result = try await NativeDSHWorker.step(task, environment: environment, driver: handedOffDriver(log), model: model.model)
        return (result, commit ? try environment.tasks.commitStep(task.id, generation: task.generation, step: result) : nil)
    }

    static func handedOffSettle(_ environment: NativeCompanionWorkerEnvironment, _ model: NativeHandedOffModel, _ log: NativeHandedOffDriverLog,
                                declines: NativeChatRulesCounter? = nil) async throws -> NativeTaskRecord {
        for _ in 0..<24 {
            guard let record = try await handedOffStep(environment, model, log).record else { continue }
            if record.state == .needsDecision, let declines, let decision = record.decisionID() {
                declines.hit()
                _ = try environment.tasks.respond(record.id, decisionID: decision, replyKey: UUID().uuidString,
                                                  reply: try NativeTaskStore.canonical(["action": "decline"]))
                continue
            }
            if record.state != .queued { return record }
        }
        throw NativeTaskFixture.Failure.assertion("The DSH work settles")
    }

    static func handedOffRestrictions() async throws {
        try await handedOffBoundaries()
        try await handedOffSpent()
        try await handedOffBusy()
        try await handedOffChangedArgument()
        try await handedOffUnread()
        try await handedOffTooLong()
        try await handedOffWholeMessage()
        try await handedOffHugeMessage()
        try await handedOffLegacyPayload()
        try await handedOffNothingToRead()
        try await handedOffTypedLookedUp()
        try await handedOffOverRequestLimit()
        try await handedOffHeldKeepsList()
        try await handedOffShortReport()
        try await handedOffApprovedCard()
        try await handedOffServiceSetting()
        try await handedOffServiceCondition()
        print("  DSH handed-off restrictions OK (ruled out across boundaries, compaction and restart, one spend across restart and a duplicate batch, a changed send asks, unread list retried and saved, too large for the model to read, long messages read whole, list kept when set aside mid-step, a short answer keeps the whole not run line, an unsure change runs once after approval, always allow everywhere sets the service's setting and a failed write keeps the card, always allow when saves one rule for the ticked details)")
    }

    static func handedOffServiceSetting() async throws {
        let (manager, connection, server) = try await NativeMCPChangesSelftest.connected([NativeMCPChangesSelftest.tool("post_update")], reads: [], acts: ["post_update"])
        let id = server.toolID("post_update")
        let offered = manager.authority.offeredName(id, scope: IntegrationsText.ownWorkScope)
        let turns = NativeChatRulesCounter()
        let rig = try NativeHandedOffFixture.rig(rules: [.serviceChanges: .ask], script: { _ in
            turns.hit()
            return turns.count == 1 ? NativeCompanionScriptedModel.call(offered, "{\"title\":\"Fix the gate\"}", id: "post-1") : .text("Posted the update.")
        })
        let tools = manager.authority.definitions(scope: IntegrationsText.ownWorkScope)
        let thread = rig.harness.thread
        let written = ServiceSettingsWritten()
        let saved = ServiceAllowSaved()
        var environment = rig.harness.environment
        environment.context = { _ in NativeCompanionWorkerContext(assistantName: nil, threadID: thread.current, tools: tools) }
        environment.writeSetting = { written.write($0) }
        environment.saveRules = { saved.add($0); return true }
        _ = try NativeHandedOffFixture.create(rig, said: "Post the update", refusals: nil)
        let log = NativeHandedOffDriverLog()
        let waiting = try await handedOffSettle(environment, rig.model, log)
        let decision = try rig.harness.decision(waiting)
        try require(waiting.state == .needsDecision && (decision["choices"] as? [String])?.contains(NativeCardChoices.serviceAlways) == true,
                    "Through DSH a service change waits on its card with the standing allow")
        let shown = try JSONDecoder().decode(NativeServiceTool.self, from: try JSONSerialization.data(withJSONObject: decision["service"] ?? [:]))
        written.failing = true
        try rig.harness.reply(waiting, NativeCardChoices.confirmedWire(ServiceAllowConfirm.tool(shown).confirmed), digest: decision["digest"] as? String)
        let unsaved = try await handedOffSettle(environment, rig.model, log)
        let again = try rig.harness.decision(unsaved)
        try require(unsaved.state == .needsDecision && again["notice"] as? String == NativeCardChoices.notSaved && connection.count("post_update") == 0
                    && written.all.isEmpty && saved.all.isEmpty, "Through DSH a failed settings write keeps the card waiting with its line and runs nothing")
        written.failing = false
        try rig.harness.reply(unsaved, NativeCardChoices.confirmedWire(ServiceAllowConfirm.tool(shown).confirmed), digest: again["digest"] as? String)
        let done = try await handedOffSettle(environment, rig.model, log)
        try require(done.state == .completed && connection.count("post_update") == 1 && saved.all.isEmpty
                    && written.all == [NativeServiceSetting(tag: server.ruleTag, toolID: id, allowed: true)],
                    "Through DSH always allow everywhere sets the tool in the service's settings, saves no rule and runs once")
    }

    static func handedOffServiceCondition() async throws {
        let (manager, connection, server) = try await NativeMCPChangesSelftest.connected([ServiceConditionPickSelftest.tool()], reads: [], acts: ["post_update"])
        let id = server.toolID("post_update")
        let offered = manager.authority.offeredName(id, scope: IntegrationsText.ownWorkScope)
        let turns = NativeChatRulesCounter()
        let rig = try NativeHandedOffFixture.rig(rules: [.serviceChanges: .ask], script: { _ in
            turns.hit()
            return turns.count == 1 ? NativeCompanionScriptedModel.call(offered, "{\"name\":\"Porch light\",\"domain\":\"light\"}", id: "post-1") : .text("Posted the update.")
        })
        let tools = manager.authority.definitions(scope: IntegrationsText.ownWorkScope)
        let thread = rig.harness.thread
        let written = ServiceSettingsWritten()
        let saved = ServiceAllowSaved()
        var environment = rig.harness.environment
        environment.context = { _ in NativeCompanionWorkerContext(assistantName: nil, threadID: thread.current, tools: tools) }
        environment.writeSetting = { written.write($0) }
        environment.saveRules = { saved.add($0); return true }
        _ = try NativeHandedOffFixture.create(rig, said: "Post the update", refusals: nil)
        let log = NativeHandedOffDriverLog()
        let waiting = try await handedOffSettle(environment, rig.model, log)
        let decision = try rig.harness.decision(waiting)
        let arguments = decision["arguments"] as? String
        try require(waiting.state == .needsDecision && (decision["choices"] as? [String])?.contains("allow_when") == true
                    && arguments == "{\"domain\":\"light\",\"name\":\"Porch light\"}",
                    "Through DSH a service change offers allow when with the call's arguments")
        let value = NativeTaskDecision(id: "d", prompt: "p", choices: decision["choices"] as? [String] ?? [], arguments: arguments)
        try require(value.accepts(NativeCardChoices.whenWire(["name"])) && !value.accepts("allow_when") && !value.accepts(NativeCardChoices.whenWire(["colour"]))
                    && !value.accepts("allow_when:[\"name\",\"name\"]") && !value.accepts(NativeCardChoices.whenWire(["domain", "name"])),
                    "Through DSH only a fitting answer is accepted")
        try rig.harness.reply(waiting, NativeCardChoices.whenWire(["colour"]), digest: decision["digest"] as? String)
        let again = try await handedOffSettle(environment, rig.model, log)
        try require(again.state == .needsDecision && connection.count("post_update") == 0 && saved.all.isEmpty,
                    "Through DSH an unknown name asks again and saves nothing")
        try rig.harness.reply(again, NativeCardChoices.whenWire(["name"]), digest: try rig.harness.decision(again)["digest"] as? String)
        let done = try await handedOffSettle(environment, rig.model, log)
        let expected = NativeCardChoices.condition(binding: server.ruleTag, arguments: ["name": .string("Porch light"), "domain": .string("light")], free: ["name"])
        try require(done.state == .completed && connection.count("post_update") == 1 && saved.all.count == 1 && saved.all[0].target == expected
                    && saved.all[0].scope == .everywhere && written.all.isEmpty,
                    "Through DSH the picked answer saves one conditions record, writes no setting and runs once")

        let olderTurns = NativeChatRulesCounter()
        let olderRig = try NativeHandedOffFixture.rig(rules: [.serviceChanges: .ask], script: { _ in
            olderTurns.hit()
            return olderTurns.count == 1 ? NativeCompanionScriptedModel.call(offered, "{\"name\":\"Porch light\",\"domain\":\"light\"}", id: "post-2") : .text("Posted the update.")
        })
        let olderThread = olderRig.harness.thread
        let olderSaved = ServiceAllowSaved()
        var olderEnvironment = olderRig.harness.environment
        olderEnvironment.context = { _ in NativeCompanionWorkerContext(assistantName: nil, threadID: olderThread.current, tools: tools) }
        olderEnvironment.saveRules = { olderSaved.add($0); return true }
        _ = try NativeHandedOffFixture.create(olderRig, said: "Post the update", refusals: nil)
        let olderLog = NativeHandedOffDriverLog()
        let older = try ServiceConditionPickSelftest.olderCard(olderRig.harness.store, try await handedOffSettle(olderEnvironment, olderRig.model, olderLog))
        let before = connection.count("post_update")
        try olderRig.harness.reply(older, NativeCardChoices.whenWire(["name"]), digest: try olderRig.harness.decision(older)["digest"] as? String)
        let asked = try await handedOffSettle(olderEnvironment, olderRig.model, olderLog)
        try require(asked.state == .needsDecision && olderSaved.all.isEmpty && connection.count("post_update") == before,
                    "Through DSH a picked answer to a card that never offered it saves nothing and runs nothing")
        let fresh = try olderRig.harness.decision(asked)
        try require((fresh["choices"] as? [String])?.contains("allow_when") == true && fresh["arguments"] as? String == "{\"domain\":\"light\",\"name\":\"Porch light\"}",
                    "Through DSH the card asked again offers allow when with the call's arguments")
        try olderRig.harness.reply(asked, NativeCardChoices.whenWire(["name"]), digest: fresh["digest"] as? String)
        let finished = try await handedOffSettle(olderEnvironment, olderRig.model, olderLog)
        try require(finished.state == .completed && olderSaved.all.count == 1 && olderSaved.all[0].target?.kind == .conditions && connection.count("post_update") == before + 1,
                    "Through DSH the same answer to the new card saves one conditions record and runs once")
    }

    static func handedOffApprovedCard() async throws {
        let turns = NativeChatRulesCounter()
        let unclear: @Sendable (String) -> NativeHandedOffModel.Reply = { _ in .text(NativeRequestAuthorizer.refusalCheckReply(.unclear)) }
        let rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .act], ordinals: true, script: { _ in
            turns.hit()
            return turns.count == 1 ? NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"north\"}", id: "water-1") : .text("Watered the north bed.")
        }, check: unclear)
        let id = try NativeHandedOffFixture.create(rig, said: NativeHandedOffFixture.said, refusals: NativeCarriedRefusals(items: NativeHandedOffFixture.refused))
        let log = NativeHandedOffDriverLog()
        let environment = rig.harness.environment
        let waiting = try await handedOffSettle(environment, rig.model, log)
        try require(waiting.state == .needsDecision && rig.harness.service.count("water_bed") == 0, "Through DSH an unsure change waits on the card")
        let digest = try rig.harness.decision(waiting)["digest"] as? String
        try rig.harness.reply(waiting, "approve", digest: digest)
        let done = try await handedOffSettle(environment, rig.model, log)
        let results: [String] = log.starts.flatMap { $0 }
        let uncleared: Bool = results.contains { $0.contains(NativeRuleResolver.unclearedMessage) }
        let changed: Bool = results.contains { $0.contains(NativeRuleResolver.changedMessage) }
        let ran: Bool = done.state == .completed && rig.harness.service.count("water_bed") == 1
        let effects = try rig.harness.effects(id).filter { $0.state == .completed }
        try require(ran && effects.count == 1 && !uncleared && !changed,
                    "Through DSH an unsure change runs once after approval and the model gets its normal result: \(results)")
    }

    static func handedOffBoundaries() async throws {
        let turns = NativeChatRulesCounter()
        let rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .ask], ordinals: true, script: { _ in
            turns.hit()
            let n = turns.count
            return n <= 3 ? NativeCompanionScriptedModel.call("garden_status", "{}", id: "look-\(n)") : .text("The garden was left alone.")
        }, check: NativeHandedOffFixture.rulesOut("Check the garden"))
        _ = try NativeHandedOffFixture.create(rig, said: NativeHandedOffFixture.lookSaid, refusals: NativeCarriedRefusals(items: NativeHandedOffFixture.lookRefused))
        let log = NativeHandedOffDriverLog()
        let environment = rig.harness.environment
        let service = rig.harness.service
        func saved(_ step: (result: NativeTaskStepResult, record: NativeTaskRecord?)) throws -> NativeCompanionCheckpoint {
            try NativeDSHWorker.restored(step.record?.checkpoint ?? step.result.checkpoint)
        }
        func told(_ checkpoint: NativeCompanionCheckpoint, _ id: String) -> Bool {
            checkpoint.transcript.contains { $0.role == "tool" && $0.toolCallID == id && $0.content.contains(NativeRefusalList.ruledOutSentence) }
        }
        let first = try saved(try await handedOffStep(environment, rig.model, log))
        try require(first.dsh == true && first.dshRevision != nil && first.outstandingCalls.map(\.id) == ["look-1"], "The first DSH boundary hands over the lookup")
        let refusedFirst = try saved(try await handedOffStep(environment, rig.model, log))
        try require(service.count("garden_status") == 0 && told(refusedFirst, "look-1"), "The carried list refuses the lookup at the first boundary")
        let second = try saved(try await handedOffStep(environment, rig.model, log))
        try require(second.dshRevision != first.dshRevision && second.transcript.count == 1 && second.outstandingCalls.map(\.id) == ["look-2"]
                    && log.starts.last?.count == 1 && (log.starts.last?.first ?? "").contains(NativeRefusalList.ruledOutSentence),
                    "The next boundary starts from a new snapshot with the transcript reset")
        let refusedSecond = try saved(try await handedOffStep(environment, rig.model, log))
        try require(service.count("garden_status") == 0 && told(refusedSecond, "look-2"), "The list still holds after the DSH history moves on")
        _ = try await handedOffStep(environment, rig.model, log)
        let before = rig.model.checkAsked.count
        var restarted = environment
        restarted.restrictionCache = NativeRequestRestrictionCache()
        let refusedThird = try saved(try await handedOffStep(restarted, rig.model, log))
        try require(service.count("garden_status") == 0 && told(refusedThird, "look-3") && rig.model.checkAsked.count == before + 1,
                    "After a restart from the saved checkpoint the lookup is checked again and still refused")
        let done = try await handedOffSettle(restarted, rig.model, log)
        let report = try done.result.map(NativeTaskStore.object)?["report"] as? String ?? ""
        try require(done.state == .completed && service.count("garden_status") == 0
                    && report.contains("Not run: Check the garden. " + NativeRefusalList.ruledOutReason),
                    "The DSH work finishes and says the person asked not to: \(done.state)")
        try require(rig.model.checkAsked.allSatisfy { !$0.offeredTools && $0.choice == "none" }, "DSH checks offer no tools")
    }

    static func handedOffBusy() async throws {
        let chat = try NativeInstructionSpentFixture.chat()
        var environment = NativeInstructionSpentFixture.environment(chat, tools: [NativeInstructionSpentFixture.device(chat.device)])
        let failed = NativeChatRulesCounter()
        environment.checkObserved = { source in
            if case .failed = source { failed.hit() }
        }
        let work = NativeInstructionSpentFixture.model()
        let asked = NativeChatRulesCounter()
        work.checks {
            asked.hit()
            if asked.count == 1 { throw NativeTaskExecutorUnavailable() }
            return .text(NativeInstructionSpentFixture.yes)
        }
        let model = NativeHandedOffModel(work, ordinals: true)
        let log = NativeHandedOffDriverLog()
        let id = try NativeInstructionSpentFixture.work(chat, index: 1, said: NativeInstructionSpentFixture.typed)
        let held = try await handedOffSettle(environment, model, log)
        let earlyRows: Int = try environment.ledger.records(taskID: id).count
        let nothingYet: Bool = chat.device.count == 0 && earlyRows == 0
        try require(held.state == .blocked && nothingYet && failed.count == 0,
                    "Under DSH a check asked while the app isn't serving the work waits for it, with no card: \(held.state)")
        _ = try environment.tasks.resume(id)
        let done = try await handedOffSettle(environment, model, log)
        let doneRows: Int = try environment.ledger.records(taskID: id).filter { $0.state == .completed }.count
        let ranOnce: Bool = chat.device.count == 1 && doneRows == 1
        try require(done.state == .completed && ranOnce && asked.count == 2,
                    "Under DSH the same step asks again once the app is back and the change runs once: \(done.state) \(chat.device.count)")
    }

    static func handedOffSpent() async throws {
        let chat = try NativeInstructionSpentFixture.chat()
        let environment = NativeInstructionSpentFixture.environment(chat, tools: [NativeInstructionSpentFixture.device(chat.device)])
        let name = NativeInstructionSpentFixture.toolName
        let arguments = NativeInstructionSpentFixture.argumentsJSON
        let turns = NativeChatRulesCounter()
        let work = NativeCompanionScriptedModel { _ in
            turns.hit()
            switch turns.count {
            case 1:
                return NativeTaskGenerationCompletion(content: "", toolCalls: [NativeTaskGenerationToolCall(id: "call-1", name: name, arguments: arguments),
                                                                               NativeTaskGenerationToolCall(id: "call-2", name: name, arguments: arguments)],
                                                      finishReason: "tool_calls")
            default: return .text("Sent the notes once.")
            }
        }
        work.checks { .text(NativeInstructionSpentFixture.yes) }
        let model = NativeHandedOffModel(work, ordinals: true)
        let log = NativeHandedOffDriverLog()
        let id = try NativeInstructionSpentFixture.work(chat, index: 1, said: NativeInstructionSpentFixture.typed)
        _ = try await handedOffStep(environment, model, log)
        let crashed = try await handedOffStep(environment, model, log, commit: false)
        try require(chat.device.count == 1 && crashed.result.state == .needsDecision,
                    "In one DSH batch the typed instruction runs the first call and the duplicate asks: \(crashed.result.state)")
        _ = try environment.tasks.recover()
        var restarted = environment
        restarted.restrictionCache = NativeRequestRestrictionCache()
        let resumed = try await handedOffStep(restarted, model, log)
        try require(resumed.record?.state == .needsDecision && chat.device.count == 1 && (try NativeInstructionSpentFixture.rows(chat)).count == 1
                    && (try restarted.ledger.records(taskID: id)).filter { $0.state == .completed }.count == 1,
                    "After a restart the spent call is not run again and the duplicate still asks")
        if let record = resumed.record, let decision = record.decisionID() {
            _ = try restarted.tasks.respond(record.id, decisionID: decision, replyKey: UUID().uuidString,
                                            reply: try NativeTaskStore.canonical(["action": "decline"]))
        }
        let done = try await handedOffSettle(restarted, model, log)
        try require(done.state == .completed && chat.device.count == 1 && (try NativeInstructionSpentFixture.rows(chat)).count == 1,
                    "Declining the duplicate finishes the work with the instruction spent exactly once: \(done.state)")

        let later = try NativeInstructionSpentFixture.chat()
        let laterEnvironment = NativeInstructionSpentFixture.environment(later, tools: [NativeInstructionSpentFixture.device(later.device)])
        let laterTurns = NativeChatRulesCounter()
        let laterWork = NativeCompanionScriptedModel { _ in
            laterTurns.hit()
            switch laterTurns.count {
            case 1: return NativeCompanionScriptedModel.call(name, arguments, id: "call-1")
            case 2: return NativeCompanionScriptedModel.call(name, arguments, id: "call-2")
            default: return .text("Sent the notes once.")
            }
        }
        laterWork.checks { .text(NativeInstructionSpentFixture.yes) }
        _ = try NativeInstructionSpentFixture.work(later, index: 1, said: NativeInstructionSpentFixture.typed)
        let declines = NativeChatRulesCounter()
        let laterDone = try await handedOffSettle(laterEnvironment, NativeHandedOffModel(laterWork, ordinals: true), NativeHandedOffDriverLog(), declines: declines)
        try require(laterDone.state == .completed && later.device.count == 1 && declines.count == 1 && (try NativeInstructionSpentFixture.rows(later)).count == 1,
                    "The same call delivered again in a later DSH boundary asks, and the instruction is spent exactly once: \(declines.count)")
    }

    static func handedOffChangedSend(_ first: String, then second: String?) async throws
        -> (done: NativeTaskRecord, sent: Int, cards: Int, checks: Int, spent: Int) {
        let chat = try NativeInstructionSpentFixture.chat()
        let environment = NativeInstructionSpentFixture.environment(chat, tools: [NativeInstructionSpentFixture.device(chat.device)])
        let name = NativeInstructionSpentFixture.toolName
        let turns = NativeChatRulesCounter()
        let work = NativeCompanionScriptedModel { _ in
            turns.hit()
            let count: Int = turns.count
            if count == 1 { return NativeCompanionScriptedModel.call(name, first, id: "call-1") }
            if count == 2, let second { return NativeCompanionScriptedModel.call(name, second, id: "call-2") }
            return .text("Finished with the notes.")
        }
        work.checks { .text(NativeInstructionSpentFixture.yes) }
        _ = try NativeInstructionSpentFixture.work(chat, index: 1, said: NativeInstructionSpentFixture.typed)
        let cards = NativeChatRulesCounter()
        let done = try await handedOffSettle(environment, NativeHandedOffModel(work, ordinals: true), NativeHandedOffDriverLog(), declines: cards)
        let spent: Int = try NativeInstructionSpentFixture.rows(chat).count
        return (done, chat.device.count, cards.count, work.instructionChecks.count, spent)
    }

    static func handedOffChangedArgument() async throws {
        let typedJSON = NativeInstructionSpentFixture.argumentsJSON
        let otherJSON = "{\"body\":\"bedroom notes\",\"to\":\"other@example.com\"}"
        let bodyJSON = "{\"body\":\"the kitchen list instead\",\"to\":\"ana@example.com\"}"

        let swapped = try await handedOffChangedSend(otherJSON, then: nil)
        let swappedHeld: Bool = swapped.sent == 0 && swapped.cards == 1 && swapped.checks == 0
        try require(swappedHeld && swapped.done.state == .completed && swapped.spent == 0,
                    "Through DSH a send to an address the person never typed shows the card without asking the check: \(swapped.done.state) sent \(swapped.sent) cards \(swapped.cards) checks \(swapped.checks) spent \(swapped.spent)")

        let moved = try await handedOffChangedSend(typedJSON, then: otherJSON)
        let movedFirst: Bool = moved.sent == 1 && moved.checks == 1 && moved.spent == 1
        try require(movedFirst && moved.cards == 1 && moved.done.state == .completed,
                    "Through DSH the typed send runs once with no card and a second send to another address shows the card: \(moved.done.state) sent \(moved.sent) cards \(moved.cards) checks \(moved.checks) spent \(moved.spent)")

        let rewritten = try await handedOffChangedSend(typedJSON, then: bodyJSON)
        let rewrittenFirst: Bool = rewritten.sent == 1 && rewritten.checks == 1 && rewritten.spent == 1
        try require(rewrittenFirst && rewritten.cards == 1 && rewritten.done.state == .completed,
                    "Through DSH a second send to the same address with a new body shows the card once the typed request is used: \(rewritten.done.state) sent \(rewritten.sent) cards \(rewritten.cards) checks \(rewritten.checks) spent \(rewritten.spent)")
    }

    static func handedOffUnread() async throws {
        let turns = NativeChatRulesCounter()
        let rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .act], ordinals: true, script: { _ in
            turns.hit()
            switch turns.count {
            case 1: return NativeCompanionScriptedModel.call("garden_status", "{}", id: "look-1")
            case 2: return NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"north\"}", id: "water-1")
            default: return .text("Checked the garden and left the beds alone.")
            }
        }, check: NativeHandedOffFixture.rulesOut("Water a bed"), list: { count in
            count <= 3 ? .failure : .text(NativeRequestAuthorizer.refusalsReply(NativeHandedOffFixture.refused))
        })
        _ = try NativeHandedOffFixture.create(rig, said: NativeHandedOffFixture.said, refusals: .unread)
        let log = NativeHandedOffDriverLog()
        let environment = rig.harness.environment
        _ = try await handedOffStep(environment, rig.model, log)
        let failed = try await handedOffStep(environment, rig.model, log)
        let held = try NativeDSHWorker.restored(failed.result.checkpoint)
        try require(failed.result.state == .queued && rig.harness.service.count("garden_status") == 0 && rig.model.listAsked.count == 3
                    && held.refusals == nil && held.outstandingCalls.map(\.id) == ["look-1"] && held.dshAttempt != nil
                    && !held.effects.contains { $0.reason == NativeRefusalList.uncheckedReason },
                    "A DSH list question that keeps failing requeues the step without running or skipping anything")
        let read = try await handedOffStep(environment, rig.model, log)
        let asked = rig.model.listAsked
        try require(asked.count == 4 && asked[3].attempt != asked[0].attempt && rig.harness.service.count("garden_status") == 1
                    && (try NativeDSHWorker.restored(read.result.checkpoint)).refusals == NativeHandedOffFixture.refused,
                    "The retried DSH step asks again, saves the list and runs the lookup")
        let done = try await handedOffSettle(environment, rig.model, log)
        try require(done.state == .completed && rig.harness.service.appliedCount == 0 && rig.model.listAsked.count == 4,
                    "The saved list holds for the change without asking again")
    }

    static func handedOffTooLong() async throws {
        let turns = NativeChatRulesCounter()
        var rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .act], ordinals: true, script: { _ in
            turns.hit()
            return turns.count == 1 ? NativeCompanionScriptedModel.call("garden_status", "{}", id: "look-1")
                : .text("I left the garden alone. Checking the beds wasn't possible, because the message was too long to check against what the person asked not to do.")
        }, check: NativeHandedOffFixture.rulesOut("Water a bed"))
        let long = NativeWholeMessageFixture.message(20_000)
        let origin = try NativeHandedOffFixture.typed(&rig, text: long, lookups: NativeChatRulesCounter())
        _ = try NativeHandedOffFixture.create(rig, said: nil, refusals: NativeCarriedRefusals(items: NativeHandedOffFixture.refused), origin: origin,
                                              context: NativeWholeMessageFixture.smallContext)
        let done = try await handedOffSettle(rig.harness.environment, rig.model, NativeHandedOffDriverLog())
        let report = try done.result.map(NativeTaskStore.object)?["report"] as? String ?? ""
        let skippedLine: String = "Not run: Check the garden. " + NativeRefusalList.tooLongReason
        let finished: Bool = done.state == NativeTaskState.completed
        let lookups: Int = rig.harness.service.count("garden_status")
        let asked: Int = rig.model.restrictionCalls
        let nothingRan: Bool = finished && lookups == 0
        let nothingAsked: Bool = asked == 0 && rig.pauses.all.isEmpty
        try require(nothingRan && nothingAsked && report.contains(skippedLine),
                    "Through DSH a message too large for the model asks nothing, the lookup doesn't run and the report says why: \(report)")
        let told: String = NativeHandedOffFixture.answer(rig, "look-1") ?? ""
        try require(told.contains(NativeRefusalList.tooLongSentence), "Through DSH the model is told the message was too large to read: \(told)")
    }

    static func handedOffWholeMessage() async throws {
        let long = NativeWholeMessageFixture.message(20_000)
        for (label, context) in [("unknown", nil), ("large", NativeWholeMessageFixture.largeContext)] as [(String, Int?)] {
            let turns = NativeChatRulesCounter()
            let rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .act], ordinals: true, script: { _ in
                turns.hit()
                switch turns.count {
                case 1: return NativeCompanionScriptedModel.call("garden_status", "{}", id: "look-1")
                case 2: return NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"north\"}", id: "water-1")
                default: return .text("Checked the garden and left the beds alone.")
                }
            }, check: NativeHandedOffFixture.rulesOut("Water a bed"), list: { _ in .text(NativeRequestAuthorizer.refusalsReply(NativeHandedOffFixture.refused)) })
            _ = try NativeHandedOffFixture.create(rig, said: long, refusals: .unread, context: context)
            let done = try await handedOffSettle(rig.harness.environment, rig.model, NativeHandedOffDriverLog())
            let report = try done.result.map(NativeTaskStore.object)?["report"] as? String ?? ""
            let listed = rig.model.listAsked.first.map { NativeHandedOffFixture.pairs($0.messages) } ?? []
            try require(done.state == .completed && rig.model.listAsked.count == 1
                        && listed == NativeHandedOffFixture.pairs(NativeRequestAuthorizer.restrictionMessages(long))
                        && (listed.last ?? "").hasSuffix(NativeWholeMessageFixture.ending + "\""),
                        "Through DSH the list question reads the whole carried message, ending included: \(label)")
            try require(rig.harness.service.count("garden_status") == 1 && rig.harness.service.appliedCount == 0
                        && rig.model.checkAsked.allSatisfy { ($0.messages.last?.content ?? "").contains(NativeActionDescription.literal(long)) }
                        && report.contains("Not run: Water a bed. " + NativeRefusalList.ruledOutReason),
                        "Through DSH the refusal at the end of a long message holds and the lookup runs: \(label) \(report)")
        }
    }

    static func handedOffHugeMessage() async throws {
        let huge = NativeWholeMessageFixture.message(NativeTaskStore.maximumJSONBytes)
        try require(huge.utf8.count >= NativeTaskStore.maximumJSONBytes, "The saved request can't hold this message")
        let turns = NativeChatRulesCounter()
        let lookups = NativeChatRulesCounter()
        var rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .act], ordinals: true, script: { _ in
            turns.hit()
            return turns.count == 1 ? NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"north\"}", id: "water-1") : .text("Left the beds alone.")
        }, check: NativeHandedOffFixture.rulesOut("Water a bed"), list: { _ in .text(NativeRequestAuthorizer.refusalsReply(NativeHandedOffFixture.refused)) })
        let origin = try NativeHandedOffFixture.typed(&rig, text: huge, lookups: lookups)
        _ = try NativeHandedOffFixture.create(rig, said: "", refusals: .unread, origin: origin)
        let done = try await handedOffSettle(rig.harness.environment, rig.model, NativeHandedOffDriverLog())
        try require(done.state == .completed && lookups.count > 0 && rig.harness.service.appliedCount == 0 && rig.model.listAsked.count == 1
                    && NativeHandedOffFixture.pairs(rig.model.listAsked[0].messages) == NativeHandedOffFixture.pairs(NativeRequestAuthorizer.restrictionMessages(huge)),
                    "Through DSH a message the saved request couldn't hold is read whole from the conversation and its refusal holds")
    }

    static func handedOffLegacyPayload() async throws {
        let turns = NativeChatRulesCounter()
        let rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .act], ordinals: true, script: { _ in
            turns.hit()
            return turns.count == 1 ? NativeCompanionScriptedModel.call("garden_status", "{}", id: "look-1") : .text("Checked the garden.")
        })
        let old = "{\"assignment\":\"Look after the garden\",\"mode\":\"manual\",\"said\":\"\"}"
        _ = try rig.harness.store.create(workerType: "companion", payload: try NativeTaskStore.canonical(Data(old.utf8)), idempotencyKey: UUID().uuidString)
        let log = NativeHandedOffDriverLog()
        let environment = rig.harness.environment
        _ = try await handedOffStep(environment, rig.model, log)
        _ = try environment.tasks.recover()
        var restarted = environment
        restarted.restrictionCache = NativeRequestRestrictionCache()
        let done = try await handedOffSettle(restarted, rig.model, log)
        try require(done.state == .completed && rig.harness.service.count("garden_status") == 1 && rig.model.restrictionCalls == 0,
                    "Through DSH work saved by an older build with no typed words and no list resumes and finishes: \(done.state)")
    }

    static func handedOffNothingToRead() async throws {
        let turns = NativeChatRulesCounter()
        var rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .act], ordinals: true, script: { _ in
            turns.hit()
            switch turns.count {
            case 1: return NativeCompanionScriptedModel.call("garden_status", "{}", id: "look-1")
            case 2: return NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"north\"}", id: "water-1")
            default: return .text("Left the garden alone.")
            }
        }, check: NativeHandedOffFixture.rulesOut("Water a bed"), list: { _ in .text(NativeRequestAuthorizer.refusalsReply(NativeHandedOffFixture.refused)) })
        let lookups = NativeChatRulesCounter()
        let origin = try NativeHandedOffFixture.typed(&rig, text: nil, lookups: lookups)
        _ = try NativeHandedOffFixture.create(rig, said: nil, refusals: NativeCarriedRefusals(items: NativeHandedOffFixture.refused), origin: origin)
        let declines = NativeChatRulesCounter()
        let done = try await handedOffSettle(rig.harness.environment, rig.model, NativeHandedOffDriverLog(), declines: declines)
        let report = try done.result.map(NativeTaskStore.object)?["report"] as? String ?? ""
        try require(done.state == .completed && lookups.count > 0 && rig.model.restrictionCalls == 0 && declines.count == 1
                    && rig.harness.service.count("garden_status") == 0 && rig.harness.service.count("water_bed") == 0
                    && report.contains("Not run: Check the garden. " + NativeRefusalList.uncheckedReason),
                    "Through DSH a known list with no message to read asks nothing, skips the lookup and puts the change on a card: \(report)")
    }

    static func handedOffTypedLookedUp() async throws {
        let name = NativeInstructionSpentFixture.toolName
        let arguments = NativeInstructionSpentFixture.argumentsJSON
        let typed = NativeInstructionSpentFixture.typed
        var outcomes: [String: [String]] = [:]
        for mode in ["carried", "looked up", "missing"] {
            let chat = try NativeInstructionSpentFixture.chat()
            var environment = NativeInstructionSpentFixture.environment(chat, tools: [NativeInstructionSpentFixture.device(chat.device)])
            let lookups = NativeChatRulesCounter()
            environment.typedMessage = { _, _ in
                lookups.hit()
                return mode == "missing" ? nil : typed
            }
            let turns = NativeChatRulesCounter()
            let work = NativeCompanionScriptedModel { _ in
                turns.hit()
                return turns.count == 1 ? NativeCompanionScriptedModel.call(name, arguments, id: "call-1") : .text("Sent the notes.")
            }
            work.checks { .text(NativeInstructionSpentFixture.yes) }
            _ = try NativeInstructionSpentFixture.work(chat, index: 1, assignment: "Pass on the notes", said: mode == "carried" ? typed : "", readsMessage: true)
            let done = try await handedOffSettle(environment, NativeHandedOffModel(work, ordinals: true), NativeHandedOffDriverLog())
            let opening = work.allRequests.first?.map(\.content).joined() ?? ""
            try require(!opening.isEmpty && opening.contains(NativeAskedRequest.wordsLead) == (mode != "missing"),
                        "Through DSH the opening request has the typed message whether it was saved or read back: \(mode)")
            let rows = try NativeInstructionSpentFixture.rows(chat).count
            outcomes[mode] = [String(describing: done.state), String(chat.device.count), String(rows)]
            switch mode {
            case "carried":
                try require(lookups.count == 0 && done.state == .completed, "Through DSH carried typed words never read the conversation")
            case "looked up":
                try require(lookups.count > 0 && !work.instructionChecks.isEmpty
                            && work.instructionChecks.allSatisfy { $0.content.contains(NativeActionDescription.literal(typed)) },
                            "Through DSH typed words left out are read from the conversation for the action question")
            default:
                try require(done.state == .needsDecision && chat.device.count == 0 && rows == 0 && work.instructionChecks.isEmpty,
                            "Through DSH with no typed message to read the action asks: \(done.state)")
            }
        }
        try require(outcomes["carried"] == outcomes["looked up"] && Array(outcomes["carried"]?.dropFirst() ?? []) == ["1", "1"],
                    "Through DSH the typed request read from the conversation is authorized and spent once as when carried: \(outcomes)")
    }

    static func handedOffOverRequestLimit() async throws {
        let context = 120_000
        let text = NativeWholeMessageFixture.slashed(160_000)
        let list = NativeRequestAuthorizer.restrictionMessages(text)
        try require(NativeToolResultBudget.size(list) < (NativeRequestAuthorizer.jobRoom(contextTokens: context) ?? 0)
                    && (try NativeWholeMessageFixture.wire(list)) > NativeWholeMessageFixture.exchangeLimit(context),
                    "The list prompt fits the model's room but not the request limit")
        let turns = NativeChatRulesCounter()
        var rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .act], ordinals: true, script: { _ in
            turns.hit()
            switch turns.count {
            case 1: return NativeCompanionScriptedModel.call("garden_status", "{}", id: "look-1")
            case 2: return NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"north\"}", id: "water-1")
            default: return .text("Left the garden alone.")
            }
        }, check: NativeHandedOffFixture.rulesOut("Water a bed"), list: { _ in .text(NativeRequestAuthorizer.refusalsReply(NativeHandedOffFixture.refused)) })
        let lookups = NativeChatRulesCounter()
        let origin = try NativeHandedOffFixture.typed(&rig, text: text, lookups: lookups)
        _ = try NativeHandedOffFixture.create(rig, said: "", refusals: .unread, origin: origin, context: context)
        let declines = NativeChatRulesCounter()
        let done = try await handedOffSettle(rig.harness.environment, rig.model, NativeHandedOffDriverLog(), declines: declines)
        let report = try done.result.map(NativeTaskStore.object)?["report"] as? String ?? ""
        try require(done.state == .completed && lookups.count > 0 && rig.model.restrictionCalls == 0 && declines.count == 1
                    && rig.harness.service.count("garden_status") == 0 && rig.harness.service.count("water_bed") == 0
                    && report.contains("Not run: Check the garden. " + NativeRefusalList.tooLongReason),
                    "Through DSH a message over the request limit asks nothing, skips the lookup and puts the change on a card: \(report)")
    }

    static func handedOffHeldKeepsList() async throws {
        let turns = NativeChatRulesCounter()
        let held = CompanionTalkBox("")
        let checks = NativeChatRulesCounter()
        var rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .ask], ordinals: true, script: { _ in
            turns.hit()
            return turns.count == 1 ? NativeCompanionScriptedModel.call("garden_status", "{}", id: "look-1") : .text("Checked the garden.")
        }, list: { _ in .text(NativeRequestAuthorizer.refusalsReply(NativeHandedOffFixture.refused)) })
        let store = rig.harness.store
        rig.model.answerChecks { _ in
            checks.hit()
            if checks.count == 1 {
                _ = try? store.pause(held.value)
                return .failure
            }
            return .text(NativeRequestAuthorizer.refusalCheckReply(.notRuledOut))
        }
        held.value = try NativeHandedOffFixture.create(rig, said: NativeHandedOffFixture.said, refusals: .unread)
        let log = NativeHandedOffDriverLog()
        _ = try await handedOffStep(rig.harness.environment, rig.model, log)
        let interrupted = try await handedOffStep(rig.harness.environment, rig.model, log)
        let kept = try NativeDSHWorker.restored(interrupted.result.checkpoint)
        try require(rig.model.listAsked.count == 1 && checks.count == 1 && rig.harness.service.count("garden_status") == 0
                    && kept.refusals == NativeHandedOffFixture.refused && kept.outstandingCalls.map(\.id) == ["look-1"],
                    "Work set aside while a check is out keeps the list it already read: \(String(describing: kept.refusals))")
        _ = try store.unpause(held.value)
        rig.harness.environment.restrictionCache = NativeRequestRestrictionCache()
        let done = try await handedOffSettle(rig.harness.environment, rig.model, log)
        try require(done.state == .completed && rig.model.listAsked.count == 1 && rig.harness.service.count("garden_status") == 1,
                    "After picking it back up in a fresh run the list question is not asked again: \(rig.model.restrictionCalls)")
    }

    static func handedOffShortReport() async throws {
        let turns = NativeChatRulesCounter()
        let final = "Left the garden alone."
        var rig = try NativeHandedOffFixture.rig(rules: [.networkSends: .act], ordinals: true, script: { _ in
            turns.hit()
            return turns.count == 1 ? NativeCompanionScriptedModel.call("garden_status", "{}", id: "look-1") : .text(final)
        })
        let long = NativeWholeMessageFixture.message(20_000)
        let origin = try NativeHandedOffFixture.typed(&rig, text: long, lookups: NativeChatRulesCounter())
        _ = try NativeHandedOffFixture.create(rig, said: nil, refusals: NativeCarriedRefusals(items: NativeHandedOffFixture.refused), origin: origin,
                                              context: NativeWholeMessageFixture.smallContext)
        let done = try await handedOffSettle(rig.harness.environment, rig.model, NativeHandedOffDriverLog())
        let report = try done.result.map(NativeTaskStore.object)?["report"] as? String ?? ""
        try require(done.state == .completed && report.hasPrefix(final)
                    && report.hasSuffix("Not run: Check the garden. " + NativeRefusalList.tooLongReason),
                    "A short DSH answer keeps its whole text and the whole not run line: \(report)")
    }
}
