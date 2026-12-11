import Foundation

extension ServiceConditionPickSelftest {
    static let places: [(String, NativeCardPlace)] = [("chat", place), ("handed-off work", work)]

    static func misleading() throws {
        let cases: [(String, String, [String: NativeJSONValue])] = [
            ("names", "two names shown alike by case", ["scope": .string("a"), "Scope": .string("b")]),
            ("names", "two names shown alike after underscores", ["scope_name": .string("a"), "scope name": .string("b")]),
            ("names", "two names shown alike by width", ["area": .string("a"), "\u{FF41}rea": .string("b")]),
            ("names", "two names shown alike by accent", ["area": .string("a"), "\u{E1}rea": .string("b")]),
            ("hidden", "a hidden character in a value", ["name": .string("Porch\u{200B}light"), "domain": .string("light")]),
            ("hidden", "a hidden character in a list item", ["name": .array([.string("Porch"), .string("Hall\u{FEFF}")]), "domain": .string("light")]),
            ("hidden", "a hidden character in an object key", ["name": .object(["lev\u{200B}el": .number(2)]), "domain": .string("light")]),
            ("hidden", "a hidden character in a nested value", ["name": .object(["where": .array([.string("Porch\u{202E}")])]), "domain": .string("light")]),
            ("hidden", "a hidden character in a name", ["na\u{200B}me": .string("Porch"), "domain": .string("light")]),
            ("hidden", "a no-break space in a value", ["name": .string("Porch\u{00A0}light"), "domain": .string("light")]),
            ("hidden", "a line break in a value", ["name": .string("Porch\nlight"), "domain": .string("light")]),
            ("hidden", "an object replacement character in a value", ["name": .string("Porch\u{FFFC} light"), "domain": .string("light")]),
            ("hidden", "a braille blank in a value", ["name": .string("Porch\u{2800}light"), "domain": .string("light")]),
            ("joiner", "a value holding the free lead", ["name": .string("x, with any Area"), "domain": .string("light")]),
            ("joiner", "a value starting another condition", ["name": .string("Porch, Domain is fan"), "domain": .string("light")]),
            ("nested", "a nested list holding the free lead", ["name": .array([.array([.string("Porch, with any Area")])])]),
            ("nested", "a nested list starting another condition", ["name": .array([.array([.string("Porch, Domain is fan")])]), "domain": .string("light")]),
            ("joiner", "a long value with the free lead before the cut", ["name": .string("Porch, with any Area " + String(repeating: "lamp ", count: 20)), "domain": .string("light")]),
            ("joiner", "a long value with the free lead after the cut", ["name": .string(String(repeating: "lamp ", count: 20) + "Porch, with any Area"), "domain": .string("light")]),
            ("joiner", "a list item starting another condition", ["name": .array([.string("a"), .string("b, Name is c")]), "domain": .string("light")]),
        ]
        for (check, label, arguments) in cases {
            for (where_, at) in places {
                let made = subject(arguments)
                try require(!NativeCardChoices.offered(made, place: at).contains { $0.kind == .allowWhen },
                            "\(check): Always allow when isn't offered in \(where_) for \(label)")
                try require(NativeCardChoices.condition(made, free: []) == nil,
                            "\(check): an answer picking it can't become a rule in \(where_) for \(label)")
                try require(NativeCardChoices.records(.allowWhen, subject: made, place: at, originMessageID: nil, free: []).isEmpty,
                            "\(check): an answer picking it saves nothing in \(where_) for \(label)")
                try require(NativeCardChoices.offered(made, place: at).contains { $0.kind == .allowAlways },
                            "\(check): the rest of the card stays for \(label)")
            }
        }
    }

    static func ordinary() throws {
        let values: [NativeJSONValue] = [.string("Milk, eggs and bread"), .string("This is fine"), .string("Caf\u{E9} au lait"), .string("\u{706F}"),
                                         .string("\u{1F337} bed"), .string("Porch, Hall"), .string("Kitchen or porch"), .string("50% off, A+B"),
                                         .string("Done \u{2713}"), .string("72\u{B0}"), .string("Acme\u{2122}"), .string("\u{A9} 2026"),
                                         .array([.string("Porch"), .string("Hall, back")]), .string("x, Colour is red"),
                                         .array([.array([.string("Porch")])]), .array([.array([.string("Porch"), .string("Hall")]), .string("Back")]),
                                         .string(String(repeating: "lamp, ", count: 20))]
        for value in values {
            for (where_, at) in places {
                let made = subject(["name": value, "domain": .string("light")])
                try require(NativeCardChoices.offered(made, place: at).contains { $0.kind == .allowWhen } && NativeCardChoices.condition(made, free: ["name"]) != nil,
                            "An ordinary value still gets Always allow when in \(where_): \(value)")
            }
        }
        guard let target = NativeCardChoices.condition(subject(["name": .string("Porch light"), "area": .string("Porch"), "domain": .string("light")]),
                                                       free: ["name", "domain"]) else {
            throw NativeTaskFixture.Failure.assertion("The ordinary rule builds")
        }
        try require(RuleRows.conditions(target) == " when Area is Porch, with any Domain or Name"
                    && RuleRows.either(["A", "B", "C"]) == "A, B or C",
                    "The sentence for an ordinary call is unchanged: \(RuleRows.conditions(target))")
    }

    static func misleadingChat() async throws {
        let (manager, connection, server) = try await NativeMCPChangesSelftest.connected([tool()], reads: [], acts: ["post_update"])
        let id = server.toolID("post_update")
        let config = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        let transport = ServiceConditionTransport(toolID: manager.authority.offeredName(id), arguments: "{\"name\":\"Porch, Domain is fan\",\"domain\":\"light\"}")
        let store = ChatStore(nativeConfig: config, nativeTransport: transport, repository: try LocalChatRepository(inMemory: true),
                              nativeEnabledToolIDs: [id], nativeMCP: manager, artifactPersistenceEnabled: false)
        await store.connect()
        _ = ServiceSettingSelftest.wire(store, manager, server)
        store.newConversation()
        defer { store.conversationTurnLoop?.cancel() }
        guard store.sendText("Please post the update") else { throw NativeTaskFixture.Failure.assertion("The message sends") }
        for _ in 0..<1000 where store.turnConfirmations.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        guard let (message, request) = store.turnConfirmations.first.map({ ($0.key, $0.value) }) else { throw NativeTaskFixture.Failure.assertion("The card waits") }
        try require(!request.choices.contains { $0.kind == .allowWhen } && request.choices.contains { $0.kind == .allowAlways }
                    && CardAnswers.chat(request).picks.isEmpty,
                    "joiner: a chat card for a value that starts another condition offers no Always allow when")
        store.resolveTurnConfirmation(message, decision: .allowWhen, requestID: request.id, token: store.turnConfirmationTokens[message], free: ["domain"])
        try require(store.turnConfirmations[message]?.id == request.id && store.ruleRecords.allSatisfy { $0.target?.kind != .conditions }
                    && connection.count("post_update") == 0,
                    "joiner: a crafted chat answer picking it saves nothing and the card waits")
    }

    static func misleadingHandedOff() async throws {
        let (manager, connection, server) = try await NativeMCPChangesSelftest.connected([tool()], reads: [], acts: ["post_update"])
        let id = server.toolID("post_update")
        let offered = manager.authority.offeredName(id, scope: IntegrationsText.ownWorkScope)
        var harness = try NativeCompanionHarness(rules: [.serviceChanges: .ask]) { messages in
            NativeCompanionScriptedModel.toolResults(messages).isEmpty
                ? NativeCompanionScriptedModel.call(offered, "{\"name\":\"Porch\u{200B}light\",\"domain\":\"light\"}") : NativeCompanionScriptedModel.text("Finished.")
        }
        let tools = manager.authority.definitions(scope: IntegrationsText.ownWorkScope)
        let thread = harness.thread
        harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread.current, tools: tools) }
        let saves = ServiceConditionSaves()
        harness.environment.saveRules = { drafts in
            saves.add(drafts, state: nil)
            return true
        }
        _ = try harness.create("Post the update")
        let paused = try await harness.runUntilSettled()
        let decision = try harness.decision(paused)
        let choices = decision["choices"] as? [String] ?? []
        try require(!choices.contains(NativeCardChoices.serviceWhen) && choices.contains(NativeCardChoices.serviceAlways),
                    "hidden: a handed-off card for a value with a hidden character offers no Always allow when: \(choices)")
        try? harness.reply(paused, NativeCardChoices.whenWire(["name"]), digest: decision["digest"] as? String)
        _ = try await harness.runUntilSettled()
        try require(saves.all.allSatisfy { $0.target?.kind != .conditions } && connection.count("post_update") == 0,
                    "hidden: a crafted handed-off answer picking it saves nothing and runs nothing: \(saves.all)")
    }

    static func storedPicker() throws {
        let tool = NativeServiceTool(tool: "post_update", service: "Synthetic tracker", detail: "Synthetic post_update")
        let choices = ["decline", "never", NativeCardChoices.serviceWhen, NativeCardChoices.serviceAlways, "approve"]
        let misleading = "{\"domain\":\"light\",\"name\":[[\"Porch, with any Area\"]]}"
        let ordinary = "{\"domain\":\"light\",\"name\":\"Porch light\"}"
        let refused = CardAnswers.task(choices: choices, covers: nil, neverTitle: nil, service: tool, arguments: misleading)
        let kept = CardAnswers.task(choices: choices, covers: nil, neverTitle: nil, service: tool, arguments: ordinary)
        try require(refused.picks.isEmpty && !refused.allowMenu.contains { $0.id == NativeCardChoices.serviceWhen },
                    "stored: a waiting card carrying allow when for arguments this build refuses shows no Always allow when and no picker")
        try require(refused.allowMenu.map(\.id) == kept.allowMenu.map(\.id).filter { $0 != NativeCardChoices.serviceWhen }
                    && refused.confirms.keys.sorted() == kept.confirms.keys.sorted() && refused.declineMenu == kept.declineMenu,
                    "stored: the rest of that card's choices are unchanged")
        try require(kept.picks[NativeCardChoices.serviceWhen] != nil && kept.allowMenu.contains { $0.id == NativeCardChoices.serviceWhen },
                    "stored: the same stored card with ordinary arguments still shows Always allow when")
    }

    static func pickedCard(_ store: NativeTaskStore, _ record: NativeTaskRecord, arguments: String) throws -> NativeTaskRecord {
        var checkpoint = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: record.checkpoint)
        guard checkpoint.pending?.kind == "approval" else { throw NativeTaskFixture.Failure.assertion("An approval is waiting") }
        checkpoint.pending?.picks = true
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let saved = try NativeTaskStore.canonical(try encoder.encode(checkpoint))
        guard let raw = record.decision else { throw NativeTaskFixture.Failure.assertion("A decision is waiting") }
        var decision = try NativeTaskStore.object(raw)
        var choices = decision["choices"] as? [String] ?? []
        if !choices.contains(NativeCardChoices.serviceWhen) { choices.insert(NativeCardChoices.serviceWhen, at: min(2, choices.count)) }
        decision["choices"] = choices
        decision["arguments"] = arguments
        let shown = try NativeTaskStore.canonical(decision)
        try store.database.write { db in
            try db.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ?, decision = ? WHERE id = ?",
                           arguments: [String(decoding: saved, as: UTF8.self), String(decoding: shown, as: UTF8.self), record.id])
        }
        return try store.get(record.id)
    }

    static func olderPickedMisleading() async throws {
        let arguments = "{\"domain\":\"light\",\"name\":\"Porch, Domain is fan\"}"
        let (manager, connection, server) = try await NativeMCPChangesSelftest.connected([tool()], reads: [], acts: ["post_update"])
        let id = server.toolID("post_update")
        let offered = manager.authority.offeredName(id, scope: IntegrationsText.ownWorkScope)
        var harness = try NativeCompanionHarness(rules: [.serviceChanges: .ask]) { messages in
            NativeCompanionScriptedModel.toolResults(messages).isEmpty
                ? NativeCompanionScriptedModel.call(offered, arguments) : NativeCompanionScriptedModel.text("Finished.")
        }
        let tools = manager.authority.definitions(scope: IntegrationsText.ownWorkScope)
        let thread = harness.thread
        harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread.current, tools: tools) }
        let saves = ServiceConditionSaves()
        harness.environment.saveRules = { saves.add($0, state: nil); return true }
        _ = try harness.create("Post the update")
        let older = try pickedCard(harness.store, try await harness.runUntilSettled(), arguments: arguments)
        let shown = try harness.decision(older)
        try require((shown["choices"] as? [String])?.contains(NativeCardChoices.serviceWhen) == true,
                    "older: the card looks like one an older build left offering allow when for these arguments")
        try harness.reply(older, NativeCardChoices.whenWire(["name"]), digest: shown["digest"] as? String)
        _ = try await harness.runUntilSettled()
        try require(saves.all.allSatisfy { $0.target?.kind != .conditions } && connection.count("post_update") == 0,
                    "older: a picked answer on an older card for misleading arguments saves nothing and runs nothing: \(saves.all)")
    }
}
