import Foundation

enum NativeTaskOutcomeSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        try NativeTaskFixture.require(value, "How work ended: " + message)
    }

    static func run() async throws {
        try outcomes()
        try actionTracking()
        try sameAnswers()
        try endedReplies()
        try await recoveredAction()
        try await recoveredNotices()
        try await recoveredRead()
        try await folderFunctions()
        try await outcomeReferences()
        try await MainActor.run { try delivery() }
    }

    static func outcomeStatus(_ result: NativeTaskStepResult) throws -> String? {
        guard let data = result.result, let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let outcome = object["outcome"] as? [String: Any] else { return nil }
        return outcome["status"] as? String
    }

    static func outcomes() throws {
        let reference = NativeCompanionWorker.OutcomeReference(task: "work-1", receipts: ["digest-1"])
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
        let firstAction = NativeCompanionCheckpoint.actionIdentity(toolID: "garden", function: "fixture", arguments: #"{"item":1}"#)
        long.note(action: firstAction, "Update item 1", "declined")
        for index in 0...NativeResourcePolicy.companionEffects {
            long.note(action: NativeCompanionCheckpoint.actionIdentity(toolID: "garden", function: "fixture", arguments: "{\"item\":\(index + 2)}"), "Update item \(index + 2)", "done")
        }
        try require(long.effects.allSatisfy { $0.outcome == "done" } && long.undoneActions == [firstAction],
                    "an early declined step has rotated out of the short history, but the run remembers something was left undone")
        try require(try outcomeStatus(try NativeCompanionWorker.report(long, assignment: "Update every item", text: "Updated them.", reference: reference)) == "partial",
                    "work that left something undone early in a long run is still partly finished, not finished")
        let reopenedLong = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: long.encoded())
        try require(reopenedLong.undoneActions == [firstAction], "history rotation preserves every undone action through saving and reopening")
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

    static func actionTracking() throws {
        let identity = NativeCompanionCheckpoint.actionIdentity
        let north = identity("garden", "water_bed", #"{"bed":"north","settings":{"amount":1,"slow":true}}"#)
        let reordered = identity("garden", "water_bed", #"{ "settings": { "slow": true, "amount": 1 }, "bed": "north" }"#)
        let south = identity("garden", "water_bed", #"{"bed":"south"}"#)
        try require(north == reordered && north != south && north != identity("other", "water_bed", #"{"bed":"north","settings":{"amount":1,"slow":true}}"#),
                    "action identity uses the service and canonical arguments")
        try require(identity("garden", "water_bed", "unparsed {") == identity("garden", "water_bed", "unparsed {")
                    && identity("garden", "water_bed", "unparsed {") != identity("garden", "water_bed", "unparsed ["),
                    "unparseable arguments keep their raw identity")
        try require(north != identity("garden", "pull_weeds", #"{"bed":"north","settings":{"amount":1,"slow":true}}"#)
                    && identity("garden", "water_bed", "unparsed {") != identity("garden", "pull_weeds", "unparsed {"),
                    "the function separates both parsed and unparseable actions on one service")
        let reference = NativeCompanionWorker.OutcomeReference(task: "garden-work", receipts: [])
        func status(_ checkpoint: NativeCompanionCheckpoint) throws -> String? {
            try outcomeStatus(NativeCompanionWorker.report(checkpoint, assignment: "Water the beds", text: "Finished the work.", reference: reference))
        }
        var checkpoint = NativeCompanionCheckpoint()
        checkpoint.note(action: north, "Water a bed", "declined")
        checkpoint.note(action: south, "Water a bed", "unconfirmed")
        checkpoint.note(action: south, "Water a bed", "done")
        try require(checkpoint.undoneActions == [north] && (try status(checkpoint)) == "partial",
                    "success on another action with the same title leaves the declined action undone")
        checkpoint.note(action: reordered, "Water the north bed", "done, confirmed by you")
        let recovered = try checkpoint.encoded()
        let fields = try NativeTaskStore.object(recovered)
        let reopened = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: recovered)
        try require(fields["undone_actions"] == nil && reopened.unresolvedActions == [] && (try status(reopened)) == "finished",
                    "a recovered action omits the empty set and stays finished after reopening despite the older declined note")
        for outcome in ["done", "not done"] {
            let old = Data("{\"transcript\":[],\"rounds\":0,\"calls\":0,\"attempt\":\"initial\",\"effects\":[{\"title\":\"Water a bed\",\"outcome\":\"\(outcome)\"}]}".utf8)
            var decoded = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: old)
            try require(decoded.unresolvedActions == nil && (try status(decoded)) == (outcome == "done" ? "finished" : "partial"),
                        "older checkpoints without tracked actions use the saved history")
            let encoded = try NativeTaskStore.object(decoded.encoded())
            let notes = encoded["effects"] as? [[String: Any]]
            try require(notes?.first?["action"] == nil, "older effect notes omit the absent action identity when re-encoded")
            try require(encoded["undone_actions"] == nil && encoded["effects_tracked"] == nil && encoded["earlier_undone"] == nil,
                        "older work re-encodes without new fields")
            decoded.note(action: south, "Water a bed", "done")
            if outcome == "not done" {
                for _ in 0...NativeResourcePolicy.companionEffects { decoded.note(action: south, "Water a bed", "done") }
                let read = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: decoded.encoded())
                try require(try status(read) == "partial", "an earlier unidentified failure survives new successes and history rotation")
            }
        }
        var repeated = NativeCompanionCheckpoint()
        repeated.note(action: north, "Water a bed", "done, confirmed by you")
        repeated.note(action: north, "Water a bed", "not done", reason: NativeCompanionWorker.alreadyHappenedReason, alreadyDone: true)
        let repeatedAgain = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: repeated.encoded())
        try require(try status(repeatedAgain) == "finished", "asking again for something that already happened leaves nothing undone")
        var many = NativeCompanionCheckpoint()
        for index in 0...NativeResourcePolicy.companionEffects {
            many.note(action: identity("garden", "water_bed", "{\"item\":\(index)}"), "Water a bed", "declined")
        }
        let all = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: many.encoded())
        try require(all.undoneActions?.count == NativeResourcePolicy.companionEffects && all.earlierUndone == true,
                    "the list of undone actions holds as many as the history, and remembers that there were more")
        let added = try all.encoded().count - all.workBytes()
        try require(added < NativeResourcePolicy.companionCheckpointReserveBytes, "tracking fits in the room kept free for bookkeeping: \(added)")
        var recoveredMany = all
        for index in 0...NativeResourcePolicy.companionEffects {
            recoveredMany.note(action: identity("garden", "water_bed", "{\"item\":\(index)}"), "Water a bed", "done")
        }
        try require(recoveredMany.undoneActions == nil && (try status(recoveredMany)) == "partial",
                    "work that left more undone than the list can hold stays partly finished")
        var untouched = NativeCompanionCheckpoint()
        untouched.note(action: north, "Water a bed", "done")
        let untouchedFields = try NativeTaskStore.object(untouched.encoded())
        try require(untouchedFields["undone_actions"] == nil && untouchedFields["effects_tracked"] == nil,
                    "work with no undone actions keeps the earlier saved shape")
    }

    @MainActor
    static func recoveredAction() async throws {
        for retry in [true, false] {
            let harness = try NativeCompanionHarness(rules: [.networkSends: .act]) { messages in
                let answers = NativeCompanionScriptedModel.toolResults(messages).count
                if answers == 0 { return NativeCompanionScriptedModel.call("water_bed", #"{"bed":"north"}"#, id: "first-water") }
                if retry && answers == 1 { return NativeCompanionScriptedModel.call("water_bed", #"{ "bed": "north" }"#, id: "retry-water") }
                return .text("Finished checking the garden.")
            }
            harness.service.returnTimedOut = true
            let id = try harness.create()
            let uncertain = try await harness.runUntilSettled()
            try require(uncertain.state == .needsDecision, "a timed-out write asks whether it happened")
            try harness.reply(uncertain, "it_did_not")
            harness.service.returnTimedOut = false
            let finished = try await harness.runUntilSettled()
            let result = try harness.result(finished)
            let saved = try JSONDecoder().decode(NativeResearchTaskResult.self, from: finished.result ?? Data())
            let reference = try OngoingWorkFixture.reference(conversationID: "garden-recovery", title: "Water the north bed", workerType: "companion",
                                                             state: "completed", result: result)
            let card = try NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot).card
            try require(finished.state == .completed && saved.outcome?.status == (retry ? .finished : .partial)
                        && card.statusTitle == (retry ? "Work done" : NativeTaskCardPresentation.partlyDoneTitle),
                        "an uncertain write reported absent finishes fully only when the same action succeeds on retry")
            let effects = try harness.effects(id)
            try require(effects.contains { NativeCompanionWorker.observedAbsent($0) }
                        && effects.filter { $0.state == .completed }.count == (retry ? 1 : 0),
                        "the harness keeps the absent attempt and the successful retry separately")
        }
        let separate = try NativeCompanionHarness(rules: [.networkSends: .ask]) { messages in
            switch NativeCompanionScriptedModel.toolResults(messages).count {
            case 0: return NativeCompanionScriptedModel.call("water_bed", #"{"bed":"north"}"#, id: "north-water")
            case 1: return NativeCompanionScriptedModel.call("water_bed", #"{"bed":"south"}"#, id: "south-water")
            default: return .text("Watered the north bed.")
            }
        }
        _ = try separate.create("Water the north and south beds")
        let first = try await separate.runUntilSettled()
        try separate.reply(first, "approve", digest: separate.decision(first)["digest"] as? String)
        let second = try await separate.runUntilSettled()
        try separate.reply(second, "decline")
        let result = try await separate.runUntilSettled()
        let saved = try JSONDecoder().decode(NativeResearchTaskResult.self, from: result.result ?? Data())
        let checkpoint = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: result.checkpoint)
        try require(saved.outcome?.status == .partial && Set(checkpoint.effects.map(\.title)).count == 1
                    && Set(checkpoint.effects.map(\.outcome)) == ["done", "declined"] && checkpoint.undoneActions?.count == 1,
                    "different actions with the same title stay separate through approval and decline")
    }

    @MainActor
    static func recoveredNotices() async throws {
        let confirmed = try NativeCompanionHarness(rules: [.networkSends: .act]) { messages in
            switch NativeCompanionScriptedModel.toolResults(messages).count {
            case 0: return NativeCompanionScriptedModel.call("water_bed", #"{"bed":"north"}"#, id: "first")
            case 1: return NativeCompanionScriptedModel.call("water_bed", #"{ "bed": "north" }"#, id: "again")
            default: return .text("The north bed is watered.")
            }
        }
        confirmed.service.returnTimedOut = true
        _ = try confirmed.create()
        let unsure = try await confirmed.runUntilSettled()
        try confirmed.reply(unsure, "it_happened")
        let done = try await confirmed.runUntilSettled()
        let saved = try JSONDecoder().decode(NativeResearchTaskResult.self, from: done.result ?? Data())
        let reference = try OngoingWorkFixture.reference(conversationID: "confirmed-garden", title: "Water the north bed", workerType: "companion",
                                                         state: "completed", result: confirmed.result(done))
        let card = try NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot).card
        try require(done.state == .completed && saved.outcome?.status == .finished && card.statusTitle == "Work done"
                    && !saved.report.contains("Not run:") && confirmed.service.count("water_bed") == 1,
                    "a timed-out write confirmed by the person and proposed again finishes through conclude without a stale notice")
        for retry in [false, true] {
            var harness = try NativeCompanionHarness(rules: [.networkSends: .act]) { messages in
                let count = NativeCompanionScriptedModel.toolResults(messages).count
                if count == 0 || retry && count == 1 {
                    return NativeCompanionScriptedModel.call("water_bed", #"{"bed":"north"}"#, id: "water-\(count)")
                }
                return .text("Finished checking the north bed.")
            }
            let service = harness.service
            var water = NativeCompanionHarness.tools(service, reconcile: false)[1]
            water.executeWithKey = { _, key in
                service.bump("water_bed")
                if service.count("water_bed") == 1 {
                    throw NativeRuleRefusal(why: NativeRuleWhy(kind: .held, action: .networkSends, handsOff: true))
                }
                service.apply(key, bed: "north")
                return .object(["watered": .string("north")])
            }
            let tools = [water]
            harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: nil, threadID: "garden", tools: tools) }
            _ = try harness.create()
            let finished = try await harness.runUntilSettled()
            let result = try JSONDecoder().decode(NativeResearchTaskResult.self, from: finished.result ?? Data())
            let checkpoint = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: finished.checkpoint)
            try require(checkpoint.effects.contains { $0.reason != nil && $0.action != nil }, "the refused action keeps its reason and identity")
            try require(finished.state == .completed && result.outcome?.status == (retry ? .finished : .partial)
                        && result.report.contains("Not run:") == !retry,
                        "conclude keeps a refusal notice only while the action remains undone")
        }
    }

    @MainActor
    static func recoveredRead() async throws {
        for variant in ["success", "error", "different", "untracked"] {
            let checks = NativeChatRulesCounter()
            let first = NativeHandedOffFixture.Call(id: "first", name: "garden_status", arguments: #"{"bed":"north"}"#)
            let again = NativeHandedOffFixture.Call(id: "again", name: "garden_status",
                arguments: variant == "different" ? #"{"bed":"south"}"# : #"{ "bed": "north" }"#)
            var rig = try NativeHandedOffFixture.rig(rules: [:],
                script: NativeHandedOffFixture.rounds(variant == "untracked" ? [[first]] : [[first], [again]]),
                check: { _ in
                    checks.hit()
                    return .text(NativeRequestAuthorizer.refusalCheckReply(checks.count == 1 && variant != "untracked" ? .unclear : .notRuledOut))
                })
            let service = rig.harness.service
            var lookup = rig.tools[0]
            lookup.execute = { _ in
                service.bump("garden_status")
                return variant == "error" ? .object(["error": .string("The lookup failed.")]) : .object(["beds": .number(3)])
            }
            let tools = [lookup]
            rig.harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: nil, threadID: "garden", tools: tools) }
            _ = try NativeHandedOffFixture.create(rig, said: NativeHandedOffFixture.said,
                                                 refusals: NativeCarriedRefusals(items: NativeHandedOffFixture.refused))
            let done = try await NativeHandedOffFixture.settle(rig)
            let saved = try JSONDecoder().decode(NativeResearchTaskResult.self, from: done.result ?? Data())
            let checkpoint = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: done.checkpoint)
            let reference = try OngoingWorkFixture.reference(conversationID: "garden", title: "Look after the garden", workerType: "companion",
                                                             state: "completed", result: rig.harness.result(done))
            let card = try NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot).card
            let finished = variant == "success" || variant == "untracked"
            try require(done.state == .completed && saved.outcome?.status == (finished ? .finished : .partial)
                        && card.statusTitle == (finished ? "Work done" : NativeTaskCardPresentation.partlyDoneTitle)
                        && saved.report.contains("Not run:") == !finished && service.count("garden_status") == 1,
                        "a retried lookup clears only its own successful result: \(variant)")
            try require(checkpoint.effects.count == (variant == "untracked" ? 0 : 1)
                        && checkpoint.effects.allSatisfy { $0.outcome == "not done" },
                        "a successful read does not add an effects history entry")
            if variant == "untracked" {
                try require(checkpoint.unresolvedActions == nil && checkpoint.effectsTracked == nil,
                            "a read does not start tracking a run that had none")
            }
        }
    }

    @MainActor
    static func folderFunctions() async throws {
        var harness = try NativeCompanionHarness(rules: [.fileEdits: .act, .trash: .act]) { messages in
            switch NativeCompanionScriptedModel.toolResults(messages).count {
            case 0: return NativeCompanionScriptedModel.call(NativeFolderTools.mkdirName, #"{"path":"/garden/seeds"}"#, id: "create")
            case 1: return NativeCompanionScriptedModel.call(NativeFolderTools.trashName, #"{"path":"/garden/seeds"}"#, id: "trash")
            default: return .text("The folder was moved to the Trash.")
            }
        }
        let parameters: NativeJSONValue = .object(["type": .string("object"), "properties": .object(["path": .object(["type": .string("string")])])])
        var create = NativeToolDefinition(id: NativeFolderTools.toolID, name: NativeFolderTools.mkdirName, title: "Create a folder",
                                          description: "Create a garden folder", parameters: parameters, confirmation: .none,
                                          isAvailable: { true }, execute: { _ in
            throw NativeRuleRefusal(why: NativeRuleWhy(kind: .held, action: .fileEdits, handsOff: true))
        })
        create.action = .fileEdits
        var trash = NativeToolDefinition(id: NativeFolderTools.toolID, name: NativeFolderTools.trashName, title: "Move to the Trash",
                                         description: "Move a garden folder to the Trash", parameters: parameters, confirmation: .none,
                                         isAvailable: { true }, execute: { _ in
            .object(["path": .string("/garden/seeds"), "trashed": .bool(true), "trash_path": .string("/trash/seeds")])
        })
        trash.action = .trash
        let tools = [create, trash]
        harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: nil, threadID: "garden", tools: tools) }
        _ = try harness.create("Create the seed folder and move it to the Trash")
        let finished = try await harness.runUntilSettled()
        let result = try JSONDecoder().decode(NativeResearchTaskResult.self, from: finished.result ?? Data())
        let checkpoint = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: finished.checkpoint)
        try require(finished.state == .completed && result.outcome?.status == .partial && checkpoint.unresolvedActions?.count == 1
                    && checkpoint.effects.contains { $0.outcome == "done" },
                    "a successful trash of the same path cannot resolve a failed folder creation")
    }

    static func sameAnswers() throws {
        let call = NativeTaskGenerationToolCall(id: "water", name: "water_bed", arguments: "{}")
        for spare in stride(from: 0, through: 400, by: 20) {
            var tracked = NativeCompanionCheckpoint()
            tracked.note(action: NativeCompanionCheckpoint.actionIdentity(toolID: "garden", function: "water_bed", arguments: "{}"), "Water a bed", "declined")
            var plain = tracked
            plain.undoneActions = nil
            plain.effectsTracked = nil
            plain.effects[0].action = nil
            let base = try plain.encoded().count
            let filler = NativeTaskGenerationMessage(role: "user", content: String(repeating: "a", count: NativeCompanionCheckpoint.checkpointCeiling - base - spare))
            tracked.transcript = [filler]
            plain.transcript = [filler]
            tracked.answer(call, #"{"saved":true}"#)
            plain.answer(call, #"{"saved":true}"#)
            try require(tracked.transcript == plain.transcript, "tracking undone actions never changes what a tool's answer keeps: \(spare)")
            try require(try tracked.encoded().count <= NativeTaskStore.maximumCheckpointBytes, "the saved progress still fits: \(spare)")
        }
    }

    static func endedReplies() throws {
        func ended(_ status: NativeTaskOutcome.Status) throws -> NativeTaskSnapshot {
            try snapshot(state: .completed, result: ["kind": "companion_report", "query": "Plan the seed swap", "report": "Planned.", "sources": [],
                                                     "outcome": NativeTaskOutcome(status: status, summary: "Planned.", task: "w").object])
        }
        try require(CompanionTalkTools.ended(try ended(.finished)) == CompanionTalkCopy.alreadyFinished
                    && CompanionTalkTools.ended(try ended(.partial)) == CompanionTalkCopy.alreadyEnded
                    && CompanionTalkTools.unstoppable(.finished) == CompanionTalkCopy.alreadyFinished
                    && CompanionTalkTools.unstoppable(.partlyFinished) == CompanionTalkCopy.alreadyEnded,
                    "a stop that arrives after partly finished work ended says it ended, not that it finished")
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
        let id = try harness.create("Check the garden and water the north bed", said: "Check the garden and water the north bed")
        _ = try await harness.runUntilSettled()
        let record = try harness.store.get(id)
        try require(record.state == .completed, "the run finishes: \(record.state)")
        guard let data = record.result, let result = try? JSONDecoder().decode(NativeResearchTaskResult.self, from: data), let outcome = result.outcome else {
            throw NativeTaskFixture.Failure.assertion("How work ended: the finished result has an outcome")
        }
        let receipts = try harness.environment.ledger.records(taskID: id).filter { $0.state == .completed }.map(\.digest)
        try require(!receipts.isEmpty, "the run left a receipt for the change it made")
        try require(outcome.task == id && outcome.receipts == receipts && outcome.sources == result.sources.count,
                    "the outcome points at the full result and the actual receipts")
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
        var listed = work.reference
        listed.snapshot = partial
        let card = try NativeTaskProjection.display(reference: listed, snapshot: partial).card
        let row = OngoingWork.item(listed)
        let recent = CompanionOverviewModel.taskItem(card: card, reference: listed, decision: nil, hasArtifact: true, date: Date())
        let run = NativeScheduleRun(scheduleID: "seed-swap", scheduledFor: Date(), outcome: .completed)
        let title = NativeTaskCardPresentation.partlyDoneTitle
        try require(card.statusTitle == title && row.state == title && row.glyph == .partly && recent.state == title && recent.completion == .partly
                    && ChatStore.scheduleRunTitle(run, card: card) == title,
                    "the card, the work list, recent activity and the scheduled row all say partly done: \(card.statusTitle), \(row.state), \(recent.state)")
        let done = try NativeTaskProjection.display(reference: work.reference, snapshot: whole).card
        try require(!done.partlyDone && done.statusTitle == "Work done", "finished work still says work done")
        let completions: [(NativeTaskOutcome.Status, String?, String, InterfaceIcon, OngoingWorkItem.Glyph, String)] = [
            (.finished, nil, "Work done", .done, .done, "checkmark.circle"),
            (.partial, nil, "Partly done", .stopped, .partly, "stop.circle"),
            (.partial, NativeTaskStop.left, "Needs you", .needsYou, .needsYou, "questionmark.circle"),
            (.partial, NativeTaskStop.declined, "Work stopped", .stopped, .partly, "stop.circle")
        ]
        for (status, stop, title, icon, glyph, symbol) in completions {
            var result: [String: Any] = ["kind": "companion_report", "query": "Water the north bed", "report": "Checked the garden.",
                                         "sources": [], "shape": NativeCompanionShape.answer,
                                         "outcome": NativeTaskOutcome(status: status, summary: "Checked the garden.", task: "garden-work").object]
            if let stop { result["stop"] = ["reason": stop, "step": "Water the north bed"] }
            let reference = try OngoingWorkFixture.reference(conversationID: "garden-icons", title: "Water the north bed", workerType: "companion",
                                                             state: "completed", result: result)
            let card = try NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot).card
            let item = OngoingWork.item(reference)
            let recent = CompanionOverviewModel.taskItem(card: card, reference: reference, decision: nil, hasArtifact: false, date: Date())
            try require(card.statusTitle == title && card.statusIcon == icon && item.glyph == glyph && recent.glyph == glyph
                        && ChatStore.scheduleRunSymbol(run, card: card) == symbol,
                        "the card, work list, recent activity and scheduled row agree on the icon for \(title)")
            try require(!item.isActive && !item.isOngoing && OngoingWork.split([item]).ongoing.isEmpty && !recent.isOpen,
                        "finished work stays out of ongoing work even when it needs the person")
            if glyph != .done {
                try require(OngoingWorkGlyph.icon(for: glyph) == icon, "unfinished work uses the card's existing icon in lists")
            }
            if stop == NativeTaskStop.declined {
                var both = card
                both.why = NativeRuleWhy(kind: .unsaved, action: .otherChanges, handsOff: true)
                try require(both.completion == .stopped && both.statusTitle == "Work stopped" && both.statusIcon == .stopped,
                            "a stopped step takes priority over a handoff reason and a partial outcome")
            }
        }
        _ = try NativeTaskDeliverySelftest.save(repository, work, whole)
        let first = try repository.deliverTaskMessages(id: work.reference.id)
        let again = try repository.deliverTaskMessages(id: work.reference.id)
        let shown = try NativeTaskDeliverySelftest.delivered(repository, work.reference.origin.conversationID)
        try require(shown.filter { $0.delivery?.kind == NativeDeliveredMessage.result }.count == 1 && again.isEmpty && !first.isEmpty,
                    "replaying a result delivers it once to the conversation it came from")
    }
}
