import Foundation

extension SelfTest {
    @MainActor
    static func runNativeCompanionPromise() async throws {
        try await NativeCompanionPromiseFixture.run()
    }
}

@MainActor
enum NativeCompanionPromiseFixture {
    enum Way: String, CaseIterable, Sendable {
        case direct
        case dsh
    }

    nonisolated static let promise = "I'll check now."
    nonisolated static let answered = "There are 3 beds in the garden."
    nonisolated static let plain = "Yes, it's Tuesday."
    nonisolated static let assignment = "How many beds are in the garden?"
    nonisolated static let finished = "{\"finished\": false}"

    static let require = NativeTaskFixture.require

    static func run() async throws {
        try pinnedWords()
        try await sentToCompanion()
        try await laterHandOff()
        try await secondHandOff()
        try await writtenPieceThenLookup()
        for way in Way.allCases {
            try await promiseThenLookup(way)
            try await onlyPromises(way)
            try await plainAnswer(way)
            try await wrongOnce(way)
            try await usedTool(way)
            try await written(way)
            try await restart(way)
        }
        try oldCheckpoint()
        print("  companion promise OK (words, instructions, later hand-off, carry on, nothing done, plain answers, wrong once, written pieces, tools used, restart, old progress)")
    }

    nonisolated static func hasTool(_ messages: [NativeTaskGenerationMessage]) -> Bool {
        messages.contains { $0.role == "tool" }
    }

    nonisolated static func carried(_ messages: [NativeTaskGenerationMessage]) -> Bool {
        messages.contains { $0.role == "user" && $0.content.contains(NativeCompanionPromise.carryOnNote) }
    }

    static func harness(_ script: @escaping @Sendable ([NativeTaskGenerationMessage]) -> NativeTaskGenerationCompletion) throws -> NativeCompanionHarness {
        try NativeCompanionHarness(rules: [:], script: script)
    }

    static func step(_ harness: NativeCompanionHarness, _ way: Way) async throws -> NativeTaskRecord? {
        switch way {
        case .direct:
            return try await harness.step()
        case .dsh:
            let model = NativeHandedOffModel(harness.model, ordinals: true)
            return try await NativeDSHSelftest.handedOffStep(harness.environment, model, NativeHandedOffDriverLog()).record
        }
    }

    static func settle(_ harness: NativeCompanionHarness, _ way: Way) async throws -> (record: NativeTaskRecord, steps: Int) {
        for index in 0..<16 {
            guard let record = try await step(harness, way) else { continue }
            if record.state != .queued { return (record, index + 1) }
        }
        throw NativeTaskFixture.Failure.assertion("The work settles")
    }

    static func report(_ record: NativeTaskRecord) throws -> String {
        let object: [String: Any] = try record.result.map(NativeTaskStore.object) ?? [:]
        return object["report"] as? String ?? ""
    }

    static func delivered(_ harness: NativeCompanionHarness, _ record: NativeTaskRecord) throws -> Int {
        try harness.store.events(taskID: record.id, limit: 1000).filter { ["completed", "failed"].contains($0.kind) }.count
    }

    static func shown(_ record: NativeTaskRecord) throws -> (heading: String, line: String, message: String?) {
        let result: [String: Any] = try NativeTaskStore.object(record.result ?? Data())
        let checkpoint: [String: Any] = try NativeTaskStore.object(record.checkpoint)
        let reference = try OngoingWorkFixture.reference(conversationID: "promise", title: assignment, workerType: "companion",
                                                         state: record.state.rawValue, result: result, checkpoint: checkpoint)
        guard let snapshot = reference.snapshot else { throw NativeTaskFixture.Failure.assertion("The work has a snapshot") }
        let card = try NativeTaskProjection.display(reference: reference, snapshot: snapshot).card
        let message: Message? = NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: false)
        return (card.statusTitle, card.milestone, message?.text)
    }

    static func nothingShown(_ harness: NativeCompanionHarness, _ record: NativeTaskRecord, _ label: String) throws {
        let text: String = try report(record)
        let checkpoint = try NativeDSHWorker.restored(record.checkpoint)
        try require(record.state == .failed && text == NativeCompanionPromise.nothingDone
                    && checkpoint.failureReason == NativeCompanionPromise.nothingDoneReason,
                    "\(label): nothing done ends as not finished with the sentence as its report: \(record.state) \(text)")
        try require(try delivered(harness, record) == 1, "\(label): one result says nothing was done")
        let shown = try shown(record)
        try require(shown.message == NativeCompanionPromise.nothingDone, "\(label): the conversation gets exactly the sentence: \(shown.message ?? "-")")
        try require(shown.heading == "Couldn't finish" && shown.line == "I couldn't finish this.",
                    "\(label): the card reads as not finished: \(shown.heading) / \(shown.line)")
    }

    static func saved(_ record: NativeTaskRecord?) throws -> NativeCompanionCheckpoint {
        guard let record else { throw NativeTaskFixture.Failure.assertion("The step was saved") }
        return try NativeDSHWorker.restored(record.checkpoint)
    }

    static func pinnedWords() throws {
        let sentence = "Hand off everything the message asks for now, at the start of your reply: one call, or one call per separate request. There is no later turn. You can't start more once anything else has been looked up or done in this reply, or when the work's result comes in, so never say you'll do part of it afterwards."
        let later = "Nothing was started. Work can only be started before anything else has been looked up or done in this reply. Tell the person plainly that this part wasn't started, and don't say you'll do it next."
        try require(NativeTaskTools.everythingNow == sentence, "The hand-off sentence is pinned")
        let description: String = NativeTaskTools.generalDescription
        try require(description.contains(sentence) && !description.contains("Make one call per separate request"),
                    "The general description carries the whole-request sentence and drops the old one")
        let laterRound: String = NativeTaskTools.laterRound
        try require(laterRound == later, "A hand-off after something else ran says why nothing started")
        let ordered = "When one thing has to happen after another, put both in one piece of work, in order."
        try require(NativeTaskTools.inOrder == ordered && description.contains(ordered), "The description says how to hand off one thing after another")
        let saved = "Saved. If the message asks for anything this call didn't start, start that now, and never start the same thing twice. "
            + "Otherwise reply with one short first-person sentence saying what you'll do, then end your turn."
        try require(NativeTaskTools.startTheRest == saved, "The acknowledgement doesn't tell the model to stop while part of the message is unstarted")
        let plain = "Saved. Reply with one short first-person sentence saying what you'll do, then end your turn."
        let ends = "Once everything the message asks for has been handed off, give one short natural acknowledgment and end your turn."
        try require(NativeTaskTools.acknowledged == plain && description.contains(ends) && !description.contains("After it starts, give"),
                    "Outside the companion the plain acknowledgement stays, and the description ends the turn only once everything is handed off")
    }

    static func sentToCompanion() async throws {
        let ask = "Check the notes page and sort the seed packets by planting month."
        let harness = try CompanionAskedWorkFixture.harness { user, messages, _ in
            if CompanionAskedWorkTransport.answered(messages) { return CompanionAskedWorkTransport.say("I'll check the notes page.") }
            return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general("Check the notes page."),
                CompanionAskedWorkTransport.call(NativeTaskTools.toolName, ["worker_type": .string("general"), "objective": .string("Sort the user's seed packets."),
                                                                            "title": .string("Seed packets by month")])])
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        _ = try await CompanionAskedWorkFixture.send(harness, ask)
        let names = try CompanionAskedWorkFixture.references(harness).map { NativeTaskDelivery.workTitle($0, snapshot: $0.snapshot) }.sorted()
        try require(names == [String(ask.dropLast()), "Seed packets by month"], "Work keeps the title it was given, and without one it's named after the person's message: \(names)")
        let schema: NativeToolSchema? = CompanionAskedWorkFixture.offered(harness, user: ask)
        let description: String = schema?.description ?? ""
        try require(description.contains(NativeTaskTools.everythingNow), "The companion is told to hand off the whole message at once: \(description)")
    }

    static func laterHandOff() async throws {
        let ask = "Check the notes page."
        let harness = try CompanionAskedWorkFixture.harness { _, messages, _ in
            let start: Int = messages.lastIndex(where: { $0.role == "user" }) ?? 0
            let tools: Int = messages[start...].filter { $0.role == "tool" }.count
            switch tools {
            case 0: return CompanionAskedWorkTransport.hand([CompanionAskedWorkFixture.finishSetup()])
            case 1: return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general(CompanionAskedWorkFixture.seeds)])
            default: return CompanionAskedWorkTransport.say("The notes page asks for the seed packets to be sorted.")
            }
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, ask)
        let refused: String = CompanionAskedWorkFixture.results(answer).first ?? ""
        let started: Int = try harness.repository.taskReferences(conversationID: nil).count
        try require(refused.contains(NativeTaskTools.laterRound) && refused.contains("\"started\":false") && started == 0,
                    "A hand-off in a later step starts nothing and says why: \(refused)")
    }

    static func secondHandOff() async throws {
        let ask = "Send the seed order, and after that look up the shed's plant label count."
        let order = "Send the seed order."
        let count = "Look up the shed's plant label count."
        let harness = try CompanionAskedWorkFixture.harness { _, messages, _ in
            let start: Int = messages.lastIndex(where: { $0.role == "user" }) ?? 0
            let tools: Int = messages[start...].filter { $0.role == "tool" }.count
            switch tools {
            case 0: return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general(order)])
            case 1: return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general(count)])
            default: return CompanionAskedWorkTransport.say("I'll send the order and check the count.")
            }
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, ask)
        let results: [String] = CompanionAskedWorkFixture.results(answer)
        let references = try harness.repository.taskReferences(conversationID: nil)
        let objectives: Set<String> = Set(references.map(\.request.objective))
        let bothSaved: Bool = results.count == 2 && results.allSatisfy { $0.contains("\"started\":true") && $0.contains("start that now") }
        try require(bothSaved && objectives == [order, count],
                    "A second hand-off in the next step, after only a hand-off, starts too: \(results) \(objectives)")
        let places: [Int] = references.map { $0.origin.index ?? 0 }.sorted()
        try require(places == [0, 1], "The two pieces of work are saved as separate requests of the one message: \(places)")
    }

    static func writtenPieceThenLookup() async throws {
        let ask = "Write a planting guide and check the greenhouse temperature."
        let harness = try CompanionAskedWorkFixture.harness { _, messages, _ in
            if CompanionAskedWorkTransport.answered(messages) { return CompanionAskedWorkTransport.say("I'll write the guide.") }
            let piece: [String: NativeJSONValue] = ["worker_type": .string("document"), "objective": .string("Write a planting guide.")]
            return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.call(NativeTaskTools.toolName, piece)])
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, ask)
        let receipt: String = CompanionAskedWorkFixture.results(answer).first ?? ""
        try require(receipt.contains("\"started\":true") && receipt.contains("start that now"),
                    "In the companion a written piece's receipt also says to start the rest of the message: \(receipt)")
    }

    static func promiseThenLookup(_ way: Way) async throws {
        let harness = try harness { messages in
            if hasTool(messages) { return .text(answered) }
            if carried(messages) { return NativeCompanionScriptedModel.call("garden_status", "{}", id: "look-1") }
            return .text(promise)
        }
        harness.model.judge { .text(finished) }
        _ = try harness.create(assignment)
        let done = try await settle(harness, way)
        let text: String = try report(done.record)
        let requests: [[NativeTaskGenerationMessage]] = harness.model.allRequests
        try require(done.record.state == .completed && text.contains(answered) && !text.contains(promise),
                    "\(way.rawValue): a promise is carried on and the lookup's answer is delivered: \(text)")
        try require(requests.count == 3 && !carried(requests[0]) && carried(requests[1]) && harness.service.count("garden_status") == 1,
                    "\(way.rawValue): the next request carries the note and the lookup runs once: \(requests.count)")
        try require(harness.model.judgeCalls.count == 1, "\(way.rawValue): only the toolless promise is judged")
        try require(try delivered(harness, done.record) == 1, "\(way.rawValue): exactly one result is delivered")
    }

    static func onlyPromises(_ way: Way) async throws {
        let harness = try harness { _ in .text(promise) }
        harness.model.judge { .text(finished) }
        _ = try harness.create(assignment)
        let done = try await settle(harness, way)
        try nothingShown(harness, done.record, way.rawValue)
        try require(harness.model.callCount == 2 && harness.model.judgeCalls.count == 2,
                    "\(way.rawValue): the work is asked twice and no more: \(harness.model.callCount)")
        let judged: [String] = harness.model.judgeCalls.map { $0.phase + "|" + $0.attempt }
        try require(Set(judged).count == 2, "\(way.rawValue): the two judgements are separate requests: \(judged)")
        let kept: Int = harness.model.classifierCalls.count
        try require(kept == 0, "\(way.rawValue): nothing more is asked of the model once the second judgement is in: \(kept)")
    }

    static func plainAnswer(_ way: Way) async throws {
        let replies: [@Sendable () throws -> NativeTaskGenerationCompletion] = [
            { .text("{\"finished\": true}") },
            { .text("maybe") },
            { throw NativeChatClient.ClientError.http(500, "") }
        ]
        for (index, reply) in replies.enumerated() {
            let harness = try harness { _ in .text(plain) }
            harness.model.judge(reply)
            _ = try harness.create("What day is it?")
            let done = try await settle(harness, way)
            let text: String = try report(done.record)
            try require(done.record.state == .completed && text == plain && harness.model.callCount == 1,
                        "\(way.rawValue) \(index): a plain answer is delivered unchanged after one request: \(text)")
            try require(harness.model.judgeCalls.count == 1, "\(way.rawValue) \(index): a toolless reply is judged once")
        }
    }

    static func wrongOnce(_ way: Way) async throws {
        let harness = try harness { _ in .text(plain) }
        let judged = NativeChatRulesCounter()
        harness.model.judge {
            judged.hit()
            return .text(judged.count == 1 ? finished : "{\"finished\": true}")
        }
        _ = try harness.create("What day is it?")
        let done = try await settle(harness, way)
        let text: String = try report(done.record)
        let requests: [[NativeTaskGenerationMessage]] = harness.model.allRequests
        try require(done.record.state == .completed && text == plain && (try delivered(harness, done.record)) == 1,
                    "\(way.rawValue): a real answer wrongly judged once is still delivered unchanged: \(text)")
        try require(requests.count == 2 && carried(requests[1]) && harness.model.judgeCalls.count == 2,
                    "\(way.rawValue): the work runs once more with the note and is judged again: \(requests.count)")
    }

    static func written(_ way: Way) async throws {
        let long: String = String(repeating: "The north bed gets morning sun and the south bed stays shaded. ", count: 32).trimmingCharacters(in: .whitespaces)
        let headed: String = "# Plan\n\nI'll water the north bed."
        for reply in [long, headed] {
            let harness = try harness { _ in .text(reply) }
            harness.model.judge { .text(finished) }
            _ = try harness.create("Write a watering plan for the garden.")
            let done = try await settle(harness, way)
            let text: String = try report(done.record)
            let unchanged: Bool = text == reply && harness.model.callCount == 1
            try require(done.record.state == .completed && unchanged && harness.model.judgeCalls.isEmpty,
                        "\(way.rawValue): a written piece is delivered unchanged and never judged: \(text.prefix(80))")
        }
    }

    static func usedTool(_ way: Way) async throws {
        let harness = try harness { messages in
            hasTool(messages) ? .text(promise) : NativeCompanionScriptedModel.call("garden_status", "{}", id: "look-1")
        }
        harness.model.judge { .text(finished) }
        _ = try harness.create(assignment)
        let done = try await settle(harness, way)
        let text: String = try report(done.record)
        try require(done.record.state == .completed && text == promise && harness.model.judgeCalls.isEmpty,
                    "\(way.rawValue): work that used a tool is never judged: \(text)")
    }

    static func restart(_ way: Way) async throws {
        let harness = try harness { _ in .text(promise) }
        harness.model.judge { .text(finished) }
        _ = try harness.create(assignment)
        let first = try await step(harness, way)
        let checkpoint = try saved(first)
        let fresh: Bool = checkpoint.transcript.isEmpty && checkpoint.dshRevision == nil
        try require(first?.state == .queued && checkpoint.carriedOn == true && fresh && first?.result == nil,
                    "\(way.rawValue): the carry-on is saved and nothing is delivered yet")
        if way == .dsh { try require(checkpoint.dsh == true, "The carry-on stays on the same way") }
        let decoded = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: try checkpoint.encoded())
        try require(decoded.carriedOn == true, "\(way.rawValue): the carry-on survives a restart")
        let done = try await settle(harness, way)
        try nothingShown(harness, done.record, way.rawValue + " restart")
        try require(harness.model.callCount == 2 && harness.model.judgeCalls.count == 2,
                    "\(way.rawValue): after a restart there is still only one carry-on: \(harness.model.callCount)")
    }

    static func oldCheckpoint() throws {
        var checkpoint = NativeCompanionCheckpoint()
        checkpoint.carriedOn = true
        checkpoint.rounds = 2
        var object: [String: Any] = try NativeTaskStore.object(try checkpoint.encoded())
        try require(object["carriedOn"] != nil, "The carry-on is written into saved progress")
        object.removeValue(forKey: "carriedOn")
        let old = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: old)
        try require(decoded.carriedOn == nil && decoded.rounds == 2, "Saved progress from before the carry-on still reads")
    }
}
