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
                      assignment: String = "Water the north bed") throws -> (card: NativeTaskCardPresentation, snapshot: NativeTaskSnapshot) {
        let request = try NativeResearchTaskRequest(dot: NativeCompanionTaskPayload(assignment: assignment, mode: "manual"))
        var reference = try harness.repository.prepareTaskReference(origin: NativeTaskFixture.origin(harness.repository),
            engine: NativeTaskLocalEngine.identity, request: request, profile: nil)
        reference.remoteTaskID = record.id
        let snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: record.snapshotJSON())
        return (try NativeTaskProjection.display(reference: reference, snapshot: snapshot).card, snapshot)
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
        paused.environment.context = { _, _ in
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
        try require(unfinishedReport.hasPrefix("I could not check the beds.") && unfinishedReport.contains("Not run: ") && unfinishedReport.contains(NativeToolRepair.notCorrected),
                    "The closing report keeps what the model said and names what never ran and why")
        try require(unfinishedShown.card.status == .failed && unfinishedShown.card.milestone.hasPrefix("Not run: ")
                    && unfinishedShown.card.milestone.contains(NativeToolRepair.notCorrected)
                    && unfinishedShown.card.milestone == NativeCompanionWorker.notRunLine(unfinishedShown.snapshot.checkpoint.effects),
                    "The card line is built from the recorded calls")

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
                    && batchedShown.card.milestone.hasPrefix("Not run: ")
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
            context: { _, _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: pickyBase.thread.current, tools: offeredPicky) },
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
                    && picky.service.appliedCount == 0 && pickyShown.card.milestone.hasPrefix("Not run: ")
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
                    && fallbackReport.hasPrefix(NativeCompanionWorker.stoppedShortFallback) && fallbackReport.contains(NativeToolRepair.notCorrected)
                    && fallbackShown.card.milestone.hasPrefix("Not run: "),
                    "A closing turn that asks for tools again falls back to the report built from the recorded calls")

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

        let retry = try NativeCompanionHarness(rules: [:]) { _ in .text("Recovered after retry.") }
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
        let large = try NativeCompanionHarness(rules: [:]) { _ in .text(fullText) }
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
        print("DSH SELFTEST OK: real loop, host authority, decline, effect recovery, malformed calls, missing runtime, truthful finish, cancellation, snapshot isolation")
    }
}
