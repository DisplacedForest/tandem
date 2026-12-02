import Foundation

struct HandedOffScriptedCall: Sendable {
    let id: String
    let name: String
    let arguments: String
}

@MainActor
enum HandedOffDeclineSelftest {
    static func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !value() { throw NativeTaskFixture.Failure.assertion(message) }
    }

    nonisolated static func rounds(_ batches: [[HandedOffScriptedCall]], finish: String) -> @Sendable ([NativeTaskGenerationMessage]) -> NativeTaskGenerationCompletion {
        { messages in
            let answered = Set(messages.filter { $0.role == "tool" }.compactMap(\.toolCallID))
            for batch in batches where !batch.allSatisfy({ answered.contains($0.id) }) {
                return NativeTaskGenerationCompletion(content: "", toolCalls: batch.map { NativeTaskGenerationToolCall(id: $0.id, name: $0.name, arguments: $0.arguments) },
                                                      finishReason: "tool_calls")
            }
            return .text(finish)
        }
    }

    nonisolated static func water(_ id: String, _ bed: String) -> HandedOffScriptedCall {
        HandedOffScriptedCall(id: id, name: "water_bed", arguments: "{\"bed\":\"\(bed)\"}")
    }

    static let declinedWords = NativeCompanionWorker.message(NativeCompanionWorker.declinedAnswer)

    static func step(_ harness: NativeCompanionHarness, dsh: Bool) async throws -> NativeTaskRecord {
        dsh ? try await NativeDSHSelftest.step(harness) : try await harness.step()
    }

    static func settle(_ harness: NativeCompanionHarness, dsh: Bool) async throws -> NativeTaskRecord {
        for _ in 0..<20 {
            let record = try await step(harness, dsh: dsh)
            if record.state != .queued { return record }
        }
        throw NativeTaskFixture.Failure.assertion("The handed-off work settles")
    }

    static func checkpoint(_ record: NativeTaskRecord) throws -> NativeCompanionCheckpoint {
        try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: record.checkpoint)
    }

    static func answer(_ harness: NativeCompanionHarness, _ id: String) -> String? {
        harness.model.allRequests.flatMap { $0 }.last { $0.role == "tool" && $0.toolCallID == id }?.content
    }

    static func lastRequestHears(_ harness: NativeCompanionHarness, _ id: String) -> Bool {
        harness.model.allRequests.last?.contains { $0.role == "tool" && $0.toolCallID == id && $0.content == declinedWords } == true
    }

    static func approvalWaiting(_ record: NativeTaskRecord) throws -> Bool {
        guard record.state == .needsDecision else { return false }
        return try checkpoint(record).pending?.kind == "approval"
    }

    static func run() async throws {
        try await identicalAgain(dsh: false)
        try await lookupThenDecline(dsh: false)
        try await otherArguments()
        try await handOffStillHandsOff()
        try await twoCallsInARound()
        try await neverItem()
        try await stopEndsWork()
        try await restarts()
        print("  handed-off declines OK (lookup delivered after a decline, identical call not asked again, other arguments ask even when typed words cover them, hand off still hands off, second call checked on its own, never saved and work goes on, stop ends the work, relaunch, ledger ahead of the checkpoint, older stopped work stays stopped)")
    }

    static func runDSH() async throws {
        try await lookupThenDecline(dsh: true)
        try await identicalAgain(dsh: true)
        try await largeDeclines()
        print("  handed-off declines in the DSH runner OK (lookup delivered after a decline, identical call not asked again, large declined calls keep the saved state small)")
    }

    static func lookupThenDecline(dsh: Bool) async throws {
        let runner = dsh ? "DSH" : "plain"
        let harness = try NativeCompanionHarness(rules: [.networkSends: .ask],
                                                 script: rounds([[HandedOffScriptedCall(id: "lookup", name: "garden_status", arguments: "{}")], [water("water", "north")]],
                                                                finish: "The garden has three beds."))
        _ = try harness.create("Check the garden")
        let asked = try await settle(harness, dsh: dsh)
        try require(try approvalWaiting(asked), "\(runner): the change asks first")
        try harness.reply(asked, "decline")
        let done = try await settle(harness, dsh: dsh)
        let result = try harness.result(done)
        let saved = try checkpoint(done)
        try require(done.state == .completed && (result["report"] as? String ?? "").contains("The garden has three beds.") && result["stop"] == nil,
                    "\(runner): after a decline the lookup's answer is delivered as the result: \(result["report"] as? String ?? "")")
        try require(harness.service.count("water_bed") == 0 && harness.service.count("garden_status") == 1, "\(runner): the declined change never ran")
        try require(lastRequestHears(harness, "water"), "\(runner): the model's next request carries the declined words")
        try require(saved.declined == [NativeCompanionDeclinedCall(toolID: "garden", function: "water_bed", canonicalArguments: "{\"bed\":\"north\"}")]
                    && saved.effects.contains { $0.outcome == "declined" },
                    "\(runner): the decline is remembered with the tool and its arguments: \(String(describing: saved.declined))")
    }

    static func identicalAgain(dsh: Bool) async throws {
        let runner = dsh ? "DSH" : "plain"
        let harness = try NativeCompanionHarness(rules: [.networkSends: .ask],
                                                 script: rounds([[water("first", "north")], [water("again", "north")]], finish: "I left the north bed alone."))
        let id = try harness.create()
        let asked = try await settle(harness, dsh: dsh)
        try require(try approvalWaiting(asked), "\(runner): the first call asks")
        try harness.reply(asked, "decline")
        let done = try await settle(harness, dsh: dsh)
        try require(done.state == .completed && harness.service.count("water_bed") == 0 && (try harness.effects(id)).count == 1,
                    "\(runner): the identical call again shows no second card, proposes nothing and runs nothing")
        try require(answer(harness, "again") == declinedWords, "\(runner): the identical call is answered with the declined words")
    }

    static func otherArguments() async throws {
        let sent = NativeChatRulesCounter()
        var mail = NativeToolDefinition(id: "fixture-mail", name: "send_mail", title: "Send an email", description: "Fixture",
                                        parameters: .object(["type": .string("object")]), confirmation: .none, effect: .write,
                                        action: .networkSends, isAvailable: { true },
                                        execute: { _ in sent.hit(); return .object(["sent": .bool(true)]) })
        mail.ruleSubjects = { arguments in
            guard case .string(let to)? = arguments["to"], let made = NativeRuleTarget.make(.recipient, to) else { return [] }
            return [[made]]
        }
        let tools = [mail]
        let named = "orders@workshop.example"
        let said = "Email \(named) that the order is ready"
        var harness = try NativeCompanionHarness(rules: [.networkSends: .act], script: rounds([
            [HandedOffScriptedCall(id: "stranger", name: "send_mail", arguments: "{\"to\":\"someone@elsewhere.example\",\"body\":\"Order ready\"}")],
            [HandedOffScriptedCall(id: "named", name: "send_mail", arguments: "{\"to\":\"\(named)\",\"body\":\"Order ready\"}")],
        ], finish: "Sent the note."))
        let thread = harness.thread
        let rules = harness.rules
        let grants = harness.grants
        harness.environment.context = { _, _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread.current, tools: tools) }
        harness.environment.authority = { conversation, request in
            NativeCompanionWorkerAuthority(resolver: rules.resolver(for: conversation, requestText: request,
                                                                    typed: NativeTypedWords(typed: request.isEmpty ? nil : request)),
                                           grantsRevision: grants.revision)
        }
        _ = try harness.create(said, said: said)
        let first = try await harness.runUntilSettled()
        try require(try approvalWaiting(first) && sent.count == 0, "A send to an address nobody typed asks")
        try harness.reply(first, "decline")
        let second = try await harness.runUntilSettled()
        try require(try approvalWaiting(second) && sent.count == 0,
                    "After a decline, the same tool with other arguments shows a card even though the typed words and the setting cover it")
        try harness.reply(second, "approve", digest: try harness.decision(second)["digest"] as? String)
        let done = try await harness.runUntilSettled()
        try require(done.state == .completed && sent.count == 1, "Approving that card runs it once")
    }

    static func handOffStillHandsOff() async throws {
        let harness = try NativeCompanionHarness(rules: [.networkSends: .ask],
                                                 script: rounds([[water("north", "north")], [water("south", "south")]], finish: "Done."))
        _ = try harness.create()
        let asked = try await harness.runUntilSettled()
        try harness.reply(asked, "decline")
        harness.rules.setGlobal(NativeRules(choices: [.networkSends: .handOff]))
        let done = try await harness.runUntilSettled()
        let result = try JSONDecoder().decode(NativeResearchTaskResult.self, from: done.result ?? Data())
        try require(done.state == .completed && harness.service.count("water_bed") == 0 && result.why?.handsOff == true,
                    "After a decline, a standing hand off still hands the next call off: \(String(describing: result.why))")
    }

    static func twoCallsInARound() async throws {
        let harness = try NativeCompanionHarness(rules: [.networkSends: .ask, .trash: .act], script: rounds([
            [water("water", "north"), HandedOffScriptedCall(id: "weeds", name: "pull_weeds", arguments: "{\"bed\":\"north\"}")],
        ], finish: "Cleared the north bed and left the watering."))
        let id = try harness.create()
        let asked = try await harness.runUntilSettled()
        try harness.reply(asked, "decline")
        let second = try await harness.runUntilSettled()
        try require(try approvalWaiting(second) && harness.service.count("pull_weeds") == 0,
                    "The other step of that round, from the same tool with the same arguments, gets its own card instead of the decline")
        try harness.reply(second, "approve", digest: try harness.decision(second)["digest"] as? String)
        let done = try await harness.runUntilSettled()
        let weeds = answer(harness, "weeds") ?? ""
        try require(done.state == .completed && harness.service.count("water_bed") == 0 && harness.service.count("pull_weeds") == 1
                    && weeds.contains("cleared") && (try harness.effects(id)).contains { $0.proposal.function == "pull_weeds" && $0.state == .completed },
                    "The second call of the round goes through its own check and runs: \(weeds)")
    }

    static func neverItem() async throws {
        var harness = try NativeCompanionHarness(rules: [.networkSends: .ask], script: rounds([[water("water", "north")]], finish: "Left the bed dry."))
        let clock = harness.clock
        let records = NativeRuleRecordStore(database: harness.repository.database, now: { clock.now })
        let rules = harness.rules
        harness.environment.saveRules = { drafts in
            var saved = true
            for draft in drafts where (try? records.add(draft)) == nil { saved = false }
            if let active = try? records.active() { rules.setRecords(active) }
            return saved
        }
        _ = try harness.create()
        let asked = try await harness.runUntilSettled()
        try harness.reply(asked, "never", digest: try harness.decision(asked)["digest"] as? String)
        let done = try await harness.runUntilSettled()
        let saved = try records.active()
        try require(saved.contains { $0.effect == .forbid } && harness.service.count("water_bed") == 0,
                    "Never saves its rule and runs nothing: \(saved.map(\.statement))")
        try require(done.state == .completed && (try harness.result(done)["report"] as? String ?? "").contains("Left the bed dry."),
                    "After Never the work carries on to its own answer")
    }

    static func stopEndsWork() async throws {
        let harness = try NativeCompanionHarness(rules: [.networkSends: .ask], script: rounds([[water("water", "north")]], finish: "Done."))
        let id = try harness.create()
        let asked = try await harness.runUntilSettled()
        try require(try approvalWaiting(asked), "The change asks first")
        _ = try harness.store.cancel(id)
        let stopped = try harness.store.get(id)
        try require(stopped.state == .canceled && (try harness.store.claim(workerTypes: ["companion"])) == nil && harness.service.count("water_bed") == 0,
                    "Stopping the work while a card waits still ends it: \(stopped.state)")
    }

    static func largeDeclines() async throws {
        let size = 100_000
        let beds = (1...4).map { index in String(repeating: String(UnicodeScalar(UInt8(96 + index))), count: size) }
        var batches = beds.enumerated().map { [water("big-\($0.offset)", $0.element)] }
        batches.append([water("big-again", beds[0])])
        let harness = try NativeCompanionHarness(rules: [.networkSends: .ask], script: rounds(batches, finish: "Left every bed dry."))
        _ = try harness.create()
        var cards = 0
        var record = try await settle(harness, dsh: true)
        while try approvalWaiting(record), cards < 8 {
            cards += 1
            try harness.reply(record, "decline")
            record = try await settle(harness, dsh: true)
        }
        let saved = try checkpoint(record)
        try require(record.state == .completed && (try harness.result(record)["report"] as? String ?? "").contains("Left every bed dry."),
                    "Work with several large declined calls still carries on to its result: \(record.state)")
        try require(cards == 4 && harness.service.count("water_bed") == 0 && answer(harness, "big-again") == declinedWords,
                    "Each different large call asked once, none ran, and the identical large call again got no card: \(cards) cards")
        try require(saved.declined?.count == 4 && record.checkpoint.count < 32_000,
                    "The saved state stays small after \(saved.declined?.count ?? 0) large declines: \(record.checkpoint.count) bytes")
    }

    static func restarts() async throws {
        let entry = NativeCompanionDeclinedCall(toolID: "garden", function: "water_bed", canonicalArguments: "{\"bed\":\"north\"}")

        let relaunched = try NativeCompanionHarness(rules: [.networkSends: .ask],
                                                    script: rounds([[water("water", "north")], [water("again", "north")]], finish: "Left it."))
        _ = try relaunched.create()
        let waiting = try await relaunched.runUntilSettled()
        _ = try relaunched.store.recover()
        try relaunched.reply(try relaunched.store.get(waiting.id), "decline")
        let relaunchDone = try await relaunched.runUntilSettled()
        try require(relaunchDone.state == .completed && relaunched.service.count("water_bed") == 0 && (try checkpoint(relaunchDone)).declined == [entry],
                    "A card answered after a relaunch carries on the same way")

        let unsaved = try NativeCompanionHarness(rules: [.networkSends: .ask], script: rounds([[water("water", "north")]], finish: "Left it."))
        _ = try unsaved.create()
        let held = try await unsaved.runUntilSettled()
        try unsaved.reply(held, "decline")
        _ = try await unsaved.stepWithoutCommit()
        let digest = try unsaved.decision(held)["digest"] as? String ?? ""
        try require(try unsaved.ledger.record(digest: digest)?.state == .declined, "The ledger saved the decline before the checkpoint")
        _ = try unsaved.store.recover()
        let unsavedDone = try await unsaved.runUntilSettled()
        try require(unsavedDone.state == .completed && (try checkpoint(unsavedDone)).declined == [entry] && answer(unsaved, "water") == declinedWords,
                    "A decline the ledger holds but the checkpoint missed lands in the same place")

        let ahead = try NativeCompanionHarness(rules: [.networkSends: .ask], script: rounds([[water("water", "north")]], finish: "Left it."))
        _ = try ahead.create()
        let card = try await ahead.runUntilSettled()
        let aheadDigest = try ahead.decision(card)["digest"] as? String ?? ""
        try ahead.ledger.decline(digest: aheadDigest, decisionID: nil, reply: nil)
        try ahead.reply(card, "approve", digest: aheadDigest)
        let aheadDone = try await ahead.runUntilSettled()
        try require(aheadDone.state == .completed && ahead.service.count("water_bed") == 0 && (try checkpoint(aheadDone)).declined == [entry]
                    && answer(ahead, "water") == declinedWords,
                    "When the ledger already says declined, any answer lands as a decline and the work goes on")

        try require(entry.argumentsDigest == piHash(Data("{\"bed\":\"north\"}".utf8)) && entry.argumentsDigest.count == 64 && !entry.argumentsDigest.contains("north"),
                    "A declined call is kept as its tool, its function and a fixed-size fingerprint of its arguments")
        var twice = NativeCompanionCheckpoint()
        twice.remember(declined: entry)
        twice.remember(declined: entry)
        try require(twice.declined == [entry], "Remembering the same decline twice keeps one entry")
        let older = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: Data("{\"transcript\":[],\"rounds\":1,\"calls\":1,\"attempt\":\"initial\",\"effects\":[],\"instruction_refused\":[\"x\"]}".utf8))
        try require(older.declined == nil && older.refused == ["x"], "A checkpoint saved before this change still opens")
        let reopened = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: twice.encoded())
        try require(reopened.declined == [entry], "The list survives its saved form")

        let finished = try NativeCompanionHarness(rules: [.networkSends: .ask], script: rounds([[water("water", "north")]], finish: "Left it."))
        let finishedID = try finished.create()
        guard let claimed = try finished.store.claim(workerTypes: ["companion"]) else { throw NativeTaskFixture.Failure.assertion("Claimed") }
        let stop = NativeTaskStop(reason: NativeTaskStop.declined, step: "Water a bed\nBed: north", earlier: nil)
        let oldStep = try NativeCompanionWorker.report(NativeCompanionCheckpoint(), assignment: "Water the north bed",
                                                       text: "Stopped because you declined: Water a bed.", keep: false, stop: stop)
        let committed = try finished.store.commitStep(claimed.id, generation: claimed.generation, step: oldStep)
        let saved = try JSONDecoder().decode(NativeResearchTaskResult.self, from: committed.result ?? Data())
        try require(committed.state == .completed && (try finished.store.claim(workerTypes: ["companion"])) == nil
                    && saved.stop == stop && saved.report.hasPrefix("Stopped because you declined") && finished.service.count("water_bed") == 0,
                    "Work an older build concluded as stopped stays stopped and is never picked up again: \(finishedID)")
    }
}
