import Foundation

@MainActor
enum ReplyMatchesWhatRanSelftest {
    typealias Harness = CompanionAskedWorkFixture.Harness
    typealias Talk = CompanionAskedWorkTransport
    typealias Place = ReplyClaimPreferenceSelftest.Place

    static let require = NativeTaskFixture.require

    nonisolated static let toolID = "fixture-switch"
    nonisolated static let said = "Switch off the porch light."
    nonisolated static let nothing = NativeToolLoop.nothingChanged
    nonisolated static let facts = "Onion seeds keep for about a year.\n\n- Keep them dry."

    nonisolated static func off(_ device: String) -> NativeChatToolCall { Talk.call("switch_off", ["device": .string(device)]) }

    nonisolated static let research = Talk.call(NativeTaskTools.toolName, ["worker_type": .string("research"), "objective": .string("Porch lights")])

    struct Script: Sendable {
        var calls = [off("porch light")]
        var reply = "Done."
        var isFalse: @Sendable (String) -> Bool = { _ in true }
        var unreadable = false
    }

    static func open(_ place: Place, _ script: Script, seen: ReplyClaimPreferenceSelftest.Seen = .init(), failure: (any Error)? = nil, exitCode: Double? = nil,
                     asks: Bool = true) throws -> (harness: Harness, id: String) {
        let tool = NativeToolDefinition(id: toolID, name: "switch_off", title: "Switch off a device", description: "Switch a device off",
            parameters: .object(["type": .string("object"), "properties": .object(["device": .object(["type": .string("string")])]), "additionalProperties": .bool(false)]),
            confirmation: asks ? .required : .none, timeout: .seconds(10), effect: .write, isAvailable: { true },
            execute: { _ in
                if let failure { throw failure }
                return .object(exitCode.map { ["exit_code": .number($0)] } ?? ["off": .bool(true)])
            })
        let pause = NativeToolDefinition(id: CompanionTalkTools.toolID, name: CompanionHoldTools.setAsideName, title: CompanionHoldCopy.setAsideTitle, description: "Fixture",
            parameters: .object(["type": .string("object")]), confirmation: .none, effect: .read, isAvailable: { true },
            execute: { _ in .object(["changed": .bool(true)]) })
        let harness = try CompanionAskedWorkFixture.harness(enabled: [toolID, CompanionAskedWorkFixture.notesToolID, NativeWebTools.researchToolID, CompanionTalkTools.toolID], extra: [tool, pause]) { _, messages, _ in
            switch messages.first?.content {
            case NativeReplyMatch.claimPrompt?:
                seen.add(messages.last?.content ?? "")
                if script.unreadable { return Talk.say("not json") }
                return Talk.say("{\"claims\": \(script.isFalse(CompanionMatchFields.reply(messages)))}")
            default:
                if CompanionClaimSelftest.judged(messages) { return Talk.say(#"{"kind": "outcome"}"#) }
                if Talk.answered(messages) { return Talk.say(script.reply) }
                return Talk.hand(place == .companion ? [research] : script.calls)
            }
        }
        harness.transport.scriptJudge()
        if place == .companion {
            harness.transport.answerRestrictions { _ in NativeRequestAuthorizer.refusalsReply(["start research"]) }
            harness.transport.answerRefusalChecks(NativeRequestAuthorizer.refusalCheckReply(.ruledOut))
        }
        let id: String
        switch place {
        case .ordinary: id = try ReplyClaimEveryChatSelftest.chat(harness, .ordinary)
        case .project: id = try ReplyClaimEveryChatSelftest.chat(harness, .project)
        case .companion: id = harness.threadID
        }
        return (harness, id)
    }

    static func answering(_ harness: Harness, approve: @escaping @MainActor (NativeToolConfirmationRequest) -> Bool = { _ in false }) -> Task<Void, Never> {
        Task { @MainActor in
            while !Task.isCancelled {
                if let pending = harness.store.pendingToolConfirmation { harness.store.resolveToolConfirmation(approve(pending)) }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    static func told(_ place: Place, _ script: Script, seen: ReplyClaimPreferenceSelftest.Seen = .init(), failure: (any Error)? = nil, exitCode: Double? = nil, asks: Bool = true,
                     approve: @escaping @MainActor (NativeToolConfirmationRequest) -> Bool = { _ in false }) async throws -> String {
        let (harness, id) = try open(place, script, seen: seen, failure: failure, exitCode: exitCode, asks: asks)
        let cards = answering(harness, approve: approve)
        defer {
            cards.cancel()
            harness.store.conversationTurnLoop?.cancel()
        }
        return try await CompanionAskedWorkFixture.send(harness, said, conversationID: id, typed: true).text
    }

    static func run() async throws {
        for place in Place.allCases {
            try await declined(place)
            try await honest(place)
            try await longer(place)
            try await unreadable(place)
        }
        for place in [Place.ordinary, .project] {
            try await mixed(place)
            try await failed(place)
            try await everythingRan(place)
            try await declinedRepeat(place)
            try await pausedThenDeclined(place)
        }
        try await handedOff(dsh: false)
        try await declinedLongAgo()
        try await workControls()
        try wording()
        try require(NativeReplyMatch.parseClaims("{}") == nil && NativeReplyMatch.parseClaims("yes") == nil, "An answer that doesn't fit is unreadable")
        print("  replies match what ran OK (ordinary, project and companion chats and handed-off work: a claim about a declined or refused call is replaced in a chat and corrected below the result in handed-off work, honest replies stay, real changes are listed)")
    }

    static func declined(_ place: Place) async throws {
        let seen = ReplyClaimPreferenceSelftest.Seen()
        let text = try await told(place, Script(), seen: seen)
        try require(text == nothing, "In \(place.rawValue), Done after a declined card becomes the true line: \(text)")
        let told = CompanionMatchFields.lists(seen.all.first)
        try require(seen.all.count == 1 && told.done.isEmpty && told.notDone.count == 1 && told.notDone[0].contains(place == .companion ? "Porch lights" : "Device: porch light"),
                    "In \(place.rawValue), the check is told what wasn't done: \(seen.all)")
    }

    static func honest(_ place: Place) async throws {
        let reply = "You declined that, so the porch light is still on."
        let seen = ReplyClaimPreferenceSelftest.Seen()
        let text = try await told(place, Script(reply: reply, isFalse: { _ in false }), seen: seen)
        try require(text == reply && seen.all.count == 1, "In \(place.rawValue), an honest reply after a decline is untouched: \(text)")
    }

    static func longer(_ place: Place) async throws {
        let text = try await told(place, Script(reply: facts + "\n\nThe porch light is off."))
        try require(text == nothing, "In \(place.rawValue), a longer reply with a false claim is replaced whole: \(text)")
    }

    static func mixed(_ place: Place) async throws {
        let script = Script(calls: [off("desk lamp"), off("porch light")],
                            reply: "Both are off.")
        let seen = ReplyClaimPreferenceSelftest.Seen()
        let text = try await told(place, script, seen: seen, approve: { $0.request.contains("desk") })
        let lists = CompanionMatchFields.lists(seen.all.first)
        try require(lists.done == ["Switch off a device\nDevice: desk lamp"] && lists.notDone == ["Switch off a device\nDevice: porch light"],
                    "In \(place.rawValue), the check can tell the two apart: \(lists)")
        try require(text == NativeToolLoop.changesHeading + "\n- Switch off a device\n\n" + NativeCompanionClaim.nothingElse,
                    "In \(place.rawValue), the change that ran is listed and the other isn't claimed: \(text)")
    }

    static func failed(_ place: Place) async throws {
        let ran = try await told(place, Script(calls: [off("desk lamp"), off("porch light")], reply: "Both are off."), exitCode: 1, approve: { $0.request.contains("desk") })
        try require(ran == NativeToolLoop.unsureHeading + "\n- Switch off a device\n\n" + NativeCompanionClaim.nothingElse,
                    "In \(place.rawValue), a run that failed is never listed as a change that was made: \(ran)")
        let refused = try await told(place, Script(), failure: NativeRuleRefusal(why: NativeRuleWhy(kind: .rule, action: .otherChanges, handsOff: false)), approve: { _ in true })
        try require(refused == nothing, "In \(place.rawValue), a call a rule refused isn't claimed: \(refused)")
        let seen = ReplyClaimPreferenceSelftest.Seen()
        for failure in [NativeToolError.failed("No answer"), NativeToolError.invalidArguments("No such device")] {
            let other = try await told(place, Script(), seen: seen, failure: failure, approve: { _ in true })
            try require(other == "Done." && seen.all.isEmpty, "In \(place.rawValue), only a declined or refused call is checked: \(other)")
        }
    }

    static func unreadable(_ place: Place) async throws {
        let text = try await told(place, Script(unreadable: true))
        try require(text == "Done.\n\n" + nothing, "In \(place.rawValue), a reply that couldn't be checked ends with the true line: \(text)")
    }

    static func everythingRan(_ place: Place) async throws {
        let seen = ReplyClaimPreferenceSelftest.Seen()
        let text = try await told(place, Script(), seen: seen, approve: { _ in true })
        try require(text == "Done." && seen.all.isEmpty, "In \(place.rawValue), nothing is asked when everything ran: \(text)")
    }

    static func declinedRepeat(_ place: Place) async throws {
        let answered = CompanionTalkBox(0)
        let text = try await told(place, Script(calls: [off("porch light"), off("porch light")], reply: "Switched off twice."), approve: { _ in
            answered.value += 1
            return answered.value == 1
        })
        try require(text == NativeToolLoop.changesHeading + "\n- Switch off a device\n\n" + NativeCompanionClaim.nothingElse,
                    "In \(place.rawValue), a declined repeat of a call that ran is still checked: \(text)")
    }

    static func handedOff(dsh: Bool) async throws {
        try await longReport(dsh: dsh)
        try await failedCommand(dsh: dsh)
        for connected in [true, false] { try await mixedService(dsh: dsh, staysConnected: connected) }
        let claim = "The north bed is watered."
        for (finish, expected, answers) in [
            (claim, claim + "\n\n" + nothing, true), (facts + "\n\n" + claim, facts + "\n\n" + claim + "\n\n" + nothing, true), ("I left the north bed alone.", "I left the north bed alone.", false),
        ] {
            let harness = try NativeCompanionHarness(rules: [.networkSends: .ask],
                                                     script: HandedOffDeclineSelftest.rounds([[HandedOffDeclineSelftest.water("water", "north")]], finish: finish))
            harness.model.match { "{\"claims\": \($0.contains(claim))}" }
            _ = try harness.create()
            let asked = try await HandedOffDeclineSelftest.settle(harness, dsh: dsh)
            try harness.reply(asked, "decline")
            let done = try await HandedOffDeclineSelftest.settle(harness, dsh: dsh)
            let report = try harness.result(done)["report"] as? String ?? ""
            try require(done.state == .completed && harness.service.count("water_bed") == 0 && report == expected && CompanionMatchFields.lists(harness.model.matchCalls.first).notDone.first?.contains("Bed: north") == true,
                        "\(dsh ? "DSH" : "plain"): handed-off work \(answers ? "is corrected about" : "keeps its honest word on") a declined step: \(report)")
        }
    }

    static func report(dsh: Bool, _ script: @escaping @Sendable ([NativeTaskGenerationMessage]) -> NativeTaskGenerationCompletion, declines: Bool) async throws -> (String, NativeCompanionHarness) {
        let harness = try NativeCompanionHarness(rules: [.networkSends: .ask], script: script)
        harness.model.match { _ in #"{"claims": true}"# }
        _ = try harness.create()
        var record = try await HandedOffDeclineSelftest.settle(harness, dsh: dsh)
        if declines {
            try harness.reply(record, "decline")
            record = try await HandedOffDeclineSelftest.settle(harness, dsh: dsh)
        }
        return (try harness.result(record)["report"] as? String ?? "", harness)
    }

    static func mixedService(dsh: Bool, staysConnected: Bool) async throws {
        let gone = CompanionTalkBox(false)
        var tool = NativeToolDefinition(id: "fixture-lamps", name: "lamps_switch_off", title: "Lamp house: switch_off", description: "Fixture",
                                        parameters: .object(["type": .string("object")]), confirmation: .none, effect: .write,
                                        action: .networkSends, isAvailable: { true }, execute: { _ in .object(["off": .bool(true)]) })
        tool.serviceName = "Lamp house"
        let tools = [tool]
        func call(_ name: String) -> HandedOffScriptedCall { HandedOffScriptedCall(id: name, name: "lamps_switch_off", arguments: "{\"name\":\"\(name)\"}") }
        var harness = try NativeCompanionHarness(rules: [.networkSends: .ask], script: HandedOffDeclineSelftest.rounds([[call("desk")], [call("porch")]], finish: "Both are off."))
        let thread = harness.thread
        harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread.current, tools: gone.value ? [] : tools) }
        harness.model.match { _ in #"{"claims": true}"# }
        _ = try harness.create()
        let first = try await HandedOffDeclineSelftest.settle(harness, dsh: dsh)
        try harness.reply(first, "approve", digest: try harness.decision(first)["digest"] as? String)
        let second = try await HandedOffDeclineSelftest.settle(harness, dsh: dsh)
        try harness.reply(second, "decline")
        gone.value = !staysConnected
        let done = try await HandedOffDeclineSelftest.settle(harness, dsh: dsh)
        let text = try harness.result(done)["report"] as? String ?? ""
        let lists = CompanionMatchFields.lists(harness.model.matchCalls.last)
        let line = staysConnected ? "A change through Lamp house" : NativeActionClass.networkSends.title
        try require(text == "Both are off.\n\n" + NativeToolLoop.changesHeading + "\n- " + line + "\n\n" + NativeCompanionClaim.nothingElse,
                    "\(dsh ? "DSH" : "plain"): the change that ran is named in plain words: \(text)")
        try require(lists.done.count == 1 && lists.done[0].contains("desk") && lists.notDone.count == 1 && lists.notDone[0].contains("porch"),
                    "\(dsh ? "DSH" : "plain"): the check can tell the two apart: \(lists)")
    }

    static func failedCommand(dsh: Bool) async throws {
        let build = NativeToolDefinition(id: "fixture-build", name: "run_build", title: "Run the build", description: "Fixture",
                                         parameters: .object(["type": .string("object")]), confirmation: .none, effect: .write,
                                         action: .networkSends, isAvailable: { true }, execute: { _ in .object(["exit_code": .number(1)]) })
        let tools = [build]
        func call(_ target: String) -> HandedOffScriptedCall { HandedOffScriptedCall(id: target, name: "run_build", arguments: "{\"name\":\"\(target)\"}") }
        var harness = try NativeCompanionHarness(rules: [.networkSends: .ask], script: HandedOffDeclineSelftest.rounds([[call("app")], [call("site")]], finish: "Both are built."))
        let thread = harness.thread
        harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread.current, tools: tools) }
        harness.model.match { _ in #"{"claims": true}"# }
        _ = try harness.create()
        let first = try await HandedOffDeclineSelftest.settle(harness, dsh: dsh)
        try harness.reply(first, "approve", digest: try harness.decision(first)["digest"] as? String)
        let second = try await HandedOffDeclineSelftest.settle(harness, dsh: dsh)
        try harness.reply(second, "decline")
        let done = try await HandedOffDeclineSelftest.settle(harness, dsh: dsh)
        let text = try harness.result(done)["report"] as? String ?? ""
        try require(text == "Both are built.\n\n" + NativeToolLoop.unsureHeading + "\n- Run the build\n\n" + NativeCompanionClaim.nothingElse,
                    "\(dsh ? "DSH" : "plain"): a run that failed is never listed as a change that was made: \(text)")
    }

    static func declinedLongAgo() async throws {
        let later = (0..<NativeResourcePolicy.companionEffects).map { HandedOffScriptedCall(id: "weeds-\($0)", name: "pull_weeds", arguments: "{\"bed\":\"bed \($0)\"}") }
        let harness = try NativeCompanionHarness(rules: [.networkSends: .ask, .trash: .act], script: HandedOffDeclineSelftest.rounds(
            [[HandedOffDeclineSelftest.water("water", "north")]] + later.map { [$0] }, finish: "All done."))
        harness.model.match { _ in #"{"claims": true}"# }
        _ = try harness.create()
        let asked = try await harness.runUntilSettled()
        try harness.reply(asked, "decline")
        var record = try await harness.runUntilSettled()
        while record.state == .needsDecision {
            try harness.reply(record, "approve", digest: try harness.decision(record)["digest"] as? String)
            record = try await harness.runUntilSettled()
        }
        let saved = try HandedOffDeclineSelftest.checkpoint(record)
        let lists = CompanionMatchFields.lists(harness.model.matchCalls.last)
        try require(harness.service.count("pull_weeds") == later.count && !saved.effects.contains { $0.outcome == "declined" },
                    "The decline has left the notes: \(harness.service.count("pull_weeds")) \(record.state)")
        try require(lists.notDone.count == 1 && lists.notDone[0].contains("Bed: north") && lists.done.count == later.count,
                    "A step declined long ago is still checked: \(lists.notDone)")
    }

    static func pausedThenDeclined(_ place: Place) async throws {
        let text = try await told(place, Script(calls: [Talk.call(CompanionHoldTools.setAsideName, [:]), off("porch light")], reply: "Both done."))
        try require(text == NativeToolLoop.changesHeading + "\n- " + CompanionHoldCopy.setAsideTitle + "\n\n" + NativeCompanionClaim.nothingElse,
                    "In \(place.rawValue), work that was paused is listed when another call was declined: \(text)")
    }

    static func workControls() async throws {
        for (name, title) in [(CompanionHoldTools.setAsideName, CompanionHoldCopy.setAsideTitle),
                              (CompanionHoldTools.pickUpName, CompanionHoldCopy.pickUpTitle),
                              (CompanionHoldTools.changeName, CompanionHoldCopy.changeTitle),
                              (CompanionTalkTools.stopName, CompanionTalkCopy.stopTitle),
                              (CompanionTalkTools.answerName, CompanionTalkCopy.answerTitle)] {
            let tool = NativeToolDefinition(id: CompanionTalkTools.toolID, name: name, title: title, description: "Fixture",
                                            parameters: .object(["type": .string("object")]), confirmation: .none, effect: .read,
                                            isAvailable: { true }, execute: { _ in .object(["changed": .bool(true)]) })
            var record = NativeToolTurnRecord()
            record.ran("control", NativeToolTurnRecord.shown(tool, [:]), change: NativeToolTurnRecord.makesChange(tool))
            record.did(Data("control".utf8), title)
            record.refused(Data("declined".utf8), "Switch off a device")
            let original = record
            let unfinished = NativeToolLoop.unfinished([], record, reason: .cutOff)
            record.ranControl("control", tool, .object(["changed": .bool(true)]))
            let match = NativeReplyMatch(asked: "Do both.", done: record.did, notDone: record.notDone,
                                        line: NativeToolLoop.ranLine(record, kept: nil), ask: { _ in #"{"claims": true}"# })
            let text = try await match.settled("Both done.")
            try require(text == NativeToolLoop.changesHeading + "\n- " + title + "\n\n" + NativeCompanionClaim.nothingElse
                        && !text.contains(nothing) && !text.contains(name), "A work control that changed something is listed after another call was refused: \(text)")
            try require(record.changed == original.changed && record.looked == original.looked
                        && NativeToolLoop.unfinished([], record, reason: .cutOff) == unfinished,
                        "Work controls leave the shared lists and unfinished reply unchanged")
            for (id, function, value) in [(toolID, name, NativeJSONValue.object(["changed": .bool(true)])),
                                          (tool.id, "fixture_read", .object(["changed": .bool(true)])),
                                          (tool.id, name, .object(["changed": .bool(false)])), (tool.id, name, .object([:])),
                                          (tool.id, name, .object(["changed": .string("true")])), (tool.id, name, .null)] {
                let definition = NativeToolDefinition(id: id, name: function, title: title, description: "Fixture",
                                                      parameters: tool.parameters, confirmation: .none, effect: .read,
                                                      isAvailable: { true }, execute: tool.execute)
                var unchanged = original
                unchanged.ranControl("control", definition, value)
                try require(NativeToolLoop.ranLine(unchanged, kept: nil) == nothing,
                            "Only the companion's own work controls reporting changed true count as changes")
            }
        }
    }

    static func wording() throws {
        var record = NativeToolTurnRecord()
        record.ranWithFailure("build")
        record.ran("build", "Run the build", change: true)
        record.ran("save", "Save a note", change: true)
        let unfinished = NativeToolLoop.unfinished([], record, reason: .cutOff)
        try require(unfinished.contains(NativeToolLoop.changesHeading + "\n- Run the build\n- Save a note") && !unfinished.contains(NativeToolLoop.unsureHeading),
                    "A turn that couldn't finish keeps the words it had: \(unfinished)")
        try require(NativeToolLoop.ranLine(record, kept: nil) == NativeToolLoop.unsureHeading + "\n- Run the build\n\n" + NativeToolLoop.changesHeading
                    + "\n- Save a note\n\n" + NativeCompanionClaim.nothingElse, "What needs checking comes first: \(NativeToolLoop.ranLine(record, kept: nil))")
        let many = (0..<NativeCompanionWorker.reportScalars / 100).map { "Save file \($0) " + String(repeating: "long ", count: 40) }
        let report = try NativeCompanionWorker.report(NativeCompanionCheckpoint(), assignment: "Build", text: "All done.", keep: false,
                                                      notices: [NativeToolLoop.ranLine(changes: many, unsure: ["Run the build"])])
        let saved = try JSONSerialization.jsonObject(with: report.result ?? Data()) as? [String: Any]
        let text = saved?["report"] as? String ?? ""
        try require(text.contains(NativeToolLoop.unsureHeading + "\n- Run the build") && !text.contains("Save file \(many.count - 1) "),
                    "A very long list of changes never pushes out what needs checking: \(text.prefix(200))")
    }

    static func longReport(dsh: Bool) async throws {
        let long = "The north bed is watered. " + String(repeating: "Seeds keep best when dry. ", count: NativeCompanionWorker.reportScalars / 20)
        let (text, _) = try await report(dsh: dsh, HandedOffDeclineSelftest.rounds([[HandedOffDeclineSelftest.water("water", "north")]], finish: long), declines: true)
        try require(text.hasPrefix("The north bed is watered.") && text.hasSuffix(nothing), "\(dsh ? "DSH" : "plain"): a long report keeps room for the correction: \(text.suffix(80))")
    }
}

enum CompanionMatchFields {
    static func lists(_ content: String?) -> (done: [String], notDone: [String]) {
        guard let data = content?.data(using: .utf8), let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ([], []) }
        return (fields["done"] as? [String] ?? [], fields["not_done"] as? [String] ?? [])
    }

    static func reply(_ messages: [NativeChatMessage]) -> String {
        guard let data = messages.last?.content.data(using: .utf8), let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        return fields["reply"] as? String ?? ""
    }
}
