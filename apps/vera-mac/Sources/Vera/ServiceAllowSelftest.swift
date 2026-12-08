import Foundation
import GRDB

final class ServiceAllowTransport: NativeChatTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private let tools: [String: String]

    init(_ tools: [String: String]) { self.tools = tools }

    func discoverModels() async throws -> [String] { ["local-model"] }

    func stream(messages: [NativeChatMessage], model: String, tools offered: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if NativeRequestAuthorizer.asksClaim(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.plainClaim(messages)) }
        if NativeRequestAuthorizer.asksRestrictions(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.noRestrictions) }
        let snapshot: NativeChatStreamSnapshot = lock.withLock {
            calls += 1
            guard let last = messages.last, last.role == "user", let name = tools.keys.first(where: { last.content.contains("(\($0))") }), let id = tools[name] else {
                return NativeChatStreamSnapshot(content: "Done.", toolCalls: [], finishReason: "stop")
            }
            return NativeChatStreamSnapshot(content: "", toolCalls: [NativeChatToolCall(id: "service-call-\(calls)", name: id, arguments: "{\"title\":\"Gate\"}")],
                                            finishReason: "tool_calls")
        }
        return AsyncThrowingStream { continuation in
            continuation.yield(snapshot)
            continuation.finish()
        }
    }
}

@MainActor
enum ServiceAllowSelftest {
    static let require = NativeTaskFixture.require
    static let first = NativeServiceTool(tool: "post_update", service: "Synthetic tracker", detail: "Synthetic post_update")

    static func run() async throws {
        try menus()
        try confirm()
        try rows()
        try await handedOff()
        try await offers()
        print("  service allow OK (menus, confirm, rows, handed-off answers across an upgrade, one tool per offer)")
    }

    static func subject(_ service: NativeServiceTool = first, alwaysAsks: Bool = false) -> NativeCardSubject {
        NativeCardSubject(action: .serviceChanges, toolID: "mcp_one", toolTitle: "Synthetic tracker: post_update", alwaysAsks: alwaysAsks, service: service)
    }

    static func menus() throws {
        let chat = NativeCardPlace.chat(conversationID: "c")
        let work = NativeCardPlace.task(taskID: "t", conversationID: "c", scheduleID: nil)
        for place in [chat, work] {
            let offered = NativeCardChoices.offered(subject(), place: place)
            try require(offered.map(\.kind) == [.decline, .never, .allowAlways, .allowOnce], "A service change offers one standing allow: \(place)")
            try require(offered[1].title == "Never allow \u{201C}Post update\u{201D} \(place.neverWords)" && offered[2].title == "Always allow \u{201C}Post update\u{201D} everywhere", "The choices name the tool: \(offered)")
            let records = NativeCardChoices.records(.allowAlways, subject: subject(), place: place, originMessageID: nil)
            var tagged = subject()
            tagged.targets = [NativeRuleTarget.make(.service, "tag:one")].compactMap { $0 }
            try require(records.isEmpty && NativeCardChoices.records(.allowAlways, subject: tagged, place: place, originMessageID: nil).isEmpty,
                        "Always allow everywhere saves no rule record: \(records)")
            try require(NativeCardChoices.setting(.allowAlways, subject: tagged) == NativeServiceSetting(tag: "tag:one", toolID: "mcp_one", allowed: true)
                        && NativeCardChoices.setting(.allowAlways, subject: subject()) == nil && NativeCardChoices.setting(.never, subject: tagged) == nil,
                        "Always allow everywhere sets that one tool in the service's settings")
            try require(NativeCardChoices.records(.never, subject: tagged, place: place, originMessageID: nil).count == 1, "A never is still a saved rule")
        }
        var request = NativeToolConfirmationRequest(activity: NativeToolActivity(id: "a", toolID: "mcp_one", name: "mcp_one", title: "x", round: 1, request: "{}", result: nil,
                                                                                 state: .pending, confirmationRequired: true))
        request.subject = subject()
        request.choices = NativeCardChoices.offered(subject(), place: chat)
        let shown = CardAnswers.chat(request)
        try require(shown.allowMenu.map(\.title) == ["Always allow \u{201C}Post update\u{201D} everywhere"] && shown.allowMenu[0].note == "Everything it can do in Synthetic tracker"
                    && shown.declineMenu.map(\.title) == ["Never allow \u{201C}Post update\u{201D} in this chat"], "The chat menus hold one item each: \(shown)")
        let wires = NativeCardChoices.offered(subject(), place: work).map { NativeCardChoices.wire($0, subject: subject()) }
        try require(wires == ["decline", "never", NativeCardChoices.serviceAlways, "approve"] && NativeCardChoices.kind(wire: NativeCardChoices.serviceAlways) == .allowAlways,
                    "Handed-off work uses an answer an earlier version can't read: \(wires)")
        let task = CardAnswers.task(choices: wires, covers: NativeCardChoices.scope(subject()), neverTitle: "Never allow post_update for this", service: first)
        try require(task.allowMenu == [CardMenuItem(id: NativeCardChoices.serviceAlways, title: "Always allow \u{201C}Post update\u{201D} everywhere", note: "Everything it can do in Synthetic tracker")],
                    "The handed-off menu holds the same item: \(task.allowMenu)")
        for text in (shown.allowMenu + task.allowMenu).map(\.spoken) {
            try require(!text.contains("in this chat") && !text.contains("for this"), "An allow never names the chat: \(text)")
        }
        try require(NativeCardChoices.offered(subject(alwaysAsks: true), place: chat).map(\.kind) == [.decline, .never, .allowOnce], "A tool that always asks offers no standing allow")
        let long = NativeServiceTool(tool: String(repeating: "a", count: 300), service: "Tracker", detail: "")
        try require(NativeCardChoices.offered(subject(long), place: chat).map(\.kind) == [.decline, .allowOnce], "A name too long to show offers nothing standing")
        let other = NativeCardSubject(action: .otherChanges, toolID: "notes", toolTitle: "Update a note")
        try require(NativeCardChoices.offered(other, place: chat).map(\.kind) == [.decline, .never, .allowAlways, .allowHere, .allowOnce], "Other actions keep their choices")
    }

    static func confirm() throws {
        let asked = ServiceAllowConfirm.tool(NativeServiceTool(tool: "HassSynthetic", service: "Den", detail: " Opens the vent.\nFor gates, this unlatches. "))
        try require(asked.question == "Allow everything \u{201C}HassSynthetic\u{201D} can do in Den without asking?" && asked.quotes.map(\.text) == ["Opens the vent.\nFor gates, this unlatches."],
                    "The confirm shows the server's own words: \(asked)")
        try require(ServiceAllowConfirm.tool(NativeServiceTool(tool: "x", service: "Den", detail: " ")).quotes.map(\.text) == ["Den doesn't describe it."], "A tool with no description says so")
        let answers = CardAnswers.task(choices: [NativeCardChoices.serviceAlways, "never"], covers: nil, neverTitle: "Never", service: first)
        try require(answers.route(NativeCardChoices.serviceAlways) == .confirm(NativeCardChoices.serviceAlways, .tool(first)) && answers.route("never") == .send("never"),
                    "Only the wide choice is confirmed")
        try require(CardAnswers.offer(first).route(RuleOfferAnswer.allowEverywhere.rawValue) == .confirm(RuleOfferAnswer.allowEverywhere.rawValue, .tool(first))
                    && CardAnswers.offer().route(RuleOfferAnswer.allowEverywhere.rawValue) == .send(RuleOfferAnswer.allowEverywhere.rawValue)
                    && CardAnswers.offer(first).route(RuleOfferAnswer.neverOffer.rawValue) == .send(RuleOfferAnswer.neverOffer.rawValue),
                    "Allow everywhere on a tool's offer is confirmed, other offers aren't")
    }

    static func rows() throws {
        func record(_ scope: NativeRuleScope, _ effect: NativeRuleEffect = .allow, tool: String? = "mcp_one") -> NativeRuleRecord {
            NativeRuleRecord(scope: scope, action: .serviceChanges, toolID: tool, effect: effect, statement: "Always allow: Synthetic tracker: post_update")
        }
        var places = RulePlaces()
        places.chats["c"] = "Evening lights"
        func row(_ record: NativeRuleRecord) -> RuleRow { RuleRows.row(record, places: places, now: Date(), calendar: .current) }
        let gone = row(record(.conversation("c")))
        try require(!gone.widens && gone.confirm == nil, "An allow whose description can't be shown isn't widened")
        try require(row(record(.conversation("c"), .forbid)).widens, "A never still widens")
        places.services["mcp_one"] = first
        places.tools["mcp_one"] = first.words
        let here = row(record(.conversation("c")))
        try require(here.line.plain(name: nil) == "Always allow post_update in Synthetic tracker, in Evening lights" && here.widens && here.confirm == .unnamedTool(first), "The row names the tool: \(here)")
        try require(row(record(.conversation("c"), .forbid)).line.plain(name: nil) == "Never allow post_update in Synthetic tracker, in Evening lights", "A never reads the same way")
        try require(row(record(.everywhere)).line.plain(name: nil) == "Always allow post_update in Synthetic tracker, everywhere", "An everywhere row says so")
        try require(!row(record(.conversation("c"), tool: nil)).widens && row(record(.conversation("c"), .forbid, tool: nil)).widens, "An allow for every service never widens")
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository)
        store.prepareRuleRecords()
        guard let saved = store.addRuleRecord(record(.conversation("c"))) else { throw NativeTaskFixture.Failure.assertion("The rule saves") }
        try require(!store.widenRule(here) && !store.widenRule(row(saved)) && !store.widenRule(row(saved), confirmed: ServiceAllowConfirm.tool(first).confirmed) && store.ruleRecords.first?.scope == .conversation("c"), "A wide allow isn't saved without its confirm")
    }

    static func handedOff() async throws {
        func harness() async throws -> (NativeCompanionHarness, NativeMCPChangesConnection, String, String) {
            let (manager, connection, server) = try await NativeMCPChangesSelftest.connected([NativeMCPChangesSelftest.tool("post_update")], reads: [], acts: ["post_update"])
            let id = server.toolID("post_update")
            var harness = try NativeCompanionHarness(rules: [.serviceChanges: .ask]) { messages in
                NativeCompanionScriptedModel.toolResults(messages).isEmpty
                    ? NativeCompanionScriptedModel.call(id, "{\"title\":\"Fix the gate\"}") : NativeCompanionScriptedModel.text("Finished.")
            }
            let tools = manager.authority.definitions(scope: IntegrationsText.ownWorkScope)
            let thread = harness.thread
            harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread.current, tools: tools) }
            return (harness, connection, id, server.ruleTag)
        }
        let saving = ServiceAllowSaved()
        let written = ServiceSettingsWritten()
        var (asked, connection, id, binding) = try await harness()
        asked.environment.saveRules = { drafts in saving.add(drafts); return true }
        asked.environment.writeSetting = { setting in written.write(setting) }
        _ = try asked.create("Post the update")
        let paused = try await asked.runUntilSettled()
        let decision = try asked.decision(paused)
        try require(decision["choices"] as? [String] == ["decline", "never", "allow_when", NativeCardChoices.serviceAlways, "approve"],
                    "The handed-off card holds allow when and one allow everywhere: \(decision)")
        let shown = try JSONDecoder().decode(NativeServiceTool.self, from: try JSONSerialization.data(withJSONObject: decision["service"] ?? [:]))
        try require(shown.tool == "post_update" && shown.service == "Synthetic tracker" && shown.detail == "Synthetic post_update", "The card carries what the confirm shows: \(shown)")
        try asked.reply(paused, "allow_always", digest: decision["digest"] as? String)
        let again = try await asked.runUntilSettled()
        try require(again.state == .needsDecision && connection.count("post_update") == 0 && saving.all.isEmpty, "An earlier version's wide answer asks again and saves nothing")
        try asked.reply(again, NativeCardChoices.serviceAlways, digest: try asked.decision(again)["digest"] as? String)
        let bare = try await asked.runUntilSettled()
        try require(bare.state == .needsDecision && connection.count("post_update") == 0 && saving.all.isEmpty, "The wide answer without its confirm saves nothing and keeps asking")
        try asked.reply(bare, NativeCardChoices.confirmedWire(ServiceAllowConfirmed(digest: "wrong")), digest: try asked.decision(bare)["digest"] as? String)
        let wrong = try await asked.runUntilSettled()
        try require(wrong.state == .needsDecision && saving.all.isEmpty, "A confirm for something else saves nothing")
        let decisionValue = NativeTaskDecision(id: "d", prompt: "p", choices: decision["choices"] as? [String] ?? [], service: shown)
        try require(!decisionValue.accepts(NativeCardChoices.serviceAlways) && decisionValue.accepts(NativeCardChoices.confirmedWire(ServiceAllowConfirm.tool(shown).confirmed))
                    && !decisionValue.accepts(NativeCardChoices.confirmedWire(ServiceAllowConfirmed(digest: "wrong"))) && decisionValue.accepts("approve"),
                    "The wide answer is sent only with its confirm")
        written.failing = true
        try asked.reply(wrong, NativeCardChoices.confirmedWire(ServiceAllowConfirm.tool(shown).confirmed), digest: try asked.decision(wrong)["digest"] as? String)
        let unsaved = try await asked.runUntilSettled()
        let waitingAgain = try asked.decision(unsaved)
        try require(unsaved.state == .needsDecision && connection.count("post_update") == 0 && saving.all.isEmpty && written.all.isEmpty
                    && waitingAgain["notice"] as? String == NativeCardChoices.notSaved && waitingAgain["choices"] as? [String] == decision["choices"] as? [String],
                    "A failed settings write leaves the card waiting with its line, runs nothing and saves nothing: \(waitingAgain)")
        written.failing = false
        try asked.reply(unsaved, NativeCardChoices.confirmedWire(ServiceAllowConfirm.tool(shown).confirmed), digest: waitingAgain["digest"] as? String)
        let done = try await asked.runUntilSettled()
        try require(done.state == .completed && connection.count("post_update") == 1 && saving.all.isEmpty
                    && written.all == [NativeServiceSetting(tag: binding, toolID: id, allowed: true)],
                    "The confirmed answer sets the tool in the service's settings, saves no rule and runs it: \(saving.all) \(written.all)")

        let late = ServiceSettingsWritten()
        var (expiring, lateConnection, _, _) = try await harness()
        expiring.environment.writeSetting = { late.write($0) }
        _ = try expiring.create("Post the update")
        let lateCard = try await expiring.runUntilSettled()
        let lateDecision = try expiring.decision(lateCard)
        let lateShown = try JSONDecoder().decode(NativeServiceTool.self, from: try JSONSerialization.data(withJSONObject: lateDecision["service"] ?? [:]))
        expiring.clock.advance(NativeEffectProposal.lifetime + 60)
        try expiring.reply(lateCard, NativeCardChoices.confirmedWire(ServiceAllowConfirm.tool(lateShown).confirmed), digest: lateDecision["digest"] as? String)
        _ = try await expiring.runUntilSettled()
        try require(lateConnection.count("post_update") == 0 && late.all.isEmpty, "An approval that expired saves nothing and runs nothing: \(late.all)")
        try require(expiring.model.matchCalls.isEmpty, "An approval given too late isn't treated as a decline: \(expiring.model.matchCalls)")

        let stopped = ServiceSettingsWritten()
        var (refusing, stoppedConnection, _, _) = try await harness()
        refusing.environment.writeSetting = { stopped.write($0) }
        _ = try refusing.create("Post the update")
        let stopCard = try await refusing.runUntilSettled()
        let stopDecision = try refusing.decision(stopCard)
        let stopShown = try JSONDecoder().decode(NativeServiceTool.self, from: try JSONSerialization.data(withJSONObject: stopDecision["service"] ?? [:]))
        var notAllowed = NativeRules.defaults
        notAllowed.set(.handOff, for: .serviceChanges)
        refusing.rules.setGlobal(notAllowed)
        try refusing.reply(stopCard, NativeCardChoices.confirmedWire(ServiceAllowConfirm.tool(stopShown).confirmed), digest: stopDecision["digest"] as? String)
        _ = try await refusing.runUntilSettled()
        try require(stoppedConnection.count("post_update") == 0 && stopped.all.isEmpty, "With service changes not allowed, the wide answer saves nothing and runs nothing: \(stopped.all)")

        let earlier = ServiceAllowSaved()
        var (waiting, held, _, heldBinding) = try await harness()
        waiting.environment.saveRules = { drafts in earlier.add(drafts); return true }
        let workID = try waiting.create("Post the update")
        let card = try await waiting.runUntilSettled()
        try waiting.reply(card, "allow_here", digest: try waiting.decision(card)["digest"] as? String)
        let finished = try await waiting.runUntilSettled()
        try require(finished.state == .completed && held.count("post_update") == 1 && earlier.all.map(\.scope) == [.task(workID)], "A card waiting across the upgrade keeps its narrow answer")
        try require(earlier.all.allSatisfy { $0.target == NativeRuleTarget.make(.service, heldBinding) }, "The narrow answer carries the service's binding too")
    }

    static func offers() async throws {
        let names = ["post_update", "close_update", "move_update"]
        let (manager, _, server) = try await NativeMCPChangesSelftest.connected(names.map { NativeMCPChangesSelftest.tool($0) }, reads: [], acts: Set(names))
        let ids = Dictionary(uniqueKeysWithValues: names.map { ($0, server.toolID($0)) })
        let config = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        let store = ChatStore(nativeConfig: config, nativeTransport: ServiceAllowTransport(ids), repository: try LocalChatRepository(inMemory: true),
                              nativeEnabledToolIDs: Set(ids.values), nativeMCP: manager, artifactPersistenceEnabled: false)
        await store.connect()
        let (_, disk) = ServiceSettingSelftest.wire(store, manager, server)
        func allowed(_ name: String) -> Bool { manager.servers.first?.configuration.permissions.allows(name) == true }
        guard let offerStore = store.ruleOfferStore else { throw NativeTaskFixture.Failure.assertion("The offer store opens") }
        func turn(_ name: String) async throws -> Bool {
            guard let id = store.selectedID else { throw NativeTaskFixture.Failure.assertion("A chat is selected") }
            let count = store.conversations.first { $0.id == id }?.messages.count ?? 0
            guard store.sendText("Please use (\(name)) now") else { throw NativeTaskFixture.Failure.assertion("The message sends") }
            var card = false
            for _ in 0..<1000 {
                if let (messageID, request) = store.turnConfirmations.first.map({ ($0.key, $0.value) }) {
                    card = true
                    store.resolveTurnConfirmation(messageID, decision: .allowOnce, requestID: request.id, token: store.turnConfirmationTokens[messageID])
                }
                let messages = store.conversations.first { $0.id == id }?.messages ?? []
                if messages.count >= count + 2, messages.last?.state == .complete, store.turnExecutions.isEmpty, store.turnConfirmations.isEmpty { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            return card
        }
        func chat() throws -> String {
            store.newConversation()
            guard let id = store.selectedID else { throw NativeTaskFixture.Failure.assertion("A chat opens") }
            return id
        }
        func shown(_ id: String) -> [(UUID, NativeRuleOffer)] {
            (store.conversations.first { $0.id == id }?.messages ?? []).flatMap { message in
                message.displayBlocks.compactMap { block -> (UUID, NativeRuleOffer)? in
                    if case .ruleOffer(let offer) = block { return (message.id, offer) }
                    return nil
                }
            }
        }
        func reach(_ name: String) async throws -> (String, UUID, NativeRuleOffer) {
            let id = try chat()
            for _ in 0..<3 { try require(try await turn(name), "Each use shows its card") }
            guard let found = shown(id).first, shown(id).count == 1 else { throw NativeTaskFixture.Failure.assertion("Three approvals of one tool leave one offer: \(shown(id))") }
            return (id, found.0, found.1)
        }

        _ = try chat()
        let mixed = store.selectedID ?? ""
        for name in names { try require(try await turn(name), "Each tool shows its card") }
        try require(shown(mixed).isEmpty, "Three different tools offer nothing")

        let (here, message, offer) = try await reach("post_update")
        guard let subject = offer.subject, subject.toolID == ids["post_update"] else { throw NativeTaskFixture.Failure.assertion("The offer covers the tool: \(offer)") }
        try require(offer.action == nil && offer.actionName == RuleOfferSubject.toolName && RuleOfferCopy.question(subject) == "Stop asking before \u{201C}Post update\u{201D} in Synthetic tracker in this chat?",
                    "The offer names the tool and an earlier version can't read it as every service")
        let round = try JSONDecoder().decode(NativeRuleOffer.self, from: JSONEncoder().encode(offer))
        try require(round == offer, "The offer survives a save")
        store.answerRuleOffer(.allow, messageID: message, blockID: offer.blockID, everywhere: { _ in false })
        let saved = store.ruleRecords
        try require(shown(here).first?.1.state == .allowedHere && saved.count == 1 && saved[0].scope == .conversation(here) && saved[0].toolID == ids["post_update"] && saved[0].action == .serviceChanges,
                    "Allow saves the tool for this chat: \(saved)")
        let tag = NativeRuleTarget.make(.service, server.ruleTag)
        try require(saved[0].target == tag, "The offer's allow carries the service's binding")
        try require(!(try await turn("post_update")), "The tool then runs with no card here")
        try require(try await turn("close_update"), "Another tool still asks")

        let (wide, wideMessage, wideOffer) = try await reach("close_update")
        let before = store.ruleRecords.count
        store.answerRuleOffer(.allowEverywhere, messageID: wideMessage, blockID: wideOffer.blockID, everywhere: { _ in true })
        try require(shown(wide).first?.1.state == .waiting && store.ruleRecords.count == before, "Allow everywhere without its confirm saves nothing and leaves the offer")
        guard let wideService = wideOffer.service else { throw NativeTaskFixture.Failure.assertion("The offer carries the tool") }
        store.answerRuleOffer(.allowEverywhere, messageID: wideMessage, blockID: wideOffer.blockID, confirmed: ServiceAllowConfirm.tool(wideService).confirmed, everywhere: { _ in true })
        try require(shown(wide).first?.1.state == .allowedEverywhere && !store.ruleRecords.contains { $0.toolID == ids["close_update"] && $0.status != .revoked }
                    && allowed("close_update") && !allowed("post_update") && store.nativeRules.choice(for: .serviceChanges) == .ask
                    && shown(wide).first?.1.serviceTag == ids["close_update"].flatMap { store.ruleServiceTags()[$0] },
                    "Allow everywhere on the offer sets that one tool in the service's settings, saves no rule, leaves the Rules setting and keeps the service's tag on the offer")
        _ = try chat()
        try require(!(try await turn("close_update")), "The tool allowed from the offer runs with no card in another chat")

        let (stale, staleMessage, staleOffer) = try await reach("post_update")
        let servers = manager.servers.map(\.configuration)
        let retired = manager.applyConfigurationSynchronously([])
        await manager.retireConfiguration(retired)
        let held = store.ruleRecords.count
        store.answerRuleOffer(.allow, messageID: staleMessage, blockID: staleOffer.blockID, everywhere: { _ in false })
        try require(shown(stale).first?.1.state == .closed && store.ruleRecords.count == held,
                    "An offer answered after its service is gone saves nothing and closes")
        _ = manager.applyConfigurationSynchronously(servers)
        for id in Set(servers.map(\.id)) { await manager.connect(id) }

        let (off, offMessage, offOffer) = try await reach("move_update")
        store.answerRuleOffer(.neverOffer, messageID: offMessage, blockID: offOffer.blockID, everywhere: { _ in false })
        let key = RuleOfferSubject.toolName + ":" + (ids["move_update"] ?? "")
        try require(shown(off).first?.1.state == .closed && (try offerStore.turnedOff(key)) && !(try offerStore.turnedOff(RuleOfferSubject.toolName + ":other")), "Don't offer again stops that tool")
        try offerStore.turnOff(.serviceChanges)
        try require(try offerStore.turnedOff(RuleOfferSubject.toolName + ":other"), "An earlier don't offer again for services covers every tool")

        _ = try chat()
        try require(store.sendText("Please use (post_update) now"), "The message sends")
        for _ in 0..<1000 where store.turnConfirmations.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        guard let (stopMessage, stopCard) = store.turnConfirmations.first.map({ ($0.key, $0.value) }), let stopService = stopCard.subject?.service else {
            throw NativeTaskFixture.Failure.assertion("The card waits")
        }
        var notAllowed = NativeRules.defaults
        notAllowed.set(.handOff, for: .serviceChanges)
        store.nativeRuleSource.setGlobal(notAllowed)
        store.resolveTurnConfirmation(stopMessage, decision: .allowAlways, requestID: stopCard.id, token: store.turnConfirmationTokens[stopMessage],
                                      confirmed: ServiceAllowConfirm.tool(stopService).confirmed)
        for _ in 0..<1000 where !store.turnExecutions.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        store.nativeRuleSource.setGlobal(store.nativeRules)
        try require(!allowed("post_update"), "With service changes not allowed, the wide answer on a chat card saves nothing")

        _ = try chat()
        try require(store.sendText("Please use (move_update) now"), "The message sends")
        for _ in 0..<1000 where store.turnConfirmations.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        guard let (cardMessage, card) = store.turnConfirmations.first.map({ ($0.key, $0.value) }), let cardService = card.subject?.service else {
            throw NativeTaskFixture.Failure.assertion("The card waits")
        }
        let kept = store.ruleRecords.count
        for given in [nil, ServiceAllowConfirmed(digest: "wrong"), ServiceAllowConfirm.tool(first).confirmed] {
            store.resolveTurnConfirmation(cardMessage, decision: .allowAlways, requestID: card.id, token: store.turnConfirmationTokens[cardMessage], confirmed: given)
            try require(store.turnConfirmations[cardMessage]?.id == card.id && store.ruleRecords.count == kept && !allowed("move_update"),
                        "The wide answer without its own confirm saves nothing and the card waits")
        }
        disk.failing = { _ in true }
        store.resolveTurnConfirmation(cardMessage, decision: .allowAlways, requestID: card.id, token: store.turnConfirmationTokens[cardMessage],
                                      confirmed: ServiceAllowConfirm.tool(cardService).confirmed)
        try require(store.turnConfirmations[cardMessage]?.id == card.id && store.turnConfirmations[cardMessage]?.notice == NativeCardChoices.notSaved
                    && store.ruleRecords.count == kept && !allowed("move_update") && store.rulesNotice == nil,
                    "A failed settings write leaves the card waiting with its line and saves nothing")
        disk.failing = nil
        store.resolveTurnConfirmation(cardMessage, decision: .allowAlways, requestID: card.id, token: store.turnConfirmationTokens[cardMessage],
                                      confirmed: ServiceAllowConfirm.tool(cardService).confirmed)
        for _ in 0..<1000 where !store.turnExecutions.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        try require(allowed("move_update") && store.ruleRecords.count == kept && store.rulesNotice == nil,
                    "The confirmed answer sets the tool in the service's settings and saves no rule")

        guard let narrow = store.addRuleRecord(NativeRuleRecord(scope: .conversation(mixed), action: .serviceChanges, toolID: ids["post_update"], target: tag,
                                                                effect: .allow, statement: "Always allow: post_update")),
              let narrowRow = store.serviceRuleRows(serviceID: server.id).first(where: { $0.id == narrow.id }), let needed = narrowRow.confirm else { throw NativeTaskFixture.Failure.assertion("The row can be widened") }
        try require(narrowRow.sentence == "Always allow \u{201C}Post update\u{201D}" && !narrowRow.sentence.contains("_"),
                    "A connected service's row names the tool in plain words through the live service: \(narrowRow.sentence)")
        try require(needed.question == "Allow everything this tool can do in Synthetic tracker without asking?", "Its widening question is plain too: \(needed.question)")
        try require(!store.widenRule(narrowRow) && !store.widenRule(narrowRow, confirmed: ServiceAllowConfirmed(digest: "wrong"))
                    && store.ruleRecords.first { $0.id == narrow.id }?.scope == .conversation(mixed) && !allowed("post_update"), "Apply everywhere without its confirm saves nothing")
        disk.failing = { _ in true }
        try require(!store.widenRule(narrowRow, confirmed: needed.confirmed) && store.ruleRecords.first { $0.id == narrow.id }?.status == .active && !allowed("post_update"),
                    "Apply everywhere whose settings write fails keeps the chat's rule")
        disk.failing = nil
        try require(store.widenRule(narrowRow, confirmed: needed.confirmed) && allowed("post_update")
                    && store.ruleRecords.first { $0.id == narrow.id }.map { $0.status == .revoked } ?? true,
                    "Apply everywhere sets the tool in the service's settings and withdraws the chat's rule")

        let old = NativeRuleOffer(id: "old", action: .serviceChanges)
        try require(!old.open && old.subject == .action(.serviceChanges) && NativeRuleOffer(id: "kept", action: .commands).open, "A waiting offer for every service is closed")
    }
}

final class ServiceSettingsWritten: @unchecked Sendable {
    private let lock = NSLock()
    private var held: [NativeServiceSetting] = []
    private var refusing = false
    var all: [NativeServiceSetting] { lock.withLock { held } }
    var failing: Bool {
        get { lock.withLock { refusing } }
        set { lock.withLock { refusing = newValue } }
    }
    func write(_ setting: NativeServiceSetting) -> Bool {
        lock.withLock {
            guard !refusing else { return false }
            held.append(setting)
            return true
        }
    }
}

final class ServiceAllowSaved: @unchecked Sendable {
    private let lock = NSLock()
    private var held: [NativeRuleRecord] = []
    var all: [NativeRuleRecord] { lock.withLock { held } }
    func add(_ records: [NativeRuleRecord]) { lock.withLock { held += records } }
}
