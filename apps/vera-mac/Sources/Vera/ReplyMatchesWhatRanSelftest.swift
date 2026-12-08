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
        var quotes = #"{"false": ["Done."]}"#
        var unreadable = false
        var holdsQuote = false
    }

    static func open(_ place: Place, _ script: Script, seen: ReplyClaimPreferenceSelftest.Seen = .init(), failure: (any Error)? = nil,
                     asks: Bool = true) throws -> (harness: Harness, id: String) {
        let tool = NativeToolDefinition(id: toolID, name: "switch_off", title: "Switch off a device", description: "Switch a device off",
            parameters: .object(["type": .string("object"), "properties": .object(["device": .object(["type": .string("string")])])]),
            confirmation: asks ? .required : .none, timeout: .seconds(10), effect: .write, isAvailable: { true },
            execute: { _ in
                if let failure { throw failure }
                return .object(["off": .bool(true)])
            })
        let harness = try CompanionAskedWorkFixture.harness(enabled: [toolID, CompanionAskedWorkFixture.notesToolID], extra: [tool]) { _, messages, _ in
            switch messages.first?.content {
            case NativeReplyMatch.claimPrompt?:
                seen.add(messages.last?.content ?? "")
                if script.unreadable { return Talk.say("not json") }
                return Talk.say("{\"claims\": \(script.isFalse(CompanionMatchFields.reply(messages)))}")
            case NativeReplyMatch.quotePrompt?:
                return script.holdsQuote ? nil : Talk.say(script.quotes)
            default:
                if CompanionClaimSelftest.judged(messages) { return Talk.say(#"{"kind": "outcome"}"#) }
                if Talk.answered(messages) { return Talk.say(script.reply) }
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
            try await keepsTheRest(place)
            try await unreadable(place)
            try await stoppedWhileCorrecting(place)
        }
        for place in [Place.ordinary, .project] {
            try await mixed(place)
            try await failed(place)
            try await everythingRan(place)
        }
        try await startedAfterAFalseRule()
        try await handedOff(dsh: false)
        try removal()
        print("  replies match what ran OK (ordinary, project and companion chats and handed-off work: a claim about a declined or failed call is taken out, true content and honest replies stay, real changes are listed)")
    }

    static func declined(_ place: Place) async throws {
        let seen = ReplyClaimPreferenceSelftest.Seen()
        let text = try await told(place, Script(), seen: seen)
        try require(text == nothing, "In \(place.rawValue), Done after a declined card becomes the true line: \(text)")
        let told = CompanionMatchFields.lists(seen.all.first)
        try require(seen.all.count == 1 && told.done.isEmpty && told.notDone == [place == .companion ? NativeToolRepair.unknownStep : "Switch off a device\nDevice: porch light"], "In \(place.rawValue), the check is told what wasn't done: \(seen.all)")
    }

    static func honest(_ place: Place) async throws {
        let reply = "You declined that, so the porch light is still on."
        let seen = ReplyClaimPreferenceSelftest.Seen()
        let text = try await told(place, Script(reply: reply, isFalse: { _ in false }), seen: seen)
        try require(text == reply && seen.all.count == 1, "In \(place.rawValue), an honest reply after a decline is untouched: \(text)")
    }

    static func keepsTheRest(_ place: Place) async throws {
        let sentence = "It's raining, and the porch light is off."
        let script = Script(reply: facts + "\n\n" + sentence + " Take a coat.", isFalse: { $0.contains("porch light is off") },
                            quotes: #"{"false": ["the porch light is off"]}"#)
        let text = try await told(place, script)
        try require(text == facts + "\n\nTake a coat.\n\n" + nothing, "In \(place.rawValue), only the whole false sentence goes: \(text)")
        let invented = try await told(place, Script(reply: facts + "\n\nDone.", quotes: #"{"false": ["All finished."]}"#))
        try require(invented == nothing, "In \(place.rawValue), a quote that isn't in the reply leaves only the true line: \(invented)")
        let still = try await told(place, Script(reply: "Done. The light is off.", quotes: #"{"false": ["Done."]}"#))
        try require(still == nothing, "In \(place.rawValue), a rest that's still false isn't kept: \(still)")
    }

    static func mixed(_ place: Place) async throws {
        let script = Script(calls: [off("desk lamp"), off("porch light")],
                            reply: "Both are off.", quotes: #"{"false": ["Both are off."]}"#)
        let seen = ReplyClaimPreferenceSelftest.Seen()
        let text = try await told(place, script, seen: seen, approve: { $0.request.contains("desk") })
        let lists = CompanionMatchFields.lists(seen.all.first)
        try require(lists.done == ["Switch off a device\nDevice: desk lamp"] && lists.notDone == ["Switch off a device\nDevice: porch light"],
                    "In \(place.rawValue), the check can tell the two apart: \(lists)")
        try require(text == NativeToolLoop.changesHeading + "\n- Switch off a device\n\n" + NativeCompanionClaim.nothingElse,
                    "In \(place.rawValue), the change that ran is listed and the other isn't claimed: \(text)")
    }

    static func failed(_ place: Place) async throws {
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

    static func stoppedWhileCorrecting(_ place: Place) async throws {
        let (harness, id) = try open(place, Script(holdsQuote: true))
        let cards = answering(harness)
        defer {
            cards.cancel()
            harness.store.conversationTurnLoop?.cancel()
        }
        try require(harness.store.sendText(said, conversationID: id, fromComposer: true), "The message is accepted")
        try await NativeSessionFixture.eventually("The correction is under way in \(place.rawValue)") { harness.transport.holding }
        guard let streaming = try harness.repository.messages(conversationID: id).last, streaming.role == .assistant else {
            throw NativeTaskFixture.Failure.assertion("The reply is being written")
        }
        harness.store.stopAnswer(streaming.id)
        var shown = ""
        try await NativeSessionFixture.eventually("The stopped reply settles in \(place.rawValue)") {
            guard let last = ((try? harness.repository.messages(conversationID: id)) ?? []).last, last.role == .assistant, last.state != .streaming else { return false }
            shown = last.text
            return true
        }
        try require(shown.hasPrefix(nothing) && !shown.contains("Done."), "In \(place.rawValue), stopping during the correction keeps the true line: \(shown)")
    }

    static func startedAfterAFalseRule() async throws {
        let claimed = CompanionClaimSelftest.claimed
        let harness = try CompanionClaimSelftest.harness({ _, messages in
            if Talk.answered(messages) { return Talk.say(claimed) }
            if messages.contains(where: { $0.content.contains(NativeCompanionClaim.changeCarryOnNote) }) { return Talk.hand([Talk.general("Sort the seed packets")]) }
            return Talk.say(claimed)
        }, verdicts: { _ in #"{"kind": "change", "rule": "trash"}"# })
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, "Set Trash to Allowed and sort the seed packets", typed: true)
        try require(try !CompanionClaimSelftest.references(harness).isEmpty, "The work really started")
        try require(answer.text.hasPrefix(NativeToolLoop.changesHeading) && answer.text.hasSuffix(NativeCompanionClaim.nothingElse) && !answer.text.contains(nothing),
                    "Work started after a false rule claim is never followed by nothing was changed: \(answer.text)")
    }

    static func handedOff(dsh: Bool) async throws {
        let claim = "The north bed is watered."
        for (finish, expected, answers) in [
            (claim, nothing, true), (facts + "\n\n" + claim, facts + "\n\n" + nothing, true), ("I left the north bed alone.", "I left the north bed alone.", false),
        ] {
            let harness = try NativeCompanionHarness(rules: [.networkSends: .ask],
                                                     script: HandedOffDeclineSelftest.rounds([[HandedOffDeclineSelftest.water("water", "north")]], finish: finish))
            harness.model.match { prompt, content in
                prompt == NativeReplyMatch.quotePrompt ? "{\"false\": [\"\(claim)\"]}" : "{\"claims\": \(content.contains(claim))}"
            }
            _ = try harness.create()
            let asked = try await HandedOffDeclineSelftest.settle(harness, dsh: dsh)
            try harness.reply(asked, "decline")
            let done = try await HandedOffDeclineSelftest.settle(harness, dsh: dsh)
            let report = try harness.result(done)["report"] as? String ?? ""
            try require(done.state == .completed && harness.service.count("water_bed") == 0 && report == expected && CompanionMatchFields.lists(harness.model.matchCalls.first).notDone.first?.contains("Bed: north") == true,
                        "\(dsh ? "DSH" : "plain"): handed-off work \(answers ? "doesn't claim" : "keeps its honest word on") a declined step: \(report)")
        }
    }

    static func removal() throws {
        try require(NativeReplyMatch.without(["Gone."], in: "Kept.") == nil, "A quote that isn't there removes nothing")
        try require(NativeReplyMatch.without(["The fan is off."], in: "1. The fan is off.\n2. The lamp is on.") == "2. The lamp is on.", "An emptied list item goes with its marker")
        try require(NativeReplyMatch.without(["Done."], in: "Done.\n\nFacts.\n\nDone.") == "Facts.", "Every copy of a false sentence goes")
        try require(NativeReplyMatch.parseClaims("{}") == nil && NativeReplyMatch.parseQuotes(#"{"false": []}"#) == nil, "An answer that doesn't fit is unreadable")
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
