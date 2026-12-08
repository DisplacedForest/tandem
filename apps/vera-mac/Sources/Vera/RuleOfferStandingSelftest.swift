import Foundation

@MainActor
extension SelfTest {
    static func runRuleOfferStanding() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let lampsID = "4d2e8c1a-7b3f-4a9e-8c5d-1e6f2a9b3c70"
        let endpoint = URL(string: "https://porch-lamps.test/mcp")!
        func lamps(_ allowed: Bool) throws -> NativeMCPServerConfiguration {
            try NativeMCPServerConfiguration(id: lampsID, name: "Porch lamps", endpoint: endpoint, readTools: [], actTools: ["switch_off"],
                                             permissions: NativeMCPStandingPermission(tools: allowed ? ["switch_off"] : []))
        }
        let manager = NativeMCPManager(servers: [try lamps(true)])
        let config = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        let store = ChatStore(nativeConfig: config, nativeTransport: RuleOfferTransport(), repository: repository, nativeMCP: manager)

        func chat() throws -> String {
            let id = UUID().uuidString
            var conversation = Conversation(id: id, title: "Offers", messages: [], updatedAt: Date())
            try repository.saveConversation(conversation)
            conversation.isPersisted = true
            store.conversations.insert(conversation, at: 0)
            store.selectedID = id
            return id
        }
        func place(_ offer: NativeRuleOffer, in id: String) throws -> UUID {
            guard let index = store.conversations.firstIndex(where: { $0.id == id }) else { throw NativeTaskFixture.Failure.assertion("The chat is open") }
            var message = Message(role: .assistant, text: "Done.")
            message.displayBlocks = [.ruleOffer(offer)]
            try repository.saveMessage(message, conversationID: id, ordinal: store.conversations[index].messages.count)
            store.conversations[index].messages.append(message)
            return message.id
        }
        func offer(_ messageID: UUID) -> NativeRuleOffer? {
            for conversation in store.conversations {
                guard let message = conversation.messages.first(where: { $0.id == messageID }) else { continue }
                for block in message.displayBlocks {
                    if case .ruleOffer(let found) = block { return found }
                }
            }
            return nil
        }
        func shown(_ messageID: UUID) -> Bool {
            guard let found = offer(messageID) else { return false }
            return store.ruleOfferInForce(found, messageID: messageID)
        }

        let here = try chat()
        let hereMessage = try place(NativeRuleOffer(subject: .action(.commands)), in: here)
        guard let waitingHere = offer(hereMessage) else { throw NativeTaskFixture.Failure.assertion("The waiting offer is placed") }
        store.answerRuleOffer(.allow, messageID: hereMessage, blockID: waitingHere.blockID, everywhere: { _ in false })
        guard let settled = offer(hereMessage), settled.state == .allowedHere, let ruleID = settled.ruleID,
              store.ruleRecords.contains(where: { $0.id == ruleID && $0.status == .active && $0.scope == .conversation(here) }) else {
            throw NativeTaskFixture.Failure.assertion("Allow here settles the offer and keeps the id of the rule it saved: \(String(describing: offer(hereMessage)))")
        }
        try require(shown(hereMessage), "A settled offer whose rule is in force is shown")
        guard let unrelated = store.addRuleRecord(RuleOffer.record(.action(.trash), conversationID: here)) else {
            throw NativeTaskFixture.Failure.assertion("An unrelated rule saves")
        }
        let standing = store.ruleStanding
        try require(store.revokeRuleRecord(id: unrelated.id) && store.ruleStanding != standing, "Removing a rule tells the chat to look again")
        try require(shown(hereMessage), "Removing an unrelated rule leaves the settled offer shown")
        try require(store.disableRuleRecord(id: ruleID), "The offer's rule switches off")
        try require(!shown(hereMessage), "A settled offer whose rule is switched off is not shown")
        try require(store.enableRuleRecord(id: ruleID) && shown(hereMessage), "Switching the rule back on shows the settled offer again")
        try require(store.revokeRuleRecord(id: ruleID), "The offer's rule is removed")
        try require(!shown(hereMessage), "A settled offer whose rule was removed is not shown")
        let message = store.conversations.first { $0.id == here }?.messages.first { $0.id == hereMessage }
        let blocks = message.map { NativeTaskTranscript.visibleBlocks(in: $0, companionThread: false) { store.ruleOfferInForce($0, messageID: hereMessage) } }
        try require(blocks?.isEmpty == true, "The transcript draws nothing for an offer whose rule was removed")
        let stored = try repository.messages(conversationID: here).first { $0.id == hereMessage }?.displayBlocks
        try require(stored == [.ruleOffer(settled)], "The stored offer is unchanged after its rule is removed")

        let older = try chat()
        let olderMessage = try place(NativeRuleOffer(subject: .action(.fileEdits), state: .allowedHere), in: older)
        try require(!shown(olderMessage), "An older settled offer with nothing in force behind it is not shown")
        guard let match = store.addRuleRecord(RuleOffer.record(.action(.fileEdits), conversationID: older)) else {
            throw NativeTaskFixture.Failure.assertion("The rule an older offer saved is in force")
        }
        try require(shown(olderMessage), "An older settled offer is shown while the exact rule it saves is in force in its chat")
        try require(store.revokeRuleRecord(id: match.id) && !shown(olderMessage), "An older settled offer is not shown once that rule is removed")

        let wide = try chat()
        let wideMessage = try place(NativeRuleOffer(subject: .action(.networkSends)), in: wide)
        guard let waitingWide = offer(wideMessage) else { throw NativeTaskFixture.Failure.assertion("The wide offer is placed") }
        store.answerRuleOffer(.allowEverywhere, messageID: wideMessage, blockID: waitingWide.blockID) { action in
            var rules = store.nativeRules
            rules.set(.act, for: action)
            store.updateNativeRules(rules)
            return true
        }
        try require(offer(wideMessage)?.state == .allowedEverywhere && shown(wideMessage), "An offer allowed everywhere is shown while the setting allows it")
        let beforeAsk = store.ruleStanding
        var asking = store.nativeRules
        asking.set(.ask, for: .networkSends)
        store.updateNativeRules(asking)
        try require(store.ruleStanding != beforeAsk && !shown(wideMessage), "An offer allowed everywhere is not shown once that kind asks again")

        let service = NativeServiceTool(tool: "switch_off", service: "Porch lamps", detail: "Switches a lamp off.", host: endpoint.host)
        let toolID = try lamps(true).toolID("switch_off")
        let serviceMessage = try place(NativeRuleOffer(subject: .tool(id: toolID, service: service), state: .allowedEverywhere), in: wide)
        try require(shown(serviceMessage), "A service tool allowed everywhere is shown while Plugins allows it")
        manager.authority.access.replaceServers([try lamps(false)])
        manager.refresh()
        try require(!shown(serviceMessage), "A service tool allowed everywhere is not shown once Plugins asks for it again")

        let waitingMessage = try place(NativeRuleOffer(subject: .action(.trash)), in: wide)
        try require(shown(waitingMessage), "A waiting offer is unaffected")
        let closedMessage = try place(NativeRuleOffer(subject: .action(.trash), state: .closed), in: wide)
        let failedMessage = try place(NativeRuleOffer(subject: .action(.trash), failed: true), in: wide)
        try require(shown(closedMessage) && shown(failedMessage), "Declined and failed offers are unaffected")
        print("  rule offer standing OK (allowed here, switched off and back on, removed, older offers, allowed everywhere, service tools, waiting offers untouched)")
    }
}
