import Foundation

enum NativeCompanionPromise {
    static let judgeAttempt = "-promise"
    static let judgeSeconds: Double = 60
    static let nothingDoneReason = "nothing_done"

    static let judgePrompt = "You are given an assignment and the reply that ended the work on it. No tool was used. Decide whether the reply is an outcome the person can use: an answer, the thing asked for, a question back to them, or a plain statement that it can't or won't be done. A reply that only says what is about to be done is not. Reply with only JSON: {\"finished\": true} or {\"finished\": false}."

    static let carryOnNote = "Your last reply said what you were going to do and then ended, so nothing has been done yet. Do it now with your tools. If it can't be done, say plainly that it wasn't done and why."

    static let noToolNote = "Your last reply ended the work without using a tool, so nothing has been looked up or done yet. If the assignment needs a tool, use it now. If it can't be done, say plainly that it wasn't done and why."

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

    static func undone(_ result: NativeTaskStepResult, text: String) throws -> NativeTaskStepResult {
        guard result.state == .completed else { return result }
        var checkpoint = try NativeDSHWorker.restored(result.checkpoint)
        checkpoint.failureReason = nothingDoneReason
        var changed = result
        changed.state = .failed
        changed.event = "failed"
        changed.checkpoint = try checkpoint.encoded()
        changed.data = try NativeTaskStore.canonical(["message": text, "reason": "worker_error"])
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

    let assignment: String
    let judge: NativeRequestAuthorizer.Transport
    var choices: [NativeActionClass: NativeRuleChoice] = [:]
    var startsWork = true
    var settle: @Sendable (String?) async -> Void = { _ in }
    var kept: @Sendable () async -> String? = { nil }
    var askFirstSaved: @Sendable () async -> [NativeActionClass] = { [] }
    var earlier: [String] = []
    var saidEarlier: [String] = []

    var workNote: String { NativeCompanionClaim.workCarryOn(earlier) }

    func unchanged(_ rule: NativeActionClass?, kept: String?) -> String {
        NativeCompanionClaim.unchanged(rule, choice: rule.flatMap { choices[$0] }, kept: kept)
    }

    func unchangedNote(_ rule: NativeActionClass?) -> String {
        NativeCompanionClaim.unchangedNote(rule, choice: rule.flatMap { choices[$0] })
    }

    static func holdsDocument(_ reply: String) -> Bool { !Artifact.parse(reply).artifacts.isEmpty }

    func verdict(_ reply: String, kept: String? = nil) async throws -> Verdict {
        try await placed(reply, kept: kept).verdict
    }

    func placed(_ reply: String, kept: String? = nil) async throws -> (verdict: Verdict, place: NativeCompanionClaim.Place?) {
        if let kept {
            let judged: Verdict = try await asked(NativeCompanionClaim.keptMessages(kept: kept, reply: reply)).map(NativeCompanionClaim.parseKept) ?? .unknown
            return (judged, nil)
        }
        let saved = NativeCompanionClaim.savedFromMessage(await askFirstSaved())
        guard let claimed = try await asked(NativeCompanionClaim.messages(said: assignment, reply: reply, earlier: earlier, saidEarlier: saidEarlier,
                                                                          saved: saved)).flatMap(NativeCompanionClaim.parse) else { return (.unknown, nil) }
        switch claimed.kind {
        case .outcome: return (.finished, nil)
        case .promise: return (.promise, claimed.place)
        case .work: return (.work, nil)
        case .change:
            if let rule = claimed.rule, rule != .otherChanges { return (.change(rule), nil) }
            switch try await asked(NativeCompanionClaim.aboutMessages(reply: reply)).flatMap(NativeCompanionClaim.parseAbout) {
            case .preference?: return (.unsavedPreference, nil)
            case .removal?: return (.unremovedPreference, nil)
            case .other?, nil: return (.change(claimed.rule), nil)
            }
        }
    }

    func asked(_ messages: [NativeChatMessage]) async throws -> String? {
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

    func carryOn(_ checkpoint: inout NativeCompanionCheckpoint) throws -> NativeTaskStepResult {
        checkpoint.carriedOn = true
        checkpoint.transcript = []
        checkpoint.dshRevision = nil
        return try progress(checkpoint)
    }

    func undone(_ checkpoint: inout NativeCompanionCheckpoint, text: String) async throws -> NativeTaskStepResult {
        checkpoint.keep = false
        return try NativeCompanionPromise.undone(try await conclude(&checkpoint, text: text), text: text)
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
        guard untouched(checkpoint), NativeCompanionShape.decide(keep: false, text: text) == NativeCompanionShape.answer else {
            return try await conclude(&checkpoint, text: text, correction: try await correction(checkpoint, text: text))
        }
        if origin.unattended {
            guard !offered.isEmpty, try await promised(checkpoint, text: text) else {
                return try await conclude(&checkpoint, text: text, correction: try await correction(checkpoint, text: text))
            }
            return checkpoint.carriedOn == true ? try await undone(&checkpoint, text: text) : try carryOn(&checkpoint)
        }
        checkpoint.note = nil
        if checkpoint.carriedOn != true, !offered.isEmpty { return try carryOn(&checkpoint) }
        return try await conclude(&checkpoint, text: text, correction: try await correction(checkpoint, text: text), usedNoTool: true)
    }
}

final class NativeReceivedText: @unchecked Sendable {
    private let lock = NSLock()
    private var latest = ""
    var text: String { lock.withLock { latest } }
    func set(_ text: String) { lock.withLock { latest = text } }
}
