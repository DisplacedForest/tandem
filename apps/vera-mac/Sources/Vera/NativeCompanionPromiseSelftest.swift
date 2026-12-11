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
    nonisolated static let schedule = "8D1C4A52-6E0B-4B7E-9E63-2F5B1D0A7C11"
    nonisolated static let refusal = "I can't reach the garden service, so I couldn't do this."
    nonisolated static let question = "Which garden do you mean?"
    nonisolated static let invented = "I checked the garden. There are 12 beds."

    static let require = NativeTaskFixture.require

    static func run() async throws {
        try pinnedWords()
        try await sentToCompanion()
        try await laterHandOff()
        try await secondHandOff()
        try await writtenPieceThenLookup()
        for way in Way.allCases {
            try await promiseThenLookup(way)
            for reply in [promise, refusal, question, invented, plain] { try await usesNoTool(way, reply) }
            try await noTools(way)
            try await usedTool(way)
            try await written(way)
            try await restart(way)
            try await scheduledPromiseThenLookup(way)
            try await scheduledOnlyPromises(way)
            try await scheduledPlainAnswer(way)
            try await scheduledWrongOnce(way)
            try await scheduledWritten(way)
            try await scheduledUsedTool(way)
            try await scheduledRestart(way)
        }
        try oldCheckpoint()
        print("  companion promise OK (words, instructions, later hand-off, carry on, work that used no tool, work with no tools, written pieces, tools used, restart, schedules as before, old progress)")
    }

    nonisolated static func hasTool(_ messages: [NativeTaskGenerationMessage]) -> Bool {
        messages.contains { $0.role == "tool" }
    }

    nonisolated static func carried(_ messages: [NativeTaskGenerationMessage]) -> Bool {
        messages.contains { $0.role == "user" && $0.content.contains(NativeCompanionPromise.noToolNote) }
    }

    nonisolated static func carriedPromise(_ messages: [NativeTaskGenerationMessage]) -> Bool {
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

    static func shown(_ record: NativeTaskRecord, scheduleChat: Bool = false) throws -> (card: NativeTaskCardPresentation, artifact: NativeResearchArtifact?, message: String?, phase: CompanionTalkPhase, finished: Bool) {
        let result: [String: Any] = try NativeTaskStore.object(record.result ?? Data())
        let checkpoint: [String: Any] = try NativeTaskStore.object(record.checkpoint)
        let reference = try OngoingWorkFixture.reference(conversationID: "promise", title: result["query"] as? String ?? assignment, workerType: "companion",
                                                         state: record.state.rawValue, result: result, checkpoint: checkpoint)
        guard let snapshot = reference.snapshot else { throw NativeTaskFixture.Failure.assertion("The work has a snapshot") }
        let (card, artifact) = try NativeTaskProjection.display(reference: reference, snapshot: snapshot)
        let message: Message? = NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: scheduleChat, scheduleChat: scheduleChat)
        return (card, artifact, message?.text, ChatStore.companionTalkPhase(card.status, snapshot: snapshot), message?.delivery?.finished == true)
    }

    static func deliveredMessage(_ record: NativeTaskRecord, scheduleChat: Bool = false) throws -> Message? {
        let result: [String: Any] = try NativeTaskStore.object(record.result ?? Data())
        let checkpoint: [String: Any] = try NativeTaskStore.object(record.checkpoint)
        let reference = try OngoingWorkFixture.reference(conversationID: "promise", title: result["query"] as? String ?? assignment, workerType: "companion",
                                                         state: record.state.rawValue, result: result, checkpoint: checkpoint)
        guard let snapshot = reference.snapshot else { return nil }
        return NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: scheduleChat, scheduleChat: scheduleChat)
    }

    static func nothingShown(_ harness: NativeCompanionHarness, _ record: NativeTaskRecord, _ label: String) throws {
        let text: String = try report(record)
        let checkpoint = try NativeDSHWorker.restored(record.checkpoint)
        try require(record.state == .failed && text == promise
                    && checkpoint.failureReason == NativeCompanionPromise.nothingDoneReason,
                    "\(label): nothing done ends as not finished with the model's own words as its report: \(record.state) \(text)")
        try require(try delivered(harness, record) == 1, "\(label): one result is delivered")
        let shown = try shown(record)
        let hidden = try deliveredMessage(record)
        try require(shown.message == "" && hidden.map(TranscriptVisibility.shows) == false
                    && hidden?.delivery?.unseen == NativeTaskProjection.couldNotFinish
                    && hidden?.delivery?.modelWords(shown: hidden?.text ?? "") == NativeTaskProjection.couldNotFinish,
                    "\(label): the companion thread gets no words written for it, and the model is told the work couldn't finish: \(shown.message ?? "-") \(hidden?.delivery?.unseen ?? "-")")
        let own = try Self.shown(record, scheduleChat: true)
        let ownMessage = try deliveredMessage(record, scheduleChat: true)
        try require(own.message == promise && ownMessage?.displayBlocks.isEmpty == true,
                    "\(label): the schedule's own chat gets exactly the model's words and no card: \(own.message ?? "-")")
        try require(shown.card.statusTitle == "Couldn't finish" && shown.card.milestone == NativeTaskProjection.couldNotFinish,
                    "\(label): the card reads as not finished with nothing more said: \(shown.card.statusTitle) / \(shown.card.milestone)")
        try require(shown.phase == .couldNotFinish && CompanionTalkCopy.reasons[NativeCompanionPromise.nothingDoneReason] == "it ended before anything was looked up or changed",
                    "\(label): the companion is told it couldn't finish and why: \(shown.phase.words)")
    }

    static func repliedShown(_ harness: NativeCompanionHarness, _ record: NativeTaskRecord, _ label: String, reply: String) throws {
        let text: String = try report(record)
        let checkpoint = try NativeDSHWorker.restored(record.checkpoint)
        try require(record.state == .completed && text == reply && checkpoint.failureReason == nil && checkpoint.note == nil,
                    "\(label): it ends with the reply and nothing added, and keeps no note of it: \(record.state) \(text) \(checkpoint.note?.text ?? "-")")
        try require(try delivered(harness, record) == 1, "\(label): one result is delivered")
        let shown = try shown(record)
        try require(shown.message == "**" + (shown.card.title) + "**\n\n" + reply && !shown.finished, "\(label): the conversation gets the title and the reply, nothing else: \(shown.message ?? "-")")
        try require(shown.card.statusTitle == "Replied" && shown.card.statusIcon == .chat && shown.card.listGlyph == .replied && shown.card.listState("Ready to open") == "Replied"
                    && shown.card.answer == reply && shown.card.milestone.isEmpty && shown.artifact == nil,
                    "\(label): the card and the list say it replied, with no checkmark, no failure and no document: \(shown.card.statusTitle) \(shown.card.answer ?? "-")")
        try require(shown.phase == .replied && shown.phase.words == "replied without looking anything up or changing anything" && !shown.phase.ongoing,
                    "\(label): the companion is told what it did: \(shown.phase.words)")
    }

    static func finishedShown(_ record: NativeTaskRecord, _ label: String, document: Bool) throws {
        let shown = try shown(record)
        try require(record.state == .completed && shown.phase == .finished && shown.finished && shown.card.completion == .done && (shown.artifact != nil) == document,
                    "\(label): it's finished as before: \(shown.card.statusTitle) \(shown.phase)")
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
                CompanionAskedWorkTransport.call(NativeTaskTools.toolName, ["worker_type": .string("general"), "objective": .string("Sort the user's seed packets."), NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument),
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
            let piece: [String: NativeJSONValue] = ["worker_type": .string("document"), "objective": .string("Write a planting guide."), NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)]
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
        _ = try harness.create(assignment)
        let done = try await settle(harness, way)
        let text: String = try report(done.record)
        let requests: [[NativeTaskGenerationMessage]] = harness.model.allRequests
        try require(done.record.state == .completed && text.contains(answered) && !text.contains(promise),
                    "\(way.rawValue): a promise is carried on and the lookup's answer is delivered: \(text)")
        try require(requests.count == 3 && !carried(requests[0]) && carried(requests[1]) && harness.service.count("garden_status") == 1,
                    "\(way.rawValue): the next request carries the note and the lookup runs once: \(requests.count)")
        try require(try delivered(harness, done.record) == 1, "\(way.rawValue): exactly one result is delivered")
    }

    static func usesNoTool(_ way: Way, _ reply: String) async throws {
        let harness = try harness { _ in .text(reply) }
        _ = try harness.create(assignment)
        let done = try await settle(harness, way)
        let label = way.rawValue + " " + reply
        try repliedShown(harness, done.record, label, reply: reply)
        let requests: [[NativeTaskGenerationMessage]] = harness.model.allRequests
        try require(requests.count == 2 && !carried(requests[0]) && carried(requests[1]) && harness.model.classifierCalls.count == 1 && harness.model.judgeCalls.isEmpty,
                    "\(label): it's asked once more with the note, and only the document question is asked, as for any result: \(requests.count) \(harness.model.classifierCalls)")
    }

    static func noTools(_ way: Way) async throws {
        var harness = try harness { _ in .text(refusal) }
        let thread = harness.thread
        harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread.current, tools: []) }
        _ = try harness.create(assignment)
        let done = try await settle(harness, way)
        try repliedShown(harness, done.record, way.rawValue + " no tools", reply: refusal)
        try require(harness.model.callCount == 1 && harness.model.allOffered.allSatisfy(\.isEmpty),
                    "\(way.rawValue): work that gets no tools isn't asked again: \(harness.model.callCount) \(harness.model.allOffered)")
    }

    static func written(_ way: Way) async throws {
        let long: String = String(repeating: "The north bed gets morning sun and the south bed stays shaded. ", count: 32).trimmingCharacters(in: .whitespaces)
        let headed: String = "# Plan\n\nWater the north bed first."
        let short = "Water the north bed on Monday."
        for reply in [long, headed, short] {
            for keep in [true, false] where keep || reply != short {
                let harness = try harness { _ in .text(reply) }
                harness.model.classifier { .text("```json\n{\"keep\": \(keep)}\n```") }
                _ = try harness.create("Write a watering plan for the garden.")
                let done = try await settle(harness, way)
                let label = "\(way.rawValue) \(keep) \(reply.prefix(20))"
                try finishedShown(done.record, label, document: true)
                let text: String = try report(done.record)
                try require(text == reply && harness.model.callCount == (reply == short ? 2 : 1), "\(label): what becomes a document is delivered unchanged: \(text.prefix(80))")
            }
        }
        let edge = String(repeating: "a", count: NativeCompanionShape.inlineLimit)
        let full = try harness { _ in .text(edge) }
        _ = try full.create(assignment)
        try repliedShown(full, try await settle(full, way).record, way.rawValue + " longest answer", reply: edge)
    }

    static func usedTool(_ way: Way) async throws {
        let harness = try harness { messages in
            hasTool(messages) ? .text(promise) : NativeCompanionScriptedModel.call("garden_status", "{}", id: "look-1")
        }
        _ = try harness.create(assignment)
        let done = try await settle(harness, way)
        let text: String = try report(done.record)
        try require(done.record.state == .completed && text == promise && harness.model.callCount == 2,
                    "\(way.rawValue): work that used a tool ends as before: \(text)")
        try finishedShown(done.record, way.rawValue + " used a tool", document: false)
    }

    static func restart(_ way: Way) async throws {
        let harness = try harness { _ in .text(promise) }
        _ = try harness.create(assignment)
        let first = try await step(harness, way)
        let checkpoint = try saved(first)
        let fresh: Bool = checkpoint.transcript.isEmpty && checkpoint.dshRevision == nil
        try require(first?.state == .queued && checkpoint.carriedOn == true && fresh && first?.result == nil,
                    "\(way.rawValue): the carry-on is saved and nothing is delivered yet")
        try require(checkpoint.note == nil, "\(way.rawValue): a reply that used no tool can't be posted as progress while the work tries again: \(checkpoint.note?.text ?? "-")")
        if way == .dsh { try require(checkpoint.dsh == true, "The carry-on stays on the same way") }
        let decoded = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: try checkpoint.encoded())
        try require(decoded.carriedOn == true, "\(way.rawValue): the carry-on survives a restart")
        let done = try await settle(harness, way)
        try repliedShown(harness, done.record, way.rawValue + " restart", reply: promise)
        try require(harness.model.callCount == 2,
                    "\(way.rawValue): after a restart there is still only one carry-on: \(harness.model.callCount)")
    }

    static func scheduledPromiseThenLookup(_ way: Way) async throws {
        let harness = try harness { messages in
            if hasTool(messages) { return .text(answered) }
            if carriedPromise(messages) { return NativeCompanionScriptedModel.call("garden_status", "{}", id: "look-1") }
            return .text(promise)
        }
        harness.model.judge { .text(finished) }
        _ = try harness.create(assignment, mode: "scheduled", scheduleID: schedule)
        let done = try await settle(harness, way)
        let text: String = try report(done.record)
        let requests: [[NativeTaskGenerationMessage]] = harness.model.allRequests
        try require(done.record.state == .completed && text.contains(answered) && !text.contains(promise),
                    "\(way.rawValue): a promise is carried on and the lookup's answer is delivered: \(text)")
        try require(requests.count == 3 && !carriedPromise(requests[0]) && carriedPromise(requests[1]) && harness.service.count("garden_status") == 1,
                    "\(way.rawValue): the next request carries the note and the lookup runs once: \(requests.count)")
        try require(harness.model.judgeCalls.count == 1, "\(way.rawValue): only the toolless promise is judged")
        try require(try delivered(harness, done.record) == 1, "\(way.rawValue): exactly one result is delivered")
    }

    static func scheduledOnlyPromises(_ way: Way) async throws {
        let unscheduled = try harness { _ in .text(promise) }
        unscheduled.model.judge { .text(finished) }
        _ = try unscheduled.create(assignment, mode: "proactive")
        let other = try await settle(unscheduled, way)
        let otherText: String = try report(other.record)
        let otherShown = try deliveredMessage(other.record)
        try require(other.record.state == .failed && otherText == promise && otherShown?.text == ""
                    && otherShown?.delivery?.unseen == NativeTaskProjection.couldNotFinish,
                    "\(way.rawValue): work that wasn't scheduled keeps the model's words in its report, and only the outcome reaches the model when it only promised: \(otherText)")
        let harness = try harness { _ in .text(promise) }
        harness.model.judge { .text(finished) }
        _ = try harness.create(assignment, mode: "scheduled", scheduleID: schedule)
        let done = try await settle(harness, way)
        try nothingShown(harness, done.record, "scheduled " + way.rawValue)
        try require(harness.model.callCount == 2 && harness.model.judgeCalls.count == 2,
                    "\(way.rawValue): the work is asked twice and no more: \(harness.model.callCount)")
        let judged: [String] = harness.model.judgeCalls.map { $0.phase + "|" + $0.attempt }
        try require(Set(judged).count == 2, "\(way.rawValue): the two judgements are separate requests: \(judged)")
        let kept: Int = harness.model.classifierCalls.count
        try require(kept == 0, "\(way.rawValue): nothing more is asked of the model once the second judgement is in: \(kept)")
    }

    static func scheduledPlainAnswer(_ way: Way) async throws {
        let replies: [@Sendable () throws -> NativeTaskGenerationCompletion] = [
            { .text("{\"finished\": true}") },
            { .text("maybe") },
            { throw NativeChatClient.ClientError.http(500, "") }
        ]
        for (index, reply) in replies.enumerated() {
            let harness = try harness { _ in .text(plain) }
            harness.model.judge(reply)
            _ = try harness.create("What day is it?", mode: "scheduled", scheduleID: schedule)
            let done = try await settle(harness, way)
            let text: String = try report(done.record)
            try require(done.record.state == .completed && text == plain && harness.model.callCount == 1,
                        "\(way.rawValue) \(index): a plain answer is delivered unchanged after one request: \(text)")
            try require(harness.model.judgeCalls.count == 1, "\(way.rawValue) \(index): a toolless reply is judged once")
        }
    }

    static func scheduledWrongOnce(_ way: Way) async throws {
        let harness = try harness { _ in .text(plain) }
        let judged = NativeChatRulesCounter()
        harness.model.judge {
            judged.hit()
            return .text(judged.count == 1 ? finished : "{\"finished\": true}")
        }
        _ = try harness.create("What day is it?", mode: "scheduled", scheduleID: schedule)
        let done = try await settle(harness, way)
        let text: String = try report(done.record)
        let requests: [[NativeTaskGenerationMessage]] = harness.model.allRequests
        try require(done.record.state == .completed && text == plain && (try delivered(harness, done.record)) == 1,
                    "\(way.rawValue): a real answer wrongly judged once is still delivered unchanged: \(text)")
        try require(requests.count == 2 && carriedPromise(requests[1]) && harness.model.judgeCalls.count == 2,
                    "\(way.rawValue): the work runs once more with the note and is judged again: \(requests.count)")
    }

    static func scheduledWritten(_ way: Way) async throws {
        let long: String = String(repeating: "The north bed gets morning sun and the south bed stays shaded. ", count: 32).trimmingCharacters(in: .whitespaces)
        let headed: String = "# Plan\n\nI'll water the north bed."
        for reply in [long, headed] {
            let harness = try harness { _ in .text(reply) }
            harness.model.judge { .text(finished) }
            _ = try harness.create("Write a watering plan for the garden.", mode: "scheduled", scheduleID: schedule)
            let done = try await settle(harness, way)
            let text: String = try report(done.record)
            let unchanged: Bool = text == reply && harness.model.callCount == 1
            try require(done.record.state == .completed && unchanged && harness.model.judgeCalls.isEmpty,
                        "\(way.rawValue): a written piece is delivered unchanged and never judged: \(text.prefix(80))")
        }
    }

    static func scheduledUsedTool(_ way: Way) async throws {
        let harness = try harness { messages in
            hasTool(messages) ? .text(promise) : NativeCompanionScriptedModel.call("garden_status", "{}", id: "look-1")
        }
        harness.model.judge { .text(finished) }
        _ = try harness.create(assignment, mode: "scheduled", scheduleID: schedule)
        let done = try await settle(harness, way)
        let text: String = try report(done.record)
        try require(done.record.state == .completed && text == promise && harness.model.judgeCalls.isEmpty,
                    "\(way.rawValue): work that used a tool is never judged: \(text)")
    }

    static func scheduledRestart(_ way: Way) async throws {
        let harness = try harness { _ in .text(promise) }
        harness.model.judge { .text(finished) }
        _ = try harness.create(assignment, mode: "scheduled", scheduleID: schedule)
        let first = try await step(harness, way)
        let checkpoint = try saved(first)
        let fresh: Bool = checkpoint.transcript.isEmpty && checkpoint.dshRevision == nil
        try require(first?.state == .queued && checkpoint.carriedOn == true && fresh && first?.result == nil,
                    "\(way.rawValue): the carry-on is saved and nothing is delivered yet")
        try require((checkpoint.note?.text == promise) == (way == .dsh), "\(way.rawValue): a schedule keeps its note as before: \(checkpoint.note?.text ?? "-")")
        if way == .dsh { try require(checkpoint.dsh == true, "The carry-on stays on the same way") }
        let decoded = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: try checkpoint.encoded())
        try require(decoded.carriedOn == true, "\(way.rawValue): the carry-on survives a restart")
        let done = try await settle(harness, way)
        try nothingShown(harness, done.record, "scheduled " + way.rawValue + " restart")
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
