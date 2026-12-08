import Foundation
import GRDB

final class NativePresenceLapseLog: @unchecked Sendable {
    private let lock = NSLock()
    private var answers = 0
    private var turnEnd: ContinuousClock.Instant?
    private var askedAt: [Double] = []

    var answered: Int { lock.withLock { answers } }
    var gaps: [Double] { lock.withLock { askedAt } }

    func answer() { lock.withLock { answers += 1 } }
    func turnEnded() { lock.withLock { turnEnd = .now } }
    func asked() {
        lock.withLock {
            if let turnEnd { askedAt.append(nativeTaskSeconds(turnEnd.duration(to: .now))) }
        }
    }
}

@MainActor
enum NativeTaskPresenceLapseSelftest {
    struct Observed: CustomStringConvertible {
        let turnSeconds: Double
        let records: [NativePermissionCheckRecord]
        let state: NativeTaskState?
        let ran: Int
        let answered: Int
        let ledger: [String]
        let askedGaps: [Double]

        var asked: NativePermissionCheckRecord? { records.first { $0.question == .asked } }

        var description: String {
            let shown = records.map { record -> String in
                let outcome: String
                switch record.outcome {
                case .cancelled: outcome = "cancelled"
                case .source(.model): outcome = "model"
                case .source(.remembered): outcome = "remembered"
                case .source(.failed(let failure)): outcome = "failed " + failure.rawValue
                }
                return "\(record.question.rawValue) \(outcome) reply \((record.reply ?? "").count) chars \(String(format: "%.4f", record.seconds)) s"
            }
            return "turn \(turnSeconds) s, final state \(state.map { "\($0)" } ?? "none"), ran \(ran), questions answered by the model stub \(answered), "
                + "seconds from the turn result to each asked record \(askedGaps.map { String(format: "%.3f", $0) }), "
                + "ledger \(ledger), checks \(shown)"
        }
    }

    static func run() async throws {
        let control = try await observe(turnSeconds: 0.4)
        print("  presence lapse control: \(control)")
        let slow = try await observe(turnSeconds: 3.3)
        print("  presence lapse slow: \(slow)")
        try require(authorized(control), "With a quick turn the question is asked and answered and the send runs with no card: \(control)")
        try require(authorized(slow), "With a turn longer than the presence window the question is still asked and answered and the send runs with no card: \(slow)")
        print("  presence lapse OK (quick turn, turn longer than the presence window)")
    }

    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion(message) }
    }

    static func authorized(_ observed: Observed) -> Bool {
        guard let asked = observed.asked, asked.source == .model, !(asked.reply ?? "").isEmpty else { return false }
        return observed.state == .completed && observed.ran == 1 && observed.answered >= 1 && observed.ledger == ["completed"]
    }

    static func observe(turnSeconds: Double) async throws -> Observed {
        let chat = try NativeInstructionSpentFixture.chat()
        let sink = NativePermissionCheckSink()
        sink.start()
        var made = NativeInstructionSpentFixture.environment(chat, tools: [NativeInstructionSpentFixture.device(chat.device)])
        let log = NativePresenceLapseLog()
        made.checkRecorded = { record in
            if record.question == .asked { log.asked() }
            sink.note(record)
        }
        let environment = made
        let harness = try NativeTaskEngineHarness.makeTurns(repository: chat.repository, counter: NativeTaskEngineCounter(),
            workers: { exchange in ["companion": NativeCompanionWorker.make(exchange: exchange, environment: environment)] }) { job in
                let first = job.messages.first?.content ?? ""
                if first == NativeCompanionShape.classifierPrompt { return .text("{\"keep\": false}") }
                if first == NativeReplyMatch.claimPrompt { return .text("{\"claims\": false}") }
                if first == NativeRequestAuthorizer.systemPrompt {
                    log.answer()
                    return .text(NativeInstructionSpentFixture.yes)
                }
                if job.tools == nil {
                    let plain = job.messages.map { NativeChatMessage(role: $0.role, content: $0.content) }
                    if NativeRequestAuthorizer.asksRestrictions(plain) { return .text(NativeRequestAuthorizer.noRestrictions) }
                    return .text(NativeRequestAuthorizer.refusalCheckReply(.notRuledOut))
                }
                if job.messages.contains(where: { $0.role == "tool" }) { return .text("Done.") }
                try await Task.sleep(for: .seconds(turnSeconds))
                log.turnEnded()
                return NativeTaskGenerationCompletion(content: "", toolCalls: [NativeTaskGenerationToolCall(id: "call-1",
                    name: NativeInstructionSpentFixture.toolName, arguments: NativeInstructionSpentFixture.argumentsJSON)], finishReason: "tool_calls")
            }
        try await harness.engine.start()
        let tracker = harness.tracker
        let broker = harness.broker
        let service = harness.service
        let loops = [
            Task { while !Task.isCancelled { await tracker.tick(); try? await Task.sleep(for: .milliseconds(250)) } },
            Task { while !Task.isCancelled { await broker.poll(); try? await Task.sleep(for: .milliseconds(250)) } },
            Task { while !Task.isCancelled { await service.recoverPending(); try? await Task.sleep(for: .seconds(1)) } },
        ]
        let origin = NativeTaskOrigin(conversationID: chat.turn.conversationID, userMessageID: chat.turn.userMessageID,
                                      assistantMessageID: chat.turn.assistantMessageID, index: 1)
        let dot = try NativeCompanionTaskPayload(assignment: NativeInstructionSpentFixture.typed, mode: "manual", said: NativeInstructionSpentFixture.typed)
        let reference = try await harness.service.submit(origin: origin, request: try NativeResearchTaskRequest(dot: dot), profile: harness.profile)
        var remote: String?
        var state: NativeTaskState?
        let deadline = ContinuousClock.now.advanced(by: .seconds(40))
        while ContinuousClock.now < deadline {
            if remote == nil { remote = try chat.repository.taskReference(id: reference.id)?.remoteTaskID }
            if let remote {
                let current = try harness.engine.store.get(remote).state
                state = current
                if [.completed, .failed, .needsDecision, .canceled].contains(current) { break }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        loops.forEach { $0.cancel() }
        await harness.stop()
        sink.stop()
        let ledger = try remote.map { try environment.ledger.records(taskID: $0).map(\.state.rawValue) } ?? []
        return Observed(turnSeconds: turnSeconds, records: sink.records, state: state, ran: chat.device.count, answered: log.answered,
                        ledger: ledger, askedGaps: log.gaps)
    }
}
