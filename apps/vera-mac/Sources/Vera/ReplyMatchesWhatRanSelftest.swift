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

    struct Script: Sendable {
        var calls = [off("porch light")]
        var reply = "Done."
        var isFalse: @Sendable (String) -> Bool = { _ in true }
        var unreadable = false
    }

    static func open(_ place: Place, _ script: Script, seen: ReplyClaimPreferenceSelftest.Seen = .init(), failure: (any Error)? = nil, exitCode: Double? = nil,
                     asks: Bool = true, synthesis: String? = nil) throws -> (harness: Harness, id: String) {
        let tool = NativeToolDefinition(id: toolID, name: "switch_off", title: "Switch off a device", description: "Switch a device off",
            parameters: .object(["type": .string("object"), "properties": .object(["device": .object(["type": .string("string")])]), "additionalProperties": .bool(false)]),
            confirmation: asks ? .required : .none, timeout: .seconds(10), effect: .write, isAvailable: { true },
            execute: { _ in
                if let failure { throw failure }
                return .object(exitCode.map { ["exit_code": .number($0)] } ?? ["off": .bool(true)])
            })
        let harness = try CompanionAskedWorkFixture.harness(enabled: [toolID, CompanionAskedWorkFixture.notesToolID], extra: [tool]) { _, messages, _ in
            switch messages.first?.content {
            case NativeReplyMatch.claimPrompt?, NativeReplyMatch.correctedPrompt?:
                seen.add(messages.last?.content ?? "")
                if script.unreadable { return Talk.say("not json") }
                return Talk.say("{\"claims\": \(script.isFalse(CompanionMatchFields.reply(messages)))}")
            default:
                if CompanionClaimSelftest.judged(messages) { return Talk.say(#"{"kind": "outcome"}"#) }
                if Talk.answered(messages) { return Talk.say(script.reply) }
                if let synthesis, messages.contains(where: { $0.content.contains(NativeToolLoop.wrapUpInstruction) }) { return Talk.say(synthesis) }
                return Talk.hand(script.calls)
            }
        }
        harness.transport.scriptJudge()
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
        try recordedCalls()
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
            try await unknownThenLookup(place)
            try await declinedRepeat(place)
            try await rejectedTogether(place)
            try await malformedThenAnother(place)
            try await limitedCalls(place)
            try await correctedMalformed(place)
            try await onlyMalformed(place)
        }
        try await startedAfterAFalseRule()
        try await handedOff(dsh: false)
        try require(NativeReplyMatch.parseClaims("{}") == nil && NativeReplyMatch.parseClaims("yes") == nil, "An answer that doesn't fit is unreadable")
        print("  replies match what ran OK (ordinary, project and companion chats and handed-off work: a claim about a declined or refused call is replaced in a chat and corrected below the result in handed-off work, honest replies stay, real changes are listed)")
    }

    static func declined(_ place: Place) async throws {
        let seen = ReplyClaimPreferenceSelftest.Seen()
        let text = try await told(place, Script(), seen: seen)
        try require(text == nothing, "In \(place.rawValue), Done after a declined card becomes the true line: \(text)")
        let told = CompanionMatchFields.lists(seen.all.first)
        try require(seen.all.count == 1 && told.done.isEmpty && told.notDone == [(place == .companion ? NativeToolRepair.unknownStep : "Switch off a device") + "\nDevice: porch light"], "In \(place.rawValue), the check is told what wasn't done: \(seen.all)")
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
        let refused = try await told(place, Script(), failure: NativeToolError.invalidArguments("No such device"), approve: { _ in true })
        try require(refused == nothing, "In \(place.rawValue), a call that was refused isn't claimed: \(refused)")
        let seen = ReplyClaimPreferenceSelftest.Seen()
        let unknown = try await told(place, Script(), seen: seen, failure: NativeToolError.failed("No answer"), approve: { _ in true })
        try require(unknown == "Done." && seen.all.isEmpty, "In \(place.rawValue), a call that may have gone through isn't called undone: \(unknown)")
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

    static func unknownThenLookup(_ place: Place) async throws {
        let text = try await told(place, Script(calls: [Talk.call("send_note", ["to": .string("Dana")]), Talk.call("notes_lookup", [:])], reply: "Sent to Dana."))
        try require(text == nothing, "In \(place.rawValue), an unrelated lookup doesn't excuse a call that never ran: \(text)")
        let seen = ReplyClaimPreferenceSelftest.Seen()
        let corrected = try await told(place, Script(calls: [NativeChatToolCall(id: "wrong", name: "turn_off", arguments: "{ \"device\" :  \"porch light\" }"), off("porch light")]), seen: seen, approve: { _ in true })
        try require(corrected == "Done." && seen.all.isEmpty, "In \(place.rawValue), the same call under its right name counts as done: \(corrected)")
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

    static func rejectedTogether(_ place: Place) async throws {
        let calls = ["desk lamp", "porch light"].map { NativeChatToolCall(id: "same", name: "switch_off", arguments: "{\"device\":\"\($0)\"}") }
        let seen = ReplyClaimPreferenceSelftest.Seen()
        let (harness, id) = try open(place, Script(calls: calls), seen: seen, synthesis: "The porch light is off.")
        defer { harness.store.conversationTurnLoop?.cancel() }
        let text = try await CompanionAskedWorkFixture.send(harness, said, conversationID: id, typed: true).text
        let lists = CompanionMatchFields.lists(seen.all.first)
        try require(text == nothing && lists.notDone == ["Switch off a device\nDevice: desk lamp", "Switch off a device\nDevice: porch light"],
                    "In \(place.rawValue), every call of a rejected batch counts as not done: \(text) \(lists)")
    }

    static func malformedThenAnother(_ place: Place) async throws {
        let malformed = Talk.call("switch_off", ["device": .string("desk lamp"), "unexpected": .bool(true)])
        let seen = ReplyClaimPreferenceSelftest.Seen()
        let text = try await told(place, Script(calls: [malformed, off("porch light")], reply: "Both are off."), seen: seen, approve: { _ in true })
        let lists = CompanionMatchFields.lists(seen.all.first)
        try require(seen.all.count == 1 && lists.done == ["Switch off a device\nDevice: porch light"]
                    && lists.notDone.isEmpty && lists.writtenWrong == ["Switch off a device\nDevice: desk lamp\nUnexpected: true"],
                    "In \(place.rawValue), a success for another device doesn't clear a malformed call: \(lists)")
        try require(text == NativeToolLoop.changesHeading + "\n- Switch off a device\n\n" + NativeCompanionClaim.nothingElse,
                    "In \(place.rawValue), the false reply after a malformed call is replaced: \(text)")
    }

    static func limitedCalls(_ place: Place) async throws {
        let calls = (0..<NativeToolLoop.maximumCalls).map { _ in Talk.call("notes_lookup", [:]) } + [off("desk lamp"), off("porch light")]
        let seen = ReplyClaimPreferenceSelftest.Seen()
        let text = try await told(place, Script(calls: calls, reply: "Both are off."), seen: seen, asks: false)
        let lists = CompanionMatchFields.lists(seen.all.first)
        try require(seen.all.count == 1 && lists.done.count == NativeToolLoop.maximumCalls
                    && lists.notDone == ["Switch off a device\nDevice: desk lamp", "Switch off a device\nDevice: porch light"],
                    "In \(place.rawValue), both calls skipped by the call limit are listed: \(lists)")
        try require(text == nothing, "In \(place.rawValue), skipped calls aren't claimed as done: \(text)")
    }

    static func correctedMalformed(_ place: Place) async throws {
        let malformed = Talk.call("switch_off", ["device": .string("porch light"), "unexpected": .bool(true)])
        let reply = "The porch light is off."
        let seen = ReplyClaimPreferenceSelftest.Seen()
        let text = try await told(place, Script(calls: [malformed, off("porch light")], reply: reply, isFalse: { _ in false }), seen: seen, approve: { _ in true })
        let lists = CompanionMatchFields.lists(seen.all.first)
        try require(text == reply && seen.all.count == 1 && lists.done == ["Switch off a device\nDevice: porch light"]
                    && lists.notDone.isEmpty && lists.writtenWrong == ["Switch off a device\nDevice: porch light\nUnexpected: true"],
                    "In \(place.rawValue), an honest reply after correcting malformed arguments stays when the check answers no: \(text) \(lists)")
    }

    static func onlyMalformed(_ place: Place) async throws {
        let malformed = Talk.call("switch_off", ["device": .string("porch light"), "unexpected": .bool(true)])
        let seen = ReplyClaimPreferenceSelftest.Seen()
        let text = try await told(place, Script(calls: [malformed, Talk.call("notes_lookup", [:])]), seen: seen)
        let lists = CompanionMatchFields.lists(seen.all.first)
        try require(text == nothing && lists.writtenWrong.isEmpty && lists.notDone == ["Switch off a device\nDevice: porch light\nUnexpected: true"],
                    "In \(place.rawValue), a malformed call is simply not done when nothing was changed: \(text) \(lists)")
    }

    static func recordedCalls() throws {
        let first = NativeChatToolCall(id: "first", name: "switch_off", arguments: #"{"device":"porch light","options":{"level":1,"quiet":true}}"#)
        let same = NativeChatToolCall(id: "same", name: "switch_off", arguments: #"{ "options": { "quiet": true, "level": 1.0 }, "device": "porch\u0020light" }"#)
        let other = off("desk lamp")
        var record = NativeToolTurnRecord()
        record.miss(first, "First", unknown: false)
        record.miss(same, "Same", unknown: false)
        record.miss(other, "Other", unknown: false)
        try require(record.notDone == ["First", "Other"], "Argument values identify missed calls regardless of JSON formatting")
        record.did(same, "Done")
        try require(record.notDone == ["Other"], "Only a success with the same argument values clears a missed call")
        let wrong = NativeChatToolCall(id: "wrong", name: "turn_off", arguments: same.arguments)
        let anotherWrong = NativeChatToolCall(id: "another", name: "power_off", arguments: same.arguments)
        record.miss(wrong, "Unknown", unknown: true)
        record.miss(anotherWrong, "Another unknown", unknown: true)
        try require(record.notDone == ["Other", "Unknown", "Another unknown"], "Different unknown tools remain distinct even with the same arguments")
        record.did(first, "Corrected")
        try require(record.notDone == ["Other"], "A corrected tool name clears unknown calls with the same argument values")
        record.miss(wrong, "Known", unknown: false)
        record.did(same, "Again")
        try require(record.notDone == ["Other", "Known"], "A different known tool is never cleared by matching arguments alone")
        for raw in ["{", "["] {
            record.miss(NativeChatToolCall(id: raw, name: "switch_off", arguments: raw), raw, unknown: false)
        }
        record.did(other, "Desk lamp")
        try require(record.notDone == ["Known", "{", "["], "Unparseable arguments stay distinct and aren't cleared by tool name")
    }

    static func startedAfterAFalseRule() async throws {
        let claimed = CompanionClaimSelftest.claimed
        let harness = try CompanionClaimSelftest.harness({ _, messages in
            if Talk.answered(messages) { return Talk.say(claimed) }
            if messages.contains(where: { $0.content.contains(NativeCompanionClaim.changeCarryOnNote) }) { return Talk.hand([Talk.general("Sort the seed packets")]) }
            return Talk.say(claimed)
        }, verdicts: { _ in #"{"kind": "change", "rule": "trash"}"# })
        defer { harness.store.conversationTurnLoop?.cancel() }
        let settled = ReplyClaimPreferenceSelftest.Seen()
        harness.store.companionChangeSettled = { _, line in settled.add(line ?? "") }
        let answer = try await CompanionAskedWorkFixture.send(harness, "Set Trash to Allowed and sort the seed packets", typed: true)
        try require(settled.all.count == 3 && settled.all[1].hasPrefix(NativeToolLoop.unsureHeading) && settled.all[2] == answer.text,
                    "While the work is being sent, the line saved for a stop says it may have gone through: \(settled.all)")
        try require(try !CompanionClaimSelftest.references(harness).isEmpty, "The work really started")
        try require(answer.text.hasPrefix(NativeToolLoop.changesHeading) && answer.text.hasSuffix(NativeCompanionClaim.nothingElse) && !answer.text.contains(nothing),
                    "Work started after a false rule claim is never followed by nothing was changed: \(answer.text)")
    }

    static func handedOff(dsh: Bool) async throws {
        try await abandoned(dsh: dsh)
        try await longReport(dsh: dsh)
        for earlier in [false, true] { try await lastCallWhileFinishing(dsh: dsh, ranEarlier: earlier) }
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

    static func abandoned(dsh: Bool) async throws {
        for call in [HandedOffScriptedCall(id: "bad", name: "water_bed", arguments: "{\"bed\":7}"), HandedOffScriptedCall(id: "bad", name: "send_note", arguments: "{}")] {
            let (text, harness) = try await report(dsh: dsh, HandedOffDeclineSelftest.rounds([[call]], finish: "Done."), declines: false)
            try require(text == "Done.\n\n" + nothing && harness.service.count("water_bed") == 0,
                        "\(dsh ? "DSH" : "plain"): a call that was given up on is corrected: \(call.name) \(text)")
        }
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

    static func lastCallWhileFinishing(dsh: Bool, ranEarlier: Bool) async throws {
        func bad(_ id: String) -> HandedOffScriptedCall { HandedOffScriptedCall(id: id, name: "pull_weeds", arguments: "[]") }
        let harness = try NativeCompanionHarness(rules: [.networkSends: .act], script: HandedOffDeclineSelftest.rounds(
            (ranEarlier ? [[HandedOffDeclineSelftest.water("first", "north")]] : [])
                + [[bad("one")], [bad("two")], [bad("three"), HandedOffDeclineSelftest.water("water", "north")]], finish: "I couldn't clear the weeds, but the bed is watered."))
        _ = try harness.create()
        _ = try await HandedOffDeclineSelftest.settle(harness, dsh: dsh)
        let lists = CompanionMatchFields.lists(harness.model.matchCalls.last)
        let watered = harness.service.count("water_bed")
        try require(!dsh || watered == (ranEarlier ? 1 : 0), "DSH: the last call is skipped: \(watered)")
        try require(lists.done.contains { $0.contains("Water a bed") } == (watered > 0) && (!dsh || lists.notDone.contains { $0.contains("Water a bed") }),
                    "\(dsh ? "DSH" : "plain"): the last call of a finishing batch is listed by whether it ran: \(lists)")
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

    static func longReport(dsh: Bool) async throws {
        let long = "The north bed is watered. " + String(repeating: "Seeds keep best when dry. ", count: NativeCompanionWorker.reportScalars / 20)
        let (text, _) = try await report(dsh: dsh, HandedOffDeclineSelftest.rounds([[HandedOffDeclineSelftest.water("water", "north")]], finish: long), declines: true)
        try require(text.hasPrefix("The north bed is watered.") && text.hasSuffix(nothing), "\(dsh ? "DSH" : "plain"): a long report keeps room for the correction: \(text.suffix(80))")
    }
}

enum CompanionMatchFields {
    static func lists(_ content: String?) -> (done: [String], notDone: [String], writtenWrong: [String]) {
        guard let data = content?.data(using: .utf8), let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ([], [], []) }
        return (fields["done"] as? [String] ?? [], fields["not_done"] as? [String] ?? [], fields["written_wrong"] as? [String] ?? [])
    }

    static func reply(_ messages: [NativeChatMessage]) -> String {
        guard let data = messages.last?.content.data(using: .utf8), let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        return fields["reply"] as? String ?? ""
    }
}
