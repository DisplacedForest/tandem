import Foundation

@MainActor
enum ReplyMatchesWhatRanSelftest {
    typealias Harness = CompanionAskedWorkFixture.Harness
    typealias Talk = CompanionAskedWorkTransport
    typealias Place = ReplyClaimPreferenceSelftest.Place

    static let require = NativeTaskFixture.require

    nonisolated static let toolID = "fixture-switch"
    nonisolated static let said = "Switch off the porch light."
    nonisolated static let dry = "Not run: Water a bed."
    nonisolated static let facts = "Onion seeds keep for about a year.\n\n- Keep them dry."

    nonisolated static func off(_ device: String) -> NativeChatToolCall { Talk.call("switch_off", ["device": .string(device)]) }

    nonisolated static let research = Talk.call(NativeTaskTools.toolName, ["worker_type": .string("research"), "objective": .string("Porch lights"), NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)])

    nonisolated static func line(_ place: Place) -> String { "Not run: " + NativeToolLoop.escapedEvidence(NativeTaskTools.title) + "." }

    nonisolated static func shown(_ place: Place, _ reply: String) -> String { place == .companion ? line(place) : reply }

    struct Script: Sendable {
        var calls = [off("porch light")]
        var reply = "Done."
        var isFalse: @Sendable (String) -> Bool = { _ in true }
        var unreadable = false
    }

    static func open(_ place: Place, _ script: Script, seen: ReplyClaimPreferenceSelftest.Seen = .init(), failure: (any Error)? = nil,
                     asks: Bool = true) throws -> (harness: Harness, id: String) {
        let tool = NativeToolDefinition(id: toolID, name: "switch_off", title: "Switch off a device", description: "Switch a device off",
            parameters: .object(["type": .string("object"), "properties": .object(["device": .object(["type": .string("string")])]), "additionalProperties": .bool(false)]),
            confirmation: asks ? .required : .none, timeout: .seconds(10), effect: .write, isAvailable: { true },
            execute: { _ in
                if let failure { throw failure }
                return .object(["off": .bool(true)])
            })
        let harness = try CompanionAskedWorkFixture.harness(enabled: [toolID, CompanionAskedWorkFixture.notesToolID, NativeWebTools.researchToolID], extra: [tool]) { _, messages, _ in
            switch messages.first?.content {
            case NativeReplyMatch.claimPrompt?:
                seen.add(messages.last?.content ?? "")
                if script.unreadable { return Talk.say("not json") }
                return Talk.say("{\"claims\": \(script.isFalse(CompanionMatchFields.reply(messages)))}")
            default:
                if CompanionClaimSelftest.judged(messages) { return Talk.say(#"{"kind": "outcome"}"#) }
                if Talk.answered(messages) || OrdinaryReplyWordsSelftest.corrected(messages) { return Talk.say(script.reply) }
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

    static func told(_ place: Place, _ script: Script, seen: ReplyClaimPreferenceSelftest.Seen = .init(), failure: (any Error)? = nil, asks: Bool = true,
                     approve: @escaping @MainActor (NativeToolConfirmationRequest) -> Bool = { _ in false }) async throws -> String {
        let (harness, id) = try open(place, script, seen: seen, failure: failure, asks: asks)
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
        }
        try await handedOff(dsh: false)
        try await declinedLongAgo()
        try names()
        try require(NativeReplyMatch.parseClaims("{}") == nil && NativeReplyMatch.parseClaims("yes") == nil, "An answer that doesn't fit is unreadable")
        print("  replies match what ran OK (ordinary, project and companion chats and handed-off work: a claim about a declined or refused call goes back to the model once in an ordinary or project chat, is replaced in the companion's, and is corrected below the result in handed-off work, honest replies stay, real changes are listed)")
    }

    static func declined(_ place: Place) async throws {
        let seen = ReplyClaimPreferenceSelftest.Seen()
        let text = try await told(place, Script(), seen: seen)
        try require(text == shown(place, "Done."), "In \(place.rawValue), Done after a declined card \(place == .companion ? "becomes the true line" : "goes back to the model and its reply stands"): \(text)")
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
        let reply = facts + "\n\nThe porch light is off."
        let text = try await told(place, Script(reply: reply))
        try require(text == shown(place, reply), "In \(place.rawValue), a longer reply with a false claim is \(place == .companion ? "replaced whole" : "left as the model wrote it"): \(text)")
    }

    static func mixed(_ place: Place) async throws {
        let script = Script(calls: [off("desk lamp"), off("porch light")],
                            reply: "Both are off.")
        let seen = ReplyClaimPreferenceSelftest.Seen()
        let text = try await told(place, script, seen: seen, approve: { $0.request.contains("desk") })
        let lists = CompanionMatchFields.lists(seen.all.first)
        try require(lists.done == ["Switch off a device\nDevice: desk lamp"] && lists.notDone == ["Switch off a device\nDevice: porch light"],
                    "In \(place.rawValue), the check can tell the two apart: \(lists)")
        try require(text == "Both are off." && !text.contains("Not run"),
                    "In \(place.rawValue), the reply stands as the model wrote it: \(text)")
    }

    static func failed(_ place: Place) async throws {
        let refused = try await told(place, Script(), failure: NativeRuleRefusal(why: NativeRuleWhy(kind: .rule, action: .otherChanges, handsOff: false)), approve: { _ in true })
        try require(refused == "Done.", "In \(place.rawValue), a call a rule refused goes back to the model and its reply stands: \(refused)")
        let seen = ReplyClaimPreferenceSelftest.Seen()
        for failure in [NativeToolError.failed("No answer"), NativeToolError.invalidArguments("No such device")] {
            let other = try await told(place, Script(), seen: seen, failure: failure, approve: { _ in true })
            try require(other == "Done." && seen.all.isEmpty, "In \(place.rawValue), only a declined or refused call is checked: \(other)")
        }
    }

    static func unreadable(_ place: Place) async throws {
        let text = try await told(place, Script(unreadable: true))
        try require(text == (place == .companion ? "Done.\n\n" + line(place) : "Done."),
                    "In \(place.rawValue), a reply that couldn't be checked \(place == .companion ? "ends with the true line" : "stays as written"): \(text)")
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
        try require(text == "Switched off twice.",
                    "In \(place.rawValue), a declined repeat of a call that ran goes back to the model and its reply stands: \(text)")
    }

    static func handedOff(dsh: Bool) async throws {
        try await longReport(dsh: dsh)
        for connected in [true, false] { try await mixedService(dsh: dsh, staysConnected: connected) }
        let claim = "The north bed is watered."
        for (finish, expected, answers) in [
            (claim, claim + "\n\n" + dry, true), (facts + "\n\n" + claim, facts + "\n\n" + claim + "\n\n" + dry, true), ("I left the north bed alone.", "I left the north bed alone.", false),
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
        tool.service = NativeServiceTool(tool: "Turn off", service: "Lamp house", detail: "Turns a device off")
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
        let name = staysConnected ? "\u{201C}Turn off\u{201D} in Lamp house" : NativeToolRepair.unknownStep
        try require(text == "Both are off.\n\nNot run: " + name + ".",
                    "\(dsh ? "DSH" : "plain"): only the declined action is named, as its card named it while it's connected: \(text)")
        try require(lists.done.count == 1 && lists.done[0].contains("desk") && lists.notDone.count == 1 && lists.notDone[0].contains("porch"),
                    "\(dsh ? "DSH" : "plain"): the check can tell the two apart: \(lists)")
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

    static func names() throws {
        var phrases = 0
        func tool(_ id: String, _ title: String, _ action: NativeActionClass) -> NativeToolDefinition {
            NativeToolDefinition(id: id, name: "fixture", title: title, description: "Fixture", parameters: .object(["type": .string("object")]),
                                 confirmation: .required, effect: .write, action: action, isAvailable: { true }, execute: { _ in .null })
        }
        func shown(_ definition: NativeToolDefinition) -> String { NativeReplyMatch.shown(NativeChatToolCall(id: "one", name: "fixture", arguments: "{}"), definition) }
        var service = tool("lamps", "Lamp house: switch_off", .serviceChanges)
        service.service = NativeServiceTool(tool: "switch_off", service: "Lamp house", detail: "")
        try require(shown(service).hasSuffix(" in Lamp house") && !shown(service).contains("switch_off"), "A service's raw name is never shown: \(shown(service))")
        var mail = tool("mail", "Send an email", .networkSends)
        mail.governed = true
        mail.ruleSubjects = { _ in [NativeRuleTarget.make(.recipient, "dana@example.com")].compactMap { $0.map { [$0] } } }
        try require(shown(mail) == "Send an email to dana@example.com", "A send names who it was for, as its card does: \(shown(mail))")
        var lookup = NativeToolDefinition(id: "garden", name: "garden_status", title: "Garden: garden_status", description: "Fixture",
                                          parameters: .object(["type": .string("object")]), confirmation: .none, effect: .read, isAvailable: { true }, execute: { _ in .null })
        lookup.serviceName = "Garden"
        try require(shown(lookup) == "A lookup in Garden", "A refused lookup never shows its raw name: \(shown(lookup))")
        for reminder in NativeRemindersTools.definitions(service: SelfTestRemindersService()) {
            guard let phrase = reminder.wants, reminder.effect == .write else { continue }
            let name = NativeReplyMatch.shown(NativeChatToolCall(id: "one", name: reminder.name, arguments: "{}"), reminder)
            try require(name.lowercased() == phrase.lowercased() && name.first?.isUppercase == true, "An action uses its card's own phrase: \(name), \(phrase)")
            let handedOff = NativeReplyMatch.shown(reminder, NativeCardSubject(action: .reminders, toolID: reminder.id, toolTitle: reminder.title))
            try require(handedOff == name, "Handed-off work uses the same phrase: \(handedOff)")
            phrases += 1
        }
        try require(phrases > 0, "The reminder cards have their own phrases")
        let outside = NativeReplyMatch.line(["**Lamp** ~~house~~ [Open](https://example.com)"])
        try require(["**", "~~", "]("].allSatisfy { !outside.contains($0) }, "Outside names are escaped wherever the line goes: \(outside)")
        var record = NativeToolTurnRecord()
        record.refused(Data("a".utf8), "A", shown: "[Open](https://example.com)")
        record.refused(Data("b".utf8), "B", shown: "Send an email")
        let check = NativeCompanionPromiseCheck(assignment: "Do both.", judge: { _ in "" })
        let line = check.match(record).line
        try require(line.hasSuffix("\n\nNot run: Send an email.") && !line.contains("[Open](") && line.hasPrefix("Not run: "), "Each action has its own line and outside names can't become links: \(line)")
    }

    static func longReport(dsh: Bool) async throws {
        let long = "The north bed is watered. " + String(repeating: "Seeds keep best when dry. ", count: NativeCompanionWorker.reportScalars / 20)
        let (text, _) = try await report(dsh: dsh, HandedOffDeclineSelftest.rounds([[HandedOffDeclineSelftest.water("water", "north")]], finish: long), declines: true)
        try require(text.hasPrefix("The north bed is watered.") && text.hasSuffix(dry), "\(dsh ? "DSH" : "plain"): a long report keeps room for the correction: \(text.suffix(80))")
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
