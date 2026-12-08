import Foundation

enum NativeCompanionPromise {
    static let judgeAttempt = "-promise"
    static let judgeSeconds: Double = 60
    static let nothingDoneReason = "nothing_done"

    static let judgePrompt = "You are given an assignment and the reply that ended the work on it. No tool was used. Decide whether the reply is an outcome the person can use: an answer, the thing asked for, a question back to them, or a plain statement that it can't or won't be done. A reply that only says what is about to be done is not. Reply with only JSON: {\"finished\": true} or {\"finished\": false}."

    static let carryOnNote = "Your last reply said what you were going to do and then ended, so nothing has been done yet. Do it now with your tools. If it can't be done, say plainly that it wasn't done and why."

    static let noToolNote = "Your last reply ended the work without using a tool, so nothing has been looked up or done yet. If the assignment needs a tool, use it now. If it can't be done, say plainly that it wasn't done and why."

    static let nothingDone = "I didn't get to this. Nothing was looked up or changed. Ask me again and I'll try once more."

    static func judgeMessages(assignment: String, reply: String) -> [NativeTaskGenerationMessage] {
        [NativeTaskGenerationMessage(role: "system", content: judgePrompt),
         NativeTaskGenerationMessage(role: "user", content: "Assignment:\n" + assignment + "\n\nReply:\n" + reply)]
    }

    static func parse(_ reply: String) -> Bool? {
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let decoded = try? JSONDecoder().decode([String: Bool].self, from: Data(trimmed.utf8)),
              decoded.count == 1, let finished = decoded["finished"] else { return nil }
        return finished
    }

    static let nothingHappened = "Nothing was looked up or changed."

    static func undone(_ result: NativeTaskStepResult, message: String = nothingDone) throws -> NativeTaskStepResult {
        guard result.state == .completed else { return result }
        var checkpoint = try NativeDSHWorker.restored(result.checkpoint)
        checkpoint.failureReason = nothingDoneReason
        var changed = result
        changed.state = .failed
        changed.event = "failed"
        changed.checkpoint = try checkpoint.encoded()
        changed.data = try NativeTaskStore.canonical(["message": message, "reason": "worker_error"])
        return changed
    }

    static func note(_ checkpoint: NativeCompanionCheckpoint, unattended: Bool) -> String {
        checkpoint.carriedOn == true ? "\n\n" + (unattended ? carryOnNote : noToolNote) : ""
    }
}

struct NativeCompanionPromiseCheck: Sendable {
    enum Verdict: Equatable, Sendable {
        case promise
        case finished
        case unknown
        case work
        case change(NativeActionClass?)
        case denied
        case unsavedPreference
        case unremovedPreference
    }

    static let unjudgedLine = "Nothing was started."

    let assignment: String
    let judge: NativeRequestAuthorizer.Transport
    var choices: [NativeActionClass: NativeRuleChoice] = [:]
    var startsWork = true
    var settle: @Sendable (String?) async -> Void = { _ in }
    var kept: @Sendable () async -> String? = { nil }

    func unchanged(_ rule: NativeActionClass?, kept: String?) -> String {
        NativeCompanionClaim.unchanged(rule, choice: rule.flatMap { choices[$0] }, kept: kept)
    }

    static func noted(_ content: String, kept: String? = nil) -> String {
        let line = kept.map { $0 + " " + unjudgedLine } ?? unjudgedLine
        let appended = content + "\n\n" + line
        let shown = VeraAsk.parse(Artifact.parse(appended).clean).clean
        guard shown.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(line) else { return line + "\n\n" + content }
        return appended
    }

    func verdict(_ reply: String, kept: String? = nil) async throws -> Verdict {
        if let kept {
            return try await asked(NativeCompanionClaim.keptMessages(kept: kept, reply: reply)).map(NativeCompanionClaim.parseKept) ?? .unknown
        }
        guard let claimed = try await asked(NativeCompanionClaim.messages(said: assignment, reply: reply)).flatMap(NativeCompanionClaim.parse) else { return .unknown }
        switch claimed.kind {
        case .outcome: return .finished
        case .promise: return .promise
        case .work: return .work
        case .change:
            if let rule = claimed.rule, rule != .otherChanges { return .change(rule) }
            switch try await asked(NativeCompanionClaim.aboutMessages(reply: reply)).flatMap(NativeCompanionClaim.parseAbout) {
            case .preference?: return .unsavedPreference
            case .removal?: return .unremovedPreference
            case .other?, nil: return .change(claimed.rule)
            }
        }
    }

    private func asked(_ messages: [NativeChatMessage]) async throws -> String? {
        let judge = judge
        do {
            return try await NativeInferenceDeadline.run(seconds: NativeCompanionPromise.judgeSeconds) { try await judge(messages) }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }
}

extension NativeCompanionRun {
    func untouched(_ checkpoint: NativeCompanionCheckpoint) -> Bool {
        guard checkpoint.finishing != true, checkpoint.calls == 0, checkpoint.effects.isEmpty, checkpoint.repairs == nil else { return false }
        return !checkpoint.transcript.contains { $0.role == "tool" }
    }

    func written(_ checkpoint: inout NativeCompanionCheckpoint, text: String) async throws -> Bool {
        guard NativeCompanionShape.decide(keep: false, text: text) == NativeCompanionShape.document else { return false }
        if checkpoint.keep == nil { checkpoint.keep = try await classify(checkpoint) }
        return checkpoint.keep == true
    }

    func carryOn(_ checkpoint: inout NativeCompanionCheckpoint) throws -> NativeTaskStepResult {
        checkpoint.carriedOn = true
        checkpoint.transcript = []
        checkpoint.dshRevision = nil
        return try progress(checkpoint)
    }

    func undone(_ checkpoint: inout NativeCompanionCheckpoint, line: String, reply: String? = nil) async throws -> NativeTaskStepResult {
        checkpoint.keep = false
        let text = [line, reply].compactMap { $0 }.joined(separator: "\n\n")
        return try NativeCompanionPromise.undone(try await conclude(&checkpoint, text: text), message: line)
    }

    func promised(_ checkpoint: NativeCompanionCheckpoint, text: String) async throws -> Bool {
        let phase = "work-\(checkpoint.rounds)"
        let attempt = checkpoint.attempt + NativeCompanionPromise.judgeAttempt
        let messages = NativeCompanionPromise.judgeMessages(assignment: dot.assignment, reply: text)
        let model = model
        do {
            let completion = try await NativeCompanionWorker.withDeadline(NativeCompanionPromise.judgeSeconds, stopped: stopProbe) {
                try await model(phase, attempt, 0, messages, nil, "none")
            }
            guard completion.toolCalls.isEmpty else { return false }
            return NativeCompanionPromise.parse(completion.content) == false
        } catch is CancellationError {
            throw CancellationError()
        } catch is NativeCompanionStopped {
            throw CancellationError()
        } catch {
            return false
        }
    }

    func settle(_ checkpoint: inout NativeCompanionCheckpoint, text: String) async throws -> NativeTaskStepResult {
        guard untouched(checkpoint) else { return try await conclude(&checkpoint, text: text) }
        if origin.unattended {
            guard !offered.isEmpty, NativeCompanionShape.decide(keep: false, text: text) == NativeCompanionShape.answer,
                  try await promised(checkpoint, text: text) else { return try await conclude(&checkpoint, text: text) }
            return checkpoint.carriedOn == true ? try await undone(&checkpoint, line: NativeCompanionPromise.nothingDone) : try carryOn(&checkpoint)
        }
        if try await written(&checkpoint, text: text) { return try await conclude(&checkpoint, text: text) }
        checkpoint.note = nil
        if checkpoint.carriedOn != true, !offered.isEmpty { return try carryOn(&checkpoint) }
        return try await undone(&checkpoint, line: NativeCompanionPromise.nothingHappened, reply: text)
    }
}
