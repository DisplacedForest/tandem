import Foundation
import CryptoKit

struct NativeDSHStart: Encodable, Sendable {
    let type = "start"
    let snapshot: NativeTaskPlainJSON?
    let toolResults: [NativeTaskGenerationMessage]
    let systemPrompt: String
    let prompt: String
    let tools: [NativeToolSchema]
    let contextTokens: Int
    let outputTokens: Int
}

struct NativeDSHModelRequest: Decodable, Sendable {
    let id: String
    let messages: [NativeTaskGenerationMessage]
    let tools: [NativeToolSchema]?
    let toolChoice: String?
    let purpose: String?
}

struct NativeDSHModelResult: Encodable, Sendable {
    let type = "model_result"
    let id: String
    let content: String
    let tool_calls: [NativeTaskGenerationToolCall]
    let finish_reason: String
}

struct NativeDSHBoundary: Decodable, Sendable {
    let type: String
    let snapshot: NativeTaskPlainJSON
    let toolCalls: [NativeTaskGenerationToolCall]?
    let content: String?
}

final class NativeDSHOrdinal: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
}

enum NativeDSHWorker {
    static let assumedContextTokens = 131_072
    static let unavailableMessage = "Some Tandem files are missing or damaged. Reinstall Tandem, then start this work again."
    static let stoppedMessage = "This work stopped before finishing. Earlier confirmed changes are saved."
    static let cutShortMessage = "The model's answer was cut off before it finished, so this work stopped. Earlier confirmed changes are saved."
    static let emptyMessage = "The model's answer came back empty, so this work stopped. Earlier confirmed changes are saved."
    static let reportLimitMessage = "The finished report was too large to save, so this work stopped. Earlier confirmed changes are saved."
    static let outputLimitMessage = "Max output tokens in Settings is larger than this model can hold, so this work didn't start. Lower it or clear it in the model's profile, then start the work again."
    static let notFinishedReason = "not_finished"
    static let failureReasons = ["unavailable": "execution_unavailable", "response_cut_short": "reply_cut_short",
                                 "response_empty": "reply_empty", "report_limit": "report_too_large", "output_limit": "output_limit_too_large"]
    static let failureMessages = ["execution_unavailable": unavailableMessage, "execution_failed": stoppedMessage, "reply_cut_short": cutShortMessage,
                                  "reply_empty": emptyMessage, "report_too_large": reportLimitMessage, "output_limit_too_large": outputLimitMessage]
    typealias Driver = @Sendable (Data, @escaping @Sendable (Data) async throws -> Data) async throws -> Data

    static func generationAttempt(_ attempt: String, nonce: String) -> String {
        SHA256.hash(data: Data((attempt + "|" + nonce).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func containsUnexecutedCall(_ content: String) -> Bool {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.hasPrefix("<tool_call>") || text.hasPrefix("<tool_calls>")
    }

    static func failed(_ checkpoint: inout NativeCompanionCheckpoint, _ failure: NativeDSHFailure) throws -> NativeTaskStepResult {
        if AppLocations.isHeadless { print("DSH diagnostic: \(failure.code)") }
        let reason = failureReasons[failure.code] ?? "execution_failed"
        checkpoint.failureReason = reason
        return try NativeCompanionWorker.fail(&checkpoint, code: "worker_error", message: failureMessages[reason] ?? stoppedMessage)
    }

    static func notFinishedLine(_ effects: [NativeCompanionEffectNote]) -> String {
        NativeCompanionWorker.notRunLine(effects) ?? NativeCompanionWorker.stoppedShortFallback
    }

    static func unfinished(_ result: NativeTaskStepResult) throws -> NativeTaskStepResult {
        guard result.state == .completed else { return result }
        var checkpoint = try restored(result.checkpoint)
        checkpoint.failureReason = notFinishedReason
        var changed = result
        changed.state = .failed
        changed.event = "failed"
        changed.checkpoint = try checkpoint.encoded()
        changed.data = try NativeTaskStore.canonical(["message": notFinishedLine(checkpoint.effects), "reason": "worker_error"])
        return changed
    }

    static func close(_ run: NativeCompanionRun, _ checkpoint: inout NativeCompanionCheckpoint, text: String, correction: String? = nil) async throws -> NativeTaskStepResult {
        do {
            return try unfinished(try await run.conclude(&checkpoint, text: text, correction: correction))
        } catch let failure as NativeDSHFailure {
            return try failed(&checkpoint, failure)
        }
    }

    static func unapproved(_ pending: NativeCompanionPending, _ environment: NativeCompanionWorkerEnvironment) throws -> Bool {
        guard pending.kind == "approval", let digest = pending.digest, let record = try environment.ledger.record(digest: digest) else { return false }
        return [.proposed, .declined, .expired].contains(record.state)
    }

    static func answerOutstanding(_ run: NativeCompanionRun, _ checkpoint: inout NativeCompanionCheckpoint) async throws -> NativeTaskStepResult? {
        for call in checkpoint.outstandingCalls {
            if checkpoint.finishing == true {
                checkpoint.answer(call, NativeCompanionWorker.message(NativeCompanionWorker.finishingNotRun))
                continue
            }
            if run.heldProbe() { return try run.progress(checkpoint) }
            if let paused = try await run.execute(call, &checkpoint) { return paused }
        }
        return nil
    }

    static func current(_ messages: [NativeTaskGenerationMessage], opening: String, fresh: String, previous: String? = nil, passThrough: Bool = false,
                        tools: [NativeToolSchema]?, contextTokens: Int, outputTokens: Int) throws -> [NativeTaskGenerationMessage] {
        guard let index = messages.firstIndex(where: { $0.role == "system" }),
              let range = messages[index].content.range(of: opening) ?? previous.flatMap({ messages[index].content.range(of: $0) }) else {
            if passThrough { return messages }
            throw NativeDSHFailure(code: "protocol")
        }
        var result = messages
        if messages[index].content[range] != fresh {
            var content = messages[index].content
            content.replaceSubrange(range, with: fresh)
            result[index] = NativeTaskGenerationMessage(role: "system", content: content, toolCalls: messages[index].toolCalls, toolCallID: messages[index].toolCallID)
        }
        guard fresh.contains(NativeRulePrompt.header) else { return result }
        guard requestTokens(result, tools: tools) <= contextTokens - outputTokens else {
            throw NativeTaskGenerationFailure(code: NativeRulePrompt.tooLargeCode)
        }
        return result
    }

    static let runtimeCharactersPerToken = 4

    static let runtimeFramingTokens = 4

    static func runtimeTokens(_ characters: Int) -> Int {
        (characters + runtimeCharactersPerToken - 1) / runtimeCharactersPerToken
    }

    static func requestTokens(_ messages: [NativeTaskGenerationMessage], tools: [NativeToolSchema]?) -> Int {
        let framing = runtimeFramingTokens
        let text = messages.reduce(0) { total, message in
            if message.role == "system" {
                return total + (message.content.isEmpty ? 0 : runtimeTokens(message.content.utf16.count) + framing)
            }
            let body = message.content.isEmpty ? 0 : runtimeTokens(message.content.utf16.count) + framing
            let calls = (message.toolCalls ?? []).reduce(0) { $0 + runtimeTokens($1.name.utf16.count) + runtimeTokens($1.arguments.utf16.count) + framing }
            return total + body + calls + framing
        }
        guard let tools, !tools.isEmpty else { return text }
        let schema = (try? nativeTaskEncoded(tools).count) ?? 0
        return text + runtimeTokens(schema) + framing
    }

    static func defaultOutputTokens(contextTokens: Int?) -> Int {
        min(65536, max(1, (contextTokens ?? 131072) / 2))
    }

    static func drive(_ request: Data, model: @escaping @Sendable (Data) async throws -> Data) async throws -> Data {
        let paths: (executable: URL, script: URL)
        do { paths = try NativeDSHRuntimePaths.resolve() }
        catch { throw NativeDSHFailure(code: "unavailable") }
        return try await NativeDSHProcess().run(request, executable: paths.executable, script: paths.script, model: model)
    }

    static func restored(_ data: Data) throws -> NativeCompanionCheckpoint {
        if try NativeTaskStore.object(data).isEmpty { return NativeCompanionCheckpoint() }
        return try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: data)
    }

    static func make(exchange: NativeTaskGenerationExchange, environment: NativeCompanionWorkerEnvironment) -> NativeTaskWorker {
        NativeTaskWorker(timeoutSeconds: NativeCompanionWorker.stepTimeoutSeconds) { task in
            let checkpoint = try restored(task.checkpoint)
            if checkpoint.dsh != true, !checkpoint.transcript.isEmpty || checkpoint.pending != nil || checkpoint.rounds > 0 {
                return try await NativeCompanionWorker.make(exchange: exchange, environment: environment).step(task)
            }
            return try await step(task, environment: environment) { phase, attempt, ordinal, messages, tools, choice in
                guard let binding = try JSONDecoder().decode(NativeResearchTaskPayload.self, from: task.payload).nativeBinding else {
                    throw NativeTaskExecutorUnavailable()
                }
                return try await exchange.completeTurn(task: task, binding: binding, phase: phase, attempt: attempt,
                    ordinal: ordinal, messages: messages, tools: tools, toolChoice: tools == nil ? nil : choice)
            }
        }
    }

    static func step(_ task: NativeTaskRecord, environment: NativeCompanionWorkerEnvironment,
                     driver: @escaping Driver = drive, model: @escaping NativeCompanionWorker.Model) async throws -> NativeTaskStepResult {
        try await NativeToolCallContext.$instructionHolder.withValue(nil) {
            try await unbound(task, environment: environment, driver: driver, model: model)
        }
    }

    private static func unbound(_ task: NativeTaskRecord, environment: NativeCompanionWorkerEnvironment,
                                driver: @escaping Driver, model: @escaping NativeCompanionWorker.Model) async throws -> NativeTaskStepResult {
        let payload = try JSONDecoder().decode(NativeResearchTaskPayload.self, from: task.payload)
        guard let dot = payload.dot else { return .failed(checkpoint: task.checkpoint, reason: "worker_error") }
        var checkpoint = try restored(task.checkpoint)
        checkpoint.dsh = true
        _ = try environment.ledger.abandonAdmitted(taskID: task.id)
        if let held = try await NativeCompanionWorker.held(dot, environment: environment, &checkpoint) { return held }
        guard let context = await environment.context(dot.mode) else {
            return try NativeCompanionWorker.fail(&checkpoint, code: "companion_missing", message: "The conversation is unavailable, so this work stopped.")
        }
        if let thread = checkpoint.threadID, thread != context.threadID {
            return try NativeCompanionWorker.fail(&checkpoint, code: "companion_reset", message: "The conversation started over, so this work stopped.")
        }
        checkpoint.threadID = context.threadID
        checkpoint.nativeUnavailable = nil
        if checkpoint.sources == nil { checkpoint.sources = dot.carried?.sources }
        let modelAttempt = checkpoint.dshAttempt ?? "initial"
        let wrappedModel: NativeCompanionWorker.Model = { phase, attempt, ordinal, messages, tools, choice in
            environment.modelRequested?(messages)
            let completion = try await model(phase, generationAttempt(attempt, nonce: modelAttempt), ordinal, messages, tools, choice)
            environment.modelObserved?(messages, completion)
            return completion
        }
        let run = NativeCompanionRun(task: task, dot: dot, context: context, environment: environment, model: wrappedModel)
        let prior = checkpoint
        do {
            if let pending = checkpoint.pending {
                checkpoint.pending = nil
                let skipped = try checkpoint.finishing == true && unapproved(pending, environment)
                if !skipped, let result = try await run.resolve(pending, &checkpoint) {
                    return checkpoint.finishing == true ? try unfinished(result) : result
                }
            }
            if let result = try await run.reconcileUncertain(&checkpoint) { return result }
            if !checkpoint.outstandingCalls.isEmpty {
                if let result = try await answerOutstanding(run, &checkpoint) { return result }
                return try run.progress(checkpoint)
            }
            if checkpoint.finishing == true, prior.finishing != true { return try run.progress(checkpoint) }
            let closing = checkpoint.finishing == true
            let states = NativeDSHStateStore(database: environment.tasks.database)
            let snapshot = try checkpoint.dshRevision.map { try JSONDecoder().decode(NativeTaskPlainJSON.self, from: states.load($0, taskID: task.id)) }
            let contextTokens = payload.nativeBinding?.contextTokens ?? assumedContextTokens
            let outputTokens = payload.nativeBinding?.outputTokens ?? defaultOutputTokens(contextTokens: contextTokens)
            guard outputTokens < contextTokens else { throw NativeDSHFailure(code: "output_limit") }
            let offered = run.offered
            let startedAt = environment.now()
            let previous = checkpoint.dshOpening
            let stoppedOnRepairs = checkpoint.stoppedOnRepairs
            let opening = try run.systemPrompt(finishing: closing, stoppedOnRepairs: stoppedOnRepairs, now: startedAt)
            let start = NativeDSHStart(snapshot: snapshot,
                toolResults: checkpoint.transcript.filter { $0.role == "tool" },
                systemPrompt: opening,
                prompt: run.assignmentText(checkpoint),
                tools: offered, contextTokens: contextTokens, outputTokens: outputTokens)
            let round = checkpoint.rounds
            let attempt = checkpoint.attempt
            let ordinal = NativeDSHOrdinal()
            let data = try await driver(nativeTaskEncoded(start)) { raw in
                let request = try JSONDecoder().decode(NativeDSHModelRequest.self, from: raw)
                guard !request.id.isEmpty else { throw NativeDSHFailure(code: "protocol") }
                let tools = request.tools.flatMap { $0.isEmpty ? nil : $0 }
                if let tools {
                    guard tools == offered else { throw NativeDSHFailure(code: "tool_inventory") }
                }
                let compaction = request.purpose == "compaction"
                let fresh = try run.systemPrompt(finishing: closing, stoppedOnRepairs: stoppedOnRepairs, now: startedAt)
                let messages = try current(request.messages, opening: opening, fresh: fresh, previous: previous, passThrough: compaction,
                                           tools: tools, contextTokens: contextTokens, outputTokens: outputTokens)
                let prepare: @Sendable ([NativeTaskGenerationMessage]) throws -> [NativeTaskGenerationMessage] = { waited in
                    try current(waited, opening: fresh, fresh: try run.systemPrompt(finishing: closing, stoppedOnRepairs: stoppedOnRepairs, now: startedAt),
                                previous: previous, passThrough: true, tools: tools, contextTokens: contextTokens, outputTokens: outputTokens)
                }
                let result = try await NativeTaskRequestPreparation.$prepare.withValue(prepare) {
                    try await wrappedModel("work-\(round)", attempt, ordinal.next(), messages,
                        tools, tools == nil || closing ? "none" : request.toolChoice ?? "auto")
                }
                guard result.finishReason != "length" else { throw NativeDSHFailure(code: "response_cut_short") }
                guard ["stop", "tool_calls"].contains(result.finishReason) else { throw NativeDSHFailure(code: "incomplete") }
                return try nativeTaskEncoded(NativeDSHModelResult(id: request.id, content: result.content,
                    tool_calls: result.toolCalls, finish_reason: result.finishReason))
            }
            let boundary = try JSONDecoder().decode(NativeDSHBoundary.self, from: data)
            let calls = boundary.toolCalls ?? []
            guard calls.allSatisfy(NativeTaskGenerationJob.validCall), Set(calls.map(\.id)).count == calls.count,
                  calls.count <= 64 else { throw NativeDSHFailure(code: "protocol") }
            if boundary.type == "boundary" {
                guard !calls.isEmpty else { throw NativeDSHFailure(code: "protocol") }
                guard !closing else { throw NativeDSHFailure(code: "incomplete") }
            } else if boundary.type == "final" {
                guard calls.isEmpty else { throw NativeDSHFailure(code: "incomplete") }
                guard let content = boundary.content, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw NativeDSHFailure(code: "response_empty")
                }
                guard !containsUnexecutedCall(content) else { throw NativeDSHFailure(code: "incomplete") }
            } else { throw NativeDSHFailure(code: "protocol") }
            checkpoint.dshRevision = try states.save(nativeTaskEncoded(boundary.snapshot), task: task)
            checkpoint.dshOpening = opening
            checkpoint.rounds += 1
            checkpoint.automaticRetryRound = nil
            checkpoint.transcript = calls.isEmpty ? [] : [.init(role: "assistant", content: "", toolCalls: calls)]
            if let content = boundary.content, !content.isEmpty {
                checkpoint.note = NativeTaskNote(text: NativeCompanionWorker.cut(content, scalars: NativeCompanionWorker.noteScalars), at: environment.now().timeIntervalSince1970)
            }
            let reply = calls.isEmpty ? NativeOutputCheck.corrected(boundary.content ?? "", rules: environment.outputRules()) : ""
            if closing {
                return try await close(run, &checkpoint, text: reply, correction: try await run.correction(checkpoint, text: reply))
            }
            if boundary.type == "final" { return try await run.settle(&checkpoint, text: reply) }
            return try run.progress(checkpoint)
        } catch is CancellationError where run.heldProbe() {
            var paused = prior
            paused.dshAttempt = NativeCompanionCheckpoint.freshAttempt()
            paused.refusals = checkpoint.refusals
            var result = try run.progress(paused)
            result.keepsReply = prior.pending != nil
            return result
        } catch is NativeTaskExecutorUnavailable {
            checkpoint.nativeUnavailable = payload.nativeBinding?.id
            return NativeTaskStepResult(state: .blocked, checkpoint: try checkpoint.encoded(), event: "progress",
                data: try NativeTaskStore.canonical(["message": "Open Tandem with the saved model profile to continue this work."]))
        } catch let failure as NativeTaskGenerationFailure {
            if checkpoint.finishing == true, NativeTaskWorkerFailures.terminalCodes.contains(failure.code) {
                return try await close(run, &checkpoint, text: NativeCompanionWorker.unfinishedReport(checkpoint))
            }
            if checkpoint.finishing == true, NativeTaskWorkerFailures.unusableReplyCodes.contains(failure.code) {
                return try await close(run, &checkpoint, text: NativeCompanionWorker.fallbackReport(checkpoint))
            }
            if NativeTaskWorkerFailures.terminalCodes.contains(failure.code) {
                return try NativeCompanionWorker.fail(&checkpoint, code: failure.code,
                    message: NativeTaskWorkerFailures.terminalMessage(failure.code, work: "assignment"))
            }
            if NativeTaskWorkerFailures.retriesAutomatically(failure.code), checkpoint.automaticRetryRound != checkpoint.rounds {
                checkpoint.automaticRetryRound = checkpoint.rounds
                checkpoint.dshAttempt = NativeCompanionCheckpoint.freshAttempt()
                return try run.progress(checkpoint)
            }
            checkpoint.dshAttempt = NativeCompanionCheckpoint.freshAttempt()
            checkpoint.pending = NativeCompanionPending(kind: "retry")
            return try NativeCompanionWorker.decide(checkpoint, NativeTaskWorkerFailures.retryPrompt(NativeTaskWorkerFailures.pauseMessage(failure.code)), ["retry"])
        } catch let failure as NativeDSHFailure {
            if checkpoint.finishing == true, !["unavailable", "report_limit", "output_limit"].contains(failure.code) {
                return try await close(run, &checkpoint, text: NativeCompanionWorker.fallbackReport(checkpoint))
            }
            return try failed(&checkpoint, failure)
        }
    }
}
