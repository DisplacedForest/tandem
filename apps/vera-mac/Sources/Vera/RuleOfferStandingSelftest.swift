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
        store.tightenConversationRule(.ask, for: .networkSends, conversationID: older)
        try require(shown(wideMessage), "Another chat's stricter choice leaves the offer shown")
        let beforeTighten = store.ruleStanding
        store.tightenConversationRule(.ask, for: .networkSends, conversationID: wide)
        try require(store.ruleStanding != beforeTighten && !shown(wideMessage), "An offer allowed everywhere is not shown while its own chat asks first")
        store.clearConversationRule(for: .networkSends, conversationID: wide)
        try require(shown(wideMessage), "Removing the chat's stricter choice shows the offer allowed everywhere again")
        let beforeAsk = store.ruleStanding
        var asking = store.nativeRules
        asking.set(.ask, for: .networkSends)
        store.updateNativeRules(asking)
        try require(store.ruleStanding != beforeAsk && !shown(wideMessage), "An offer allowed everywhere is not shown once that kind asks again")

        let service = NativeServiceTool(tool: "switch_off", service: "Porch lamps", detail: "Switches a lamp off.", host: endpoint.host)
        let toolID = try lamps(true).toolID("switch_off")
        let serviceMessage = try place(NativeRuleOffer(subject: .tool(id: toolID, service: service), state: .allowedEverywhere), in: wide)
        try require(shown(serviceMessage), "A service tool allowed everywhere is shown while Plugins allows it")
        store.tightenConversationRule(.handOff, for: .serviceChanges, conversationID: wide)
        try require(!shown(serviceMessage), "A service tool allowed everywhere is not shown while its own chat doesn't allow service changes")
        store.clearConversationRule(for: .serviceChanges, conversationID: wide)
        try require(shown(serviceMessage), "Removing the chat's stricter choice shows the service tool line again")
        manager.authority.access.replaceServers([try lamps(false)])
        manager.refresh()
        try require(!shown(serviceMessage), "A service tool allowed everywhere is not shown once Plugins asks for it again")

        let waitingMessage = try place(NativeRuleOffer(subject: .action(.trash)), in: wide)
        try require(shown(waitingMessage), "A waiting offer is unaffected")
        let closedMessage = try place(NativeRuleOffer(subject: .action(.trash), state: .closed), in: wide)
        let failedMessage = try place(NativeRuleOffer(subject: .action(.trash), failed: true), in: wide)
        try require(shown(closedMessage) && shown(failedMessage), "Declined and failed offers are unaffected")
        let bare = try chat()
        guard let bareRule = store.addRuleRecord(RuleOffer.record(.action(.commands), conversationID: bare)) else {
            throw NativeTaskFixture.Failure.assertion("The bare chat's rule saves")
        }
        var bareOffer = NativeRuleOffer(subject: .action(.commands), state: .allowedHere)
        bareOffer.ruleID = bareRule.id
        guard let bareIndex = store.conversations.firstIndex(where: { $0.id == bare }) else { throw NativeTaskFixture.Failure.assertion("The bare chat is open") }
        let asked = Message(role: .user, text: "Run it.")
        var only = Message(role: .assistant, text: "")
        only.displayBlocks = [.ruleOffer(bareOffer)]
        try repository.saveMessage(asked, conversationID: bare, ordinal: 0)
        try repository.saveMessage(only, conversationID: bare, ordinal: 1)
        store.conversations[bareIndex].messages = [asked, only]
        func rows() -> Int { store.transcriptMessages(store.conversations.first { $0.id == bare }?.messages ?? []).count }
        try require(rows() == 2, "A message whose only content is a settled offer in force is drawn")
        try require(store.revokeRuleRecord(id: bareRule.id) && rows() == 1, "A message whose only content was the hidden offer is not drawn, so the chat has one row fewer")
        var worded = only
        worded.text = "Done."
        var paired = only
        paired.displayBlocks.append(.ruleOffer(NativeRuleOffer(subject: .action(.trash))))
        let hidden: (NativeRuleOffer) -> Bool = { _ in false }
        try require(!TranscriptVisibility.shows(only, offerShown: hidden) && TranscriptVisibility.shows(only, offerShown: { _ in true })
                    && TranscriptVisibility.shows(worded, offerShown: hidden)
                    && TranscriptVisibility.shows(paired) { $0.state == .waiting },
                    "Only a message with nothing else to show is left out when its offer hides")

        try await wholeServiceOffers()
        try hiddenRowAnchors(store, repository: repository)
        try companionPanelRecent(store)
        print("  rule offer standing OK (allowed here, switched off and back on, removed, older offers, allowed everywhere, service tools, waiting offers untouched)")
    }

    static func wholeServiceOffers() async throws {
        let require = NativeTaskFixture.require
        let hubID = "8b1c4f2e-3a6d-4e9b-9f7c-2d5a1e8b6c34"
        let address = URL(string: "https://garden-switches.test/mcp")!
        func hub(_ endpoint: URL) throws -> NativeMCPServerConfiguration {
            try NativeMCPServerConfiguration(id: hubID, name: "Garden switches", endpoint: endpoint, readTools: [],
                                             permissions: NativeMCPStandingPermission(all: true))
        }
        let configured = try hub(address)
        let toolID = configured.toolID("water_bed")
        let service = NativeServiceTool(tool: "water_bed", service: "Garden switches", detail: "Waters a bed.", host: address.host)
        var tagged = NativeRuleOffer(subject: .tool(id: toolID, service: service), state: .allowedEverywhere)
        tagged.serviceTag = configured.ruleTag
        let untagged = NativeRuleOffer(subject: .tool(id: toolID, service: service), state: .allowedEverywhere)
        let repository = try LocalChatRepository(inMemory: true)
        let id = UUID().uuidString
        var message = Message(role: .assistant, text: "Done.")
        message.displayBlocks = [.ruleOffer(tagged)]
        var conversation = Conversation(id: id, title: "Garden", messages: [], updatedAt: Date())
        try repository.saveConversation(conversation)
        try repository.saveMessage(message, conversationID: id, ordinal: 0)
        conversation.isPersisted = true
        conversation.messages = [message]
        let config = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        func open(_ manager: NativeMCPManager) -> ChatStore {
            let store = ChatStore(nativeConfig: config, nativeTransport: RuleOfferTransport(), repository: repository, nativeMCP: manager)
            store.conversations.insert(conversation, at: 0)
            return store
        }
        let manager = NativeMCPManager(servers: [configured])
        let store = open(manager)
        try require(manager.servers.first?.tools.isEmpty == true && store.ruleOfferInForce(tagged, messageID: message.id),
                    "A whole service allowed in Plugins keeps its line while the service is disconnected and lists no tools")
        try require(!store.ruleOfferInForce(untagged, messageID: message.id),
                    "An older block without its service tag still needs the tool list for a whole-service allowance")
        let relaunched = open(NativeMCPManager(servers: [try hub(address)]))
        let reread = try repository.messages(conversationID: id).first?.displayBlocks.first
        guard case .ruleOffer(let stored)? = reread else { throw NativeTaskFixture.Failure.assertion("The offer reads back after a relaunch") }
        try require(stored.serviceTag == configured.ruleTag && relaunched.ruleOfferInForce(stored, messageID: message.id),
                    "After a relaunch, before the service reconnects, the line still shows")
        manager.authority.access.replaceServers([try hub(URL(string: "https://garden-switches.test/v2/mcp")!)])
        manager.refresh()
        try require(!store.ruleOfferInForce(tagged, messageID: message.id), "A service moved to another address no longer keeps the line")
        manager.authority.access.replaceServers([])
        manager.refresh()
        try require(!store.ruleOfferInForce(tagged, messageID: message.id), "A removed service no longer keeps the line")
    }

    static func hiddenRowAnchors(_ store: ChatStore, repository: LocalChatRepository) throws {
        let require = NativeTaskFixture.require
        func build() throws -> (id: String, offer: UUID, rule: String) {
            let id = UUID().uuidString
            var conversation = Conversation(id: id, title: "Anchors", messages: [], updatedAt: Date())
            try repository.saveConversation(conversation)
            conversation.isPersisted = true
            guard let rule = store.addRuleRecord(RuleOffer.record(.action(.commands), conversationID: id)) else {
                throw NativeTaskFixture.Failure.assertion("The anchor chat's rule saves")
            }
            var settled = NativeRuleOffer(subject: .action(.commands), state: .allowedHere)
            settled.ruleID = rule.id
            let asked = Message(role: .user, text: "Run it.")
            let answered = Message(role: .assistant, text: "It ran.")
            var only = Message(role: .assistant, text: "")
            only.displayBlocks = [.ruleOffer(settled)]
            for (ordinal, message) in [asked, answered, only].enumerated() { try repository.saveMessage(message, conversationID: id, ordinal: ordinal) }
            conversation.messages = [asked, answered]
            store.conversations.insert(conversation, at: 0)
            return (id, only.id, rule.id)
        }
        func messages(_ id: String) -> [Message] { store.conversations.first { $0.id == id }?.messages ?? [] }
        func arrive(_ id: String, _ offer: UUID) throws {
            guard let index = store.conversations.firstIndex(where: { $0.id == id }),
                  let stored = try repository.messages(conversationID: id).first(where: { $0.id == offer }) else {
                throw NativeTaskFixture.Failure.assertion("The offer-only reply is stored")
            }
            store.conversations[index].messages.append(stored)
        }

        for hides in [true, false] {
            let chat = try build()
            var follow = TranscriptFollow()
            follow.scope(chat.id, sends: 0)
            follow.replies(store.transcriptReplies(messages(chat.id)), rows: store.transcriptIDs(messages(chat.id)))
            follow.hold()
            try arrive(chat.id, chat.offer)
            follow.replies(store.transcriptReplies(messages(chat.id)), rows: store.transcriptIDs(messages(chat.id)))
            try require(follow.unseenReplies(store.transcriptReplies(messages(chat.id))) == [chat.offer],
                        "An offer-only reply that arrives while the reader is scrolled up is a new reply")
            if hides { try require(store.revokeRuleRecord(id: chat.rule), "The anchor chat's rule is removed") }
            let replies = store.transcriptReplies(messages(chat.id))
            follow.replies(replies, rows: store.transcriptIDs(messages(chat.id)))
            let waiting = follow.unseenReplies(replies)
            if hides {
                try require(waiting.isEmpty && !replies.contains(chat.offer),
                            "A new reply that becomes hidden leaves the unread count and is no jump target")
            } else {
                try require(waiting == [chat.offer], "With nothing hidden, the new reply stays unread as before")
            }

            let defaults = AppLocations.scratchPreferences()
            let continuity = CompanionTranscriptContinuity(defaults: defaults)
            _ = continuity.begin(conversationID: chat.id, messages: store.transcriptIDs(messages(chat.id)) + (hides ? [chat.offer] : []))
            continuity.finishRestoring(conversationID: chat.id)
            continuity.scrollPhaseChanged(.interacting)
            continuity.observe(visible: [chat.offer], ordered: [chat.offer], conversationID: chat.id)
            continuity.observe(nearBottom: false, conversationID: chat.id)
            let reopened = CompanionTranscriptContinuity(defaults: defaults)
            let anchor = reopened.begin(conversationID: chat.id, messages: store.transcriptIDs(messages(chat.id)))
            if hides {
                try require(anchor == nil, "A saved reading position on a message that is now hidden falls back to the bottom")
            } else {
                try require(anchor == chat.offer, "With nothing hidden, the saved reading position is restored as before")
            }
        }
    }

    static func companionPanelRecent(_ store: ChatStore) throws {
        let require = NativeTaskFixture.require
        store.ensureVeraThread()
        guard let thread = store.veraThreadID, let index = store.conversations.firstIndex(where: { $0.id == thread }),
              let rule = store.addRuleRecord(RuleOffer.record(.action(.commands), conversationID: thread)) else {
            throw NativeTaskFixture.Failure.assertion("The companion's conversation and its rule exist")
        }
        let readable = (1...6).map { Message(role: $0.isMultiple(of: 2) ? .assistant : .user, text: "Line \($0).") }
        var settled = NativeRuleOffer(subject: .action(.commands), state: .allowedHere)
        settled.ruleID = rule.id
        var only = Message(role: .assistant, text: "")
        only.displayBlocks = [.ruleOffer(settled)]
        store.conversations[index].messages = readable + [only]
        try require(store.revokeRuleRecord(id: rule.id), "The companion's offer rule is removed")
        let recent = CompanionPanelView.recent(store.conversations[index].messages, store: store)
        try require(recent.map(\.id) == readable.map(\.id), "The companion panel shows the six readable messages and no empty row for a hidden offer")
    }
}
