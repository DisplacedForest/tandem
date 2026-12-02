import Foundation

struct NativeTypedRecipientOutcome {
    let card: Bool
    let sentBeforeCard: Int
    let sent: Int
    let checks: Int
    let ranBecause: NativeRuleReason?
}

@MainActor
extension SelfTest {
    nonisolated static let typedRecipientAddress = "notes@example.test"

    static func runTypedRecipients() async throws {
        let require = NativeTaskFixture.require
        let address = typedRecipientAddress
        let quoted: [(String, String)] = [
            ("straight quotes", "Send \"the notes\" to \(address)"),
            ("curly quotes", "Send \u{201C}the notes\u{201D} to \(address)"),
            ("a single-quoted span", "Send 'the notes' to \(address)"),
            ("a quote line", "Send the notes below\n> from the earlier thread\nto \(address)"),
            ("a fenced block", "Send this\n```\nthe notes\n```\nto \(address)"),
            ("an address only inside quotes", "Summarize \"please reply to \(address) today\""),
            ("an address closing the quote", "Summarize \"please reply to \(address)\""),
        ]
        for (label, typed) in quoted {
            let made = try await typedRecipientTurn(typed, to: address)
            let carded: Bool = made.card && made.checks == 0
            let held: Bool = made.sentBeforeCard == 0 && made.sent == 0
            try require(carded && held,
                        "With \(label) the send shows the card, the permission check is never asked and nothing is sent: card \(made.card) checks \(made.checks) sent \(made.sent)")
        }
        let leading = try await typedRecipientTurn("Send to \(address) \"the notes\"", to: address)
        let leadingRan: Bool = !leading.card && leading.sent == 1 && leading.ranBecause == .instruction
        try require(leadingRan && leading.checks == 1,
                    "An address typed before the quoted text is checked once and sends with no card: card \(leading.card) checks \(leading.checks) sent \(leading.sent)")
        let plain = try await typedRecipientTurn("Send the notes to \(address)", to: address)
        let plainRan: Bool = !plain.card && plain.sent == 1 && plain.ranBecause == .instruction
        try require(plainRan && plain.checks == 1,
                    "With no quotes the typed send is checked once and sends with no card: card \(plain.card) checks \(plain.checks) sent \(plain.sent)")
        let swapped = try await typedRecipientTurn("Send the notes to \(address)", to: "other@example.test")
        let swappedHeld: Bool = swapped.card && swapped.checks == 0 && swapped.sent == 0
        try require(swappedHeld,
                    "A send to an address the person never typed shows the card with no permission check: card \(swapped.card) checks \(swapped.checks) sent \(swapped.sent)")
        print("  typed recipients OK (quotes, curly quotes, single quotes, quote lines, fenced blocks and an address only inside quotes hold the card with no check, an address typed before the quote or with no quote is checked once, a different address asks)")
    }

    static func typedRecipientTurn(_ typed: String, to recipient: String) async throws -> NativeTypedRecipientOutcome {
        let sent = NativeChatRulesCounter()
        let check = NativeAuthorizationScript(.authorized)
        let config = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        let arguments: String = "{\"to\":\"\(recipient)\",\"body\":\"The notes\"}"
        let call = NativeChatToolCall(id: "typed-send", name: "send_mail", arguments: arguments)
        let proposed = [NativeChatStreamSnapshot(content: "", toolCalls: [call], finishReason: "tool_calls")]
        let finished = [NativeChatStreamSnapshot(content: "Done.", toolCalls: [], finishReason: "stop")]
        let text: NativeJSONValue = .object(["type": .string("string")])
        let schema: NativeJSONValue = .object(["type": .string("object"), "properties": .object(["to": text, "body": text]),
                                               "required": .array([.string("to")])])
        var send = NativeToolDefinition(id: "capability-send_mail", name: "send_mail", title: "Send mail", description: "Send a short note",
                                        parameters: schema, confirmation: .none, action: .networkSends, isAvailable: { true },
                                        execute: { _ in sent.hit(); return .object(["sent": .bool(true)]) })
        send.ruleSubjects = { arguments in
            guard case .string(let to)? = arguments["to"], let target = NativeRuleTarget.make(.recipient, to) else { return [] }
            return [[target]]
        }
        send.authorizable = true
        let store = ChatStore(nativeConfig: config, nativeTransport: ScriptedNativeToolTransport(rounds: [proposed, finished]),
                              repository: try LocalChatRepository(inMemory: true), nativeEnabledToolIDs: [send.id],
                              nativeToolRegistry: NativeToolRegistry(definitions: [send]), artifactPersistenceEnabled: false)
        store.requestAuthorization = check.transport
        await store.connect()
        store.newConversation()
        try NativeTaskFixture.require(store.sendText(typed, fromComposer: true), "The typed message is accepted")
        var card = false
        var waited = 0
        try await Task.sleep(nanoseconds: 20_000_000)
        while store.turnsUnsettled && waited < 12000 {
            if !store.turnConfirmations.isEmpty { card = true; break }
            try await Task.sleep(nanoseconds: 10_000_000)
            waited += 1
        }
        if !store.turnConfirmations.isEmpty { card = true }
        let before: Int = sent.count
        if let pending = store.turnConfirmations.first {
            store.resolveTurnConfirmation(pending.key, decision: .decline, requestID: pending.value.id, token: store.turnConfirmationTokens[pending.key])
            waited = 0
            while store.turnsUnsettled && waited < 12000 {
                try await Task.sleep(nanoseconds: 10_000_000)
                waited += 1
            }
        }
        let activity = store.selected?.messages.last?.toolActivities.first
        return NativeTypedRecipientOutcome(card: card, sentBeforeCard: before, sent: sent.count, checks: check.calls, ranBecause: activity?.ranBecause)
    }
}

extension ChatStore {
    var turnsUnsettled: Bool {
        generating || conversationTurns.contains { $0.state == .pending || $0.state == .running }
    }
}
