import Foundation

enum NativeTaskOutcomeSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        try NativeTaskFixture.require(value, "How work ended: " + message)
    }

    static func run() async throws {
        try outcomes()
        try actionTracking()
        try savedRoom()
        try sameAnswers()
        try await namedSteps()
        try endedReplies()
        try await recoveredAction()
        try await recoveredNotices()
        try await recoveredRead()
        try await folderFunctions()
        try await MainActor.run { try delivery() }
    }

    static func left(_ result: NativeTaskStepResult) throws -> Bool {
        try JSONDecoder().decode(NativeResearchTaskResult.self, from: result.result ?? Data()).leftUndone == true
    }

    static func left(_ checkpoint: NativeCompanionCheckpoint) throws -> Bool {
        try left(try NativeCompanionWorker.report(checkpoint, assignment: "Water the beds", text: "Finished the work."))
    }

    static func outcomes() throws {
        var checkpoint = NativeCompanionCheckpoint()
        checkpoint.dsh = true
        checkpoint.effects = [NativeCompanionEffectNote(title: "Book the hall", outcome: "done")]
        let finished = try NativeCompanionWorker.report(checkpoint, assignment: "Plan the seed swap", text: "All planned.")
        try require(try NativeTaskStore.object(finished.result ?? Data())["leftUndone"] == nil, "work that did everything saves nothing new")
        var partly = checkpoint
        partly.effects.append(NativeCompanionEffectNote(title: "Print the sheet", outcome: "not done"))
        try require(try left(partly), "work with a step left undone is partly finished")
        var early = checkpoint
        early.dsh = nil
        early.finishing = true
        try require(try left(early), "older work that stopped early because it ran out of room is partly finished")
        let shapes: [(NativeTaskState, NativeTaskOutcome)] = [(.needsDecision, .waiting), (.blocked, .waiting), (.canceled, .canceled),
                                                             (.failed, .failed), (.running, .waiting)]
        for (state, expected) in shapes {
            try require(NativeTaskOutcome.shown(try snapshot(state: state, result: nil)) == expected, "\(state) work reads as \(expected)")
        }
        let claimed = try ended(undone: false)
        try require(NativeTaskOutcome.shown(claimed) == .finished && NativeTaskOutcome.shown(try ended(undone: true)) == .partial
                    && NativeTaskOutcome.shown(try ended(undone: false, stop: NativeTaskStop.left)) == .partial,
                    "only work with nothing undone and no step handed back reads as finished")
        try require(ChatStore.companionTalkPhase(.completed, snapshot: try ended(undone: true)) == .partlyFinished
                    && ChatStore.companionTalkPhase(.completed, snapshot: claimed) == .finished,
                    "asking what finished says partly finished for work that left something undone")
    }

    static func actionTracking() throws {
        let identity = NativeCompanionCheckpoint.actionIdentity
        let north = identity("garden", "water_bed", #"{"bed":"north","settings":{"amount":1,"slow":true}}"#)
        let reordered = identity("garden", "water_bed", #"{ "settings": { "slow": true, "amount": 1 }, "bed": "north" }"#)
        let south = identity("garden", "water_bed", #"{"bed":"south"}"#)
        try require(north == reordered && north != south && north != identity("other", "water_bed", #"{"bed":"north","settings":{"amount":1,"slow":true}}"#),
                    "a step is told apart by its service and what it was asked to do, not by how that was written")
        try require(identity("garden", "water_bed", "unparsed {") != identity("garden", "water_bed", "unparsed [")
                    && identity("garden", "water_bed", "unparsed {") != identity("garden", "pull_weeds", "unparsed {")
                    && north != identity("garden", "pull_weeds", #"{"bed":"north","settings":{"amount":1,"slow":true}}"#),
                    "different operations on one service stay separate")
        var checkpoint = NativeCompanionCheckpoint()
        checkpoint.note(action: north, "Water a bed", "declined")
        checkpoint.note(action: south, "Water a bed", "unconfirmed")
        checkpoint.note(action: south, "Water a bed", "done")
        try require(checkpoint.effects.filter(\.undone).map(\.action) == [north] && (try left(checkpoint)),
                    "success on another step with the same title leaves the declined one undone")
        checkpoint.note(action: reordered, "Water the north bed", "done, confirmed by you")
        let reopened = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: checkpoint.encoded())
        try require(!(try left(reopened)), "a step that failed and then worked counts as done after saving and reopening")
        for outcome in ["done", "not done"] {
            let old = Data("{\"transcript\":[],\"rounds\":0,\"calls\":0,\"attempt\":\"initial\",\"effects\":[{\"title\":\"Water a bed\",\"outcome\":\"\(outcome)\"}]}".utf8)
            var decoded = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: old)
            try require(try left(decoded) == (outcome == "not done"), "progress saved by an older build goes by its saved steps")
            let encoded = try NativeTaskStore.object(decoded.encoded())
            let note = (encoded["effects"] as? [[String: Any]])?.first
            try require(encoded["earlier_undone"] == nil && note?["action"] == nil && note?["settled"] == nil, "older progress is saved again without new fields")
            for _ in 0...NativeResourcePolicy.companionEffects { decoded.note(action: south, "Water a bed", "done") }
            let read = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: decoded.encoded())
            try require(read.effects.allSatisfy { $0.outcome == "done" } && (try left(read)) == (outcome == "not done"),
                        "a step left undone early in a long run is remembered after it leaves the short history")
        }
        var repeated = NativeCompanionCheckpoint()
        repeated.note(action: north, "Water a bed", "done, confirmed by you")
        repeated.note(action: north, "Water a bed", "not done", reason: NativeCompanionWorker.alreadyHappenedReason, alreadyDone: true)
        try require(!(try left(try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: repeated.encoded()))),
                    "asking again for something that already happened leaves nothing undone")
        var untouched = NativeCompanionCheckpoint()
        untouched.note(action: north, "Water a bed", "done")
        let note = (try NativeTaskStore.object(untouched.encoded())["effects"] as? [[String: Any]])?.first
        try require(note?.count == 2, "a step that worked the first time is saved as before")
    }

    static func savedRoom() throws {
        var full = NativeCompanionCheckpoint()
        for index in 0...NativeResourcePolicy.companionEffects {
            full.note(action: NativeCompanionCheckpoint.actionIdentity(toolID: "garden", function: "water_bed", arguments: "{\"item\":\(index)}"), "Water a bed", "declined")
        }
        try require(full.effects.count == NativeResourcePolicy.companionEffects && full.effects.allSatisfy(\.undone) && full.earlierUndone == true,
                    "every refused step still in the history stays undone, so its line is still reported")
        for spare in [0, 10, 40, 400, 4_000] {
            var near = full
            near.transcript = [NativeTaskGenerationMessage(role: "user", content: "")]
            let filler = NativeTaskStore.maximumCheckpointBytes - spare - (try near.workBytes())
            near.transcript = [NativeTaskGenerationMessage(role: "user", content: String(repeating: "a", count: filler))]
            let saved = try near.encoded()
            try require(try near.workBytes() == NativeTaskStore.maximumCheckpointBytes - spare && saved.count <= NativeTaskStore.maximumCheckpointBytes,
                        "progress that fits without the tracking always saves: \(spare)")
            try require(try left(try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: saved)), "and still reads as partly finished: \(spare)")
        }
        var long = NativeCompanionCheckpoint()
        long.effects = [NativeCompanionEffectNote(title: "Water a bed", outcome: "done")]
        let text = String(repeating: "Water the beds. ", count: 2_400)
        let whole = try NativeTaskStore.object(try NativeCompanionWorker.report(long, assignment: "Water the beds", text: text).result ?? Data())
        long.finishing = true
        var marked = try NativeTaskStore.object(try NativeCompanionWorker.report(long, assignment: "Water the beds", text: text).result ?? Data())
        try require(marked.removeValue(forKey: "leftUndone") as? Bool == true && (marked as NSDictionary) == (whole as NSDictionary),
                    "marking work as partly finished changes nothing else in its result")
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
            try require(finished.state == .completed && (saved.leftUndone == true) == !retry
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
        try require(saved.leftUndone == true && Set(checkpoint.effects.map(\.title)).count == 1
                    && Set(checkpoint.effects.map(\.outcome)) == ["done", "declined"] && checkpoint.effects.filter(\.undone).count == 1,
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
        try require(done.state == .completed && saved.leftUndone == nil && card.statusTitle == "Work done"
                    && saved.report.contains(NativeCompanionWorker.alreadyHappenedReason) && confirmed.service.count("water_bed") == 1,
                    "a step the person confirmed and the work proposed again is done, and its line still says it already happened")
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
            try require(checkpoint.effects.contains { $0.reason != nil && $0.undone == !retry }, "the refused step is undone until it works")
            try require(finished.state == .completed && (result.leftUndone == true) == !retry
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
            try require(done.state == .completed && (saved.leftUndone == true) == !finished
                        && card.statusTitle == (finished ? "Work done" : NativeTaskCardPresentation.partlyDoneTitle)
                        && saved.report.contains("Not run:") == !finished && service.count("garden_status") == 1,
                        "a retried lookup clears only its own successful result: \(variant)")
            try require(checkpoint.effects.count == (variant == "untracked" ? 0 : 1)
                        && checkpoint.effects.allSatisfy { $0.outcome == "not done" },
                        "a successful read does not add an effects history entry")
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
        try require(finished.state == .completed && result.leftUndone == true && checkpoint.effects.filter(\.undone).count == 1
                    && checkpoint.effects.contains { $0.outcome == "done" },
                    "a successful trash of the same path cannot resolve a failed folder creation")
    }

    static func sameAnswers() throws {
        let call = NativeTaskGenerationToolCall(id: "water", name: "water_bed", arguments: "{}")
        for spare in stride(from: 0, through: 400, by: 20) {
            var tracked = NativeCompanionCheckpoint()
            tracked.note(action: NativeCompanionCheckpoint.actionIdentity(toolID: "garden", function: "water_bed", arguments: "{}"), "Water a bed", "declined")
            var plain = tracked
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

    static func ended(undone: Bool, stop: String? = nil) throws -> NativeTaskSnapshot {
        var result: [String: Any] = ["kind": "companion_report", "query": "Plan the seed swap", "report": "Planned.", "sources": []]
        if undone { result["leftUndone"] = true }
        if let stop { result["stop"] = ["reason": stop, "step": "Email the club"] }
        return try snapshot(state: .completed, result: result)
    }

    static func namedSteps() async throws {
        var ended = NativeCompanionCheckpoint()
        func action(_ name: String) -> String { NativeCompanionCheckpoint.actionIdentity(toolID: "garden", function: name, arguments: "{}") }
        func saved(_ checkpoint: NativeCompanionCheckpoint) throws -> NativeTaskSnapshot {
            try snapshot(state: .completed, result: ["kind": "companion_report", "query": "Plan the seed swap", "report": "Planned.", "sources": [], "leftUndone": true],
                         checkpoint: NativeTaskStore.object(checkpoint.encoded()))
        }
        ended.note(action: action("plan"), kind: .fileEdits, "Edit a file: plan.md", "done")
        ended.note(action: action("email"), kind: .networkSends, "mail_send: token=garden-secret", "unconfirmed")
        ended.note(action: action("email"), kind: .networkSends, "mail_send: token=garden-secret", "declined")
        ended.note(action: action("print"), kind: .commands, "Run a command: print", "not done")
        ended.note(action: action("print"), kind: .commands, "Run a command: print", "done")
        ended.note(action: action("order"), kind: .serviceChanges, "Order seed trays", "not done")
        ended.note(action: action("order"), kind: .serviceChanges, "Order seed trays", "unconfirmed")
        let undone = CompanionTalkTools.undone(try saved(ended))
        try require(undone.left == NativeActionClass.networkSends.title && undone.unsure == NativeActionClass.serviceChanges.title,
                    "each step is named once by how its last try ended, only in the app's own words, and nothing that worked is named: \(undone)")
        ended.note(action: action("email"), "mail_send: token=garden-secret", "not done")
        try require(CompanionTalkTools.undone(try saved(ended)).left == nil, "a later try with no known kind doesn't bring back an earlier one")
        var older = NativeCompanionCheckpoint()
        older.effects = [NativeCompanionEffectNote(title: "Print a sheet", outcome: "not done"), NativeCompanionEffectNote(title: "Print a sheet", outcome: "done")]
        let unnamed = CompanionTalkTools.undone(try saved(older))
        try require(unnamed.left == nil && unnamed.unsure == nil, "work saved by an older build names no steps")
        var many = NativeCompanionCheckpoint()
        for index in 1...6 { many.note(action: action("edit-\(index)"), kind: .fileEdits, "Edit a file: \(index).md", "declined") }
        many.note(action: action("send"), kind: .networkSends, "Send", "declined")
        try require(CompanionTalkTools.undone(try saved(many)).left == "\(NativeActionClass.fileEdits.title) (6 steps); \(NativeActionClass.networkSends.title)",
                    "steps of one kind are counted together")
        let harness = try NativeCompanionHarness(rules: [.networkSends: .ask]) { messages in
            NativeCompanionScriptedModel.toolResults(messages).isEmpty ? NativeCompanionScriptedModel.call("water_bed", #"{"bed":"north"}"#, id: "water") : .text("Left the bed dry.")
        }
        let declinedID = try harness.create()
        try harness.reply(try await harness.runUntilSettled(), "decline")
        let declined = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: try await harness.runUntilSettled().checkpoint)
        try require(CompanionTalkTools.undone(try saved(declined)).left == NativeActionClass.networkSends.title, "a declined send is named as a send")
        let box = CompanionTalkBox(NativeActionClass.commands)
        var changing = NativeCompanionHarness.tools(harness.service, reconcile: false)[1]
        changing.classify = { _ in box.value }
        guard let context = await harness.environment.context("manual") else { throw NativeTaskFixture.Failure.assertion("The companion context is ready") }
        let record = try harness.store.get(try harness.create("Water the north bed again"))
        let run = NativeCompanionRun(task: record, dot: try NativeCompanionTaskPayload(assignment: "Water the north bed again", mode: "manual"),
                                     context: NativeCompanionWorkerContext(assistantName: nil, threadID: context.threadID, tools: [changing]),
                                     environment: harness.environment, model: { _, _, _, _, _, _ in .text("Done.") })
        let valid = NativeTaskGenerationToolCall(id: "water", name: changing.name, arguments: #"{"bed":"north"}"#)
        let broken = NativeTaskGenerationToolCall(id: "broken", name: changing.name, arguments: #"{"bed":"#)
        try require(run.kind(valid) == .commands && run.kind(broken) == nil, "a request that can't be read has no kind instead of a guessed one")
        guard let proposal = try harness.environment.ledger.records(taskID: declinedID).first?.proposal else {
            throw NativeTaskFixture.Failure.assertion("The declined step left its proposal")
        }
        box.value = .riskyCommands
        var refusedLater = NativeCompanionCheckpoint()
        _ = try run.refused(.staleGrants, call: valid, title: "Water a bed", proposal: proposal, &refusedLater)
        try require(refusedLater.effects.first?.kind == proposal.action.rawValue, "a step refused after its card keeps the kind its card had")
        var entry = CompanionTalkEntry(referenceID: UUID(), what: "Working on the seed swap", phase: .partlyFinished, why: nil, note: nil, question: nil, decisionID: nil,
                                       spoken: [:], buttonOnly: [:], canStop: false, date: 1)
        let plain = CompanionTalkCopy.line(entry)
        entry.leftUndone = undone.left
        entry.unsure = undone.unsure
        let named = CompanionTalkCopy.line(entry)
        try require(!plain.contains("left undone\":") && named.contains("\"left undone\": \"\(NativeActionClass.networkSends.title)\"") && named.contains("\"may not have happened\": \"\(NativeActionClass.serviceChanges.title)\""),
                    "the work list names them only when there are any: \(named)")
    }

    static func endedReplies() throws {
        try require(CompanionTalkTools.ended(try ended(undone: false)) == CompanionTalkCopy.alreadyFinished
                    && CompanionTalkTools.ended(try ended(undone: true)) == CompanionTalkCopy.alreadyEnded
                    && CompanionTalkTools.unstoppable(.finished) == CompanionTalkCopy.alreadyFinished
                    && CompanionTalkTools.unstoppable(.partlyFinished) == CompanionTalkCopy.alreadyEnded,
                    "a stop that arrives after partly finished work ended says it ended, not that it finished")
    }

    static func snapshot(state: NativeTaskState, result: [String: Any]?, checkpoint: [String: Any] = [:]) throws -> NativeTaskSnapshot {
        let request = try NativeResearchTaskRequest(dot: NativeCompanionTaskPayload(assignment: "Plan the seed swap", mode: "manual"))
        let payload = try JSONSerialization.jsonObject(with: nativeTaskEncoded(NativeResearchTaskPayload(request: request)))
        var object: [String: Any] = ["id": "w", "worker_type": "companion", "payload": payload, "state": state.rawValue, "checkpoint": checkpoint,
                                     "cancel_requested": false, "generation": 1, "updated_at": 1.0]
        object["result"] = result
        return try JSONDecoder().decode(NativeTaskSnapshot.self, from: NativeTaskClient.canonical(object))
    }

    @MainActor
    static func delivery() throws {
        let repository = try LocalChatRepository(inMemory: true)
        let work = try NativeTaskDeliverySelftest.work(repository, workerType: "companion")
        let partial = try NativeTaskDeliverySelftest.snapshot(work.reference, remote: work.remote, state: "completed", result: [
            "kind": "companion_report", "query": "Compare quiet reading spaces", "title": "Compare quiet reading spaces",
            "report": "Most of it is done.", "summary": "Most of it.", "sources": [],
            "leftUndone": true])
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
        let completions: [(Bool, String?, String, InterfaceIcon, OngoingWorkItem.Glyph, String)] = [
            (false, nil, "Work done", .done, .done, "checkmark.circle"),
            (true, nil, "Partly done", .stopped, .partly, "stop.circle"),
            (true, NativeTaskStop.left, "Needs you", .needsYou, .needsYou, "questionmark.circle"),
            (true, NativeTaskStop.declined, "Work stopped", .stopped, .partly, "stop.circle")
        ]
        for (undone, stop, title, icon, glyph, symbol) in completions {
            var result: [String: Any] = ["kind": "companion_report", "query": "Water the north bed", "report": "Checked the garden.",
                                         "sources": [], "shape": NativeCompanionShape.answer]
            if undone { result["leftUndone"] = true }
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
