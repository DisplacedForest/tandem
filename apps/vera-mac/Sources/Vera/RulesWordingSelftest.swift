import Foundation
import GRDB

@MainActor
extension SelfTest {
    nonisolated static let rulesWordingChat = "wording-chat"
    nonisolated static let rulesWordingThread = "wording-thread"
    nonisolated static let rulesWordingBanned: [String] = ["leave it to me", "leave to you", "leave it to you", "do it without asking"]

    static func rulesWordingClean(_ text: String) -> Bool {
        let lowered: String = text.lowercased()
        for phrase in rulesWordingBanned where lowered.contains(phrase) { return false }
        return !lowered.hasSuffix(" to me")
    }

    static func rulesWordingResolver(_ rules: NativeRules = .defaults, chat: NativeConversationRules = NativeConversationRules(),
                                     records: [NativeRuleRecord] = []) -> NativeRuleResolver {
        let source = NativeRuleSource()
        source.setGlobal(rules)
        source.set(chat, for: rulesWordingChat)
        source.setRecords(records)
        return source.resolver(for: rulesWordingChat, requestText: "")
    }

    static func rulesWordingPlaces() -> RulePlaces {
        RulePlaces(chats: [rulesWordingChat: "Greenhouse notes"], companionThreadID: rulesWordingThread, projects: ["p1": "Garden"],
                   schedules: ["s1": "Morning check"], work: ["w1": "Seed order"], tools: ["garden-log": "update_item"])
    }

    static func rulesWordingRecords(_ effect: NativeRuleEffect) -> [NativeRuleRecord] {
        var records: [NativeRuleRecord] = []
        if let prefix = NativeRuleTarget.make(.commandPrefix, "rm") {
            records.append(NativeRuleRecord(action: .commands, toolID: NativeCommandTools.toolID, target: prefix, effect: effect, statement: "Prefix"))
        }
        if let folder = NativeRuleTarget.make(.folder, "/Volumes/Notes") {
            records.append(NativeRuleRecord(action: .fileEdits, target: folder, effect: effect, statement: "Folder"))
            records.append(NativeRuleRecord(action: .trash, target: folder, effect: effect, statement: "Trash"))
        }
        if let recipient = NativeRuleTarget.make(.recipient, "orders@example.test") {
            records.append(NativeRuleRecord(action: .networkSends, target: recipient, effect: effect, statement: "Recipient"))
        }
        if let service = NativeRuleTarget.make(.service, "orders@example.test") {
            records.append(NativeRuleRecord(action: .networkSends, target: service, effect: effect, statement: "Service"))
        }
        if effect != .allow {
            records.append(NativeRuleRecord(action: nil, toolID: NativeCommandTools.toolID, effect: effect, statement: "Commands"))
        }
        records.append(NativeRuleRecord(action: .serviceChanges, toolID: "svc-update", effect: effect, statement: "Service: update_item"))
        records.append(NativeRuleRecord(action: .networkSends, toolID: "garden-log", effect: effect, statement: "Tool: update_item"))
        for action in NativeActionClass.allCases {
            records.append(NativeRuleRecord(action: action, effect: effect, statement: "Action"))
        }
        records.append(NativeRuleRecord(action: nil, effect: effect, statement: "Nothing"))
        return records
    }

    static func rulesWordingWhys() -> [NativeRuleWhy] {
        var whys: [NativeRuleWhy] = RefusalCopy.samples()
        for choice in NativeRuleChoice.allCases {
            whys.append(NativeRuleWhy(kind: .unsaved, action: .commands, handsOff: choice == .handOff, choice: choice, source: .settings))
            whys.append(NativeRuleWhy(kind: .unsaved, action: .fileEdits, handsOff: choice == .handOff, choice: choice, source: .chat))
            whys.append(NativeRuleWhy(kind: .outside, action: .commands, handsOff: choice == .handOff, choice: choice, source: .settings))
        }
        for effect in NativeRuleEffect.allCases {
            for record in rulesWordingRecords(effect) {
                whys.append(NativeRuleWhy(kind: .rule, action: record.action ?? .commands, handsOff: effect != .ask, rule: .init(record)))
            }
        }
        for item in NativeFloorItem.allCases {
            whys.append(NativeRuleWhy(kind: .held, action: item.actionClass ?? .otherChanges, handsOff: true, item: item))
        }
        return whys
    }

    static func rulesWordingTexts() -> [String] {
        var texts: [String] = []
        let places: RulePlaces = rulesWordingPlaces()
        for name in [Optional("Sprout"), nil] {
            texts += RulesCopy.screenStrings(name: name)
            texts += RulesAdvancedCopy.screenStrings(name: name)
            texts += StoppedStepCopy.strings(name: name)
            for item in NativeFloorItem.allCases {
                texts.append("\(RulesAdvancedCopy.takeBack): \(item.title)")
            }
            for why in rulesWordingWhys() {
                texts.append(RefusalCopy.label(why))
                texts.append(RefusalCopy.plain(why, places: places, name: name))
                texts.append(RefusalCopy.forModel(why))
                texts.append(StoppedStepCopy.line(NativeTaskStop.left, why: why).plain(name: name))
            }
        }
        var records: [NativeRuleRecord] = []
        for effect in NativeRuleEffect.allCases {
            records += rulesWordingRecords(effect)
        }
        for record in records {
            texts.append(RuleRows.sentence(record, tools: places.tools))
        }
        let chats: [(id: String, rules: NativeConversationRules)] = NativeRuleChoice.allCases.map { choice in
            let choices: [NativeActionClass: NativeRuleChoice] = Dictionary(uniqueKeysWithValues: NativeActionClass.allCases.map { ($0, choice) })
            return (id: rulesWordingChat, rules: NativeConversationRules(choices: choices))
        }
        let rows: [RuleRow] = RuleRows.rows(records: records, chatRules: chats, places: places)
        texts += RuleRows.screenStrings(rows, name: "Sprout")
        for action in NativeActionClass.allCases {
            for choice in NativeRuleChoice.allCases {
                texts.append(RuleRows.chatSentence(action, choice))
            }
        }
        for action in NativeActionClass.configurable {
            for choice in NativeRuleChoice.allCases {
                texts.append(NativeCompanionProfileTools.cardPrompt(action, choice))
                let change: (action: String, value: String, category: String?) = ("rule", choice.rawValue, action.rawValue)
                let asks: String = NativeCompanionProfileTools.asks(change) ?? ""
                texts.append(asks.replacingOccurrences(of: NativeCompanionProfileTools.meaning(.act), with: ""))
            }
        }
        for configured in [true, false] {
            let tools: [NativeChatToolDescriptor] = NativeChatToolCatalog.tools(veraAPIConfigured: configured, imageConfigured: configured,
                                                                               searchConfigured: configured)
            texts += tools.map(\.summary)
            texts += tools.map(\.setup)
        }
        return texts
    }

    static func runRulesWording() async throws {
        let require = NativeTaskFixture.require
        let titles: [String] = NativeRuleChoice.allCases.map(\.title)
        try require(titles == ["Allowed", "Ask first", "Not allowed"], "The three choices read Allowed, Ask first and Not allowed: \(titles)")

        let texts: [String] = rulesWordingTexts()
        try require(texts.count > 200, "The wording check covers every sentence: \(texts.count)")
        for text in texts {
            try require(rulesWordingClean(text), "No old choice wording: \(text)")
        }

        try rulesWordingPins()
        try rulesWordingPlacesRead()
        try rulesWordingLabels()
        try rulesWordingStored()
        print("  rules wording OK (titles, every sentence, exact strings, stored values, labels)")
    }

    static func rulesWordingPins() throws {
        let require = NativeTaskFixture.require
        let records: [NativeRuleRecord] = rulesWordingRecords(.handOff)
        let tools: [String: String] = rulesWordingPlaces().tools
        let sentences: [String] = records.map { RuleRows.sentence($0, tools: tools) }
        let expected: [String] = [
            "Not allowed: commands that start with rm", "Not allowed: file edits in Notes", "Not allowed: moving things in Notes to the Trash",
            "Not allowed: sending to orders@example.test", "Not allowed: sending to orders@example.test", "Not allowed: commands",
            "Not allowed: \u{201C}Update item\u{201D}", "Not allowed: update_item",
        ]
        try require(Array(sentences.prefix(expected.count)) == expected, "Not allowed rows read plainly: \(sentences)")
        let fileEdits = NativeRuleRecord(action: .fileEdits, effect: .handOff, statement: "Action")
        let payments = NativeRuleRecord(action: .payments, effect: .handOff, statement: "Action")
        let nothing = NativeRuleRecord(action: nil, effect: .handOff, statement: "Nothing")
        try require(RuleRows.sentence(fileEdits) == "Not allowed: file edits", "A whole kind: \(RuleRows.sentence(fileEdits))")
        try require(RuleRows.sentence(payments) == "Not allowed: pay or transfer money", "Another kind: \(RuleRows.sentence(payments))")
        try require(RuleRows.sentence(nothing) == "Not allowed: this action", "No kind: \(RuleRows.sentence(nothing))")
        for sentence in sentences {
            try require(!sentence.contains("::"), "No double colon: \(sentence)")
        }
        let askTool = NativeRuleRecord(action: .networkSends, toolID: "garden-log", effect: .ask, statement: "Tool: update_item")
        let allowService = NativeRuleRecord(action: .serviceChanges, toolID: "svc-update", effect: .allow, statement: "Service: update_item")
        let neverCommands = NativeRuleRecord(action: nil, toolID: NativeCommandTools.toolID, effect: .forbid, statement: "Commands")
        try require(RuleRows.sentence(askTool, tools: tools) == "Always ask before: update_item", "Ask rows are unchanged: \(RuleRows.sentence(askTool, tools: tools))")
        try require(RuleRows.sentence(allowService) == "Always allow \u{201C}Update item\u{201D}", "A raw saved name is quoted in readable words: \(RuleRows.sentence(allowService))")
        try require(RuleRows.sentence(neverCommands) == "Never run commands", "Never rows are unchanged")
        try require(RuleRows.chatSentence(.commands, .handOff) == "Not allowed: commands", "A stricter chat reads Not allowed")
        try require(RuleRows.chatSentence(.trash, .ask) == "Always ask before moving files to the Trash", "Ask chat rows are unchanged")

        try require(RulesAdvancedCopy.confirm(.withoutAsking(.payments), name: "Sprout") == "Allow", "The Advanced confirm reads Allow")
        try require(RulesAdvancedCopy.question(.withoutAsking(.payments), name: "Sprout") == "Let Sprout pay or transfer money without asking?", "The question stays")
        try require(RulesAdvancedCopy.takeBack == "Set back to Not allowed", "The take back button")
        try require("\(RulesAdvancedCopy.takeBack): \(NativeFloorItem.payments.title)" == "Set back to Not allowed: Pay or transfer money", "The take back label")
        let detail: String = RulesAdvancedCopy.detail(.open, name: "Sprout")
        try require(detail == "This is where you can let Sprout do things that are otherwise not allowed.", "The Advanced detail: \(detail)")
        try require(RulesCopy.floorSectionTitle == "Not allowed", "The floor section title")

        let held = NativeRuleWhy(kind: .held, action: .payments, handsOff: true, item: .payments)
        try require(RefusalCopy.plain(held) == "\"Pay or transfer money\" isn't allowed unless you turn it on under Advanced in Rules.", "The held line")
        let risky = NativeRuleWhy(kind: .unsaved, action: .riskyCommands, handsOff: true, choice: .handOff, source: .settings, trigger: .init(.program, "sudo"))
        try require(RefusalCopy.plain(risky) == "\"Run risky commands\" is set to Not allowed, and this command asks for administrator rights.", "The risky line")
        let tightened = NativeRuleWhy(kind: .unsaved, action: .fileEdits, handsOff: true, choice: .handOff, source: .chat)
        try require(RefusalCopy.plain(tightened) == "\"Edit files in shared folders\" is set to Not allowed in this chat.", "The chat line")
        try require(RefusalCopy.notAllowed == "Not allowed", "The label")
        let model: String = RefusalCopy.forModel(risky)
        try require(model.hasPrefix("This action was not run. The user sees: Not allowed. \"Run risky commands\" is set to Not allowed"), "The model line: \(model)")

        try require(StoppedStepCopy.line(NativeTaskStop.left, why: held).plain(name: "Sprout") == "Sprout did not run this step. It's not allowed.", "A Not allowed stop")
        let asked = NativeRuleWhy(kind: .unsaved, action: .trash, handsOff: false, choice: .ask, source: .settings)
        try require(StoppedStepCopy.line(NativeTaskStop.left, why: asked).plain(name: nil) == "Your companion did not run this step. It's left to you.", "An Ask first stop")
        try require(StoppedStepCopy.line(NativeTaskStop.left).plain(name: "Sprout") == "Sprout did not run this step. It's left to you.", "A stop with no reason")
        let lines: [String] = StoppedStepCopy.strings(name: "Sprout")
        try require(lines.contains("Sprout did not run this step. It's not allowed."), "The Not allowed line is listed")
        try require(lines.contains("Sprout did not run this step. It's left to you."), "The left to you line is listed")

        try require(NativeCompanionProfileTools.cardPrompt(.commands, .act) == "Set \"Run commands in shared folders\" to Allowed?", "Card Allowed")
        try require(NativeCompanionProfileTools.cardPrompt(.commands, .ask) == "Set \"Run commands in shared folders\" to Ask first?", "Card Ask first")
        try require(NativeCompanionProfileTools.cardPrompt(.commands, .handOff) == "Set \"Run commands in shared folders\" to Not allowed?", "Card Not allowed")
        let lead = "Change a permission rule in this conversation: set \"Run commands in shared folders\" to "
        let act: String = NativeCompanionProfileTools.asks(("rule", "act", "commands")) ?? ""
        let ask: String = NativeCompanionProfileTools.asks(("rule", "ask", "commands")) ?? ""
        let hand: String = NativeCompanionProfileTools.asks(("rule", "hand_off", "commands")) ?? ""
        try require(act == lead + "\"Allowed\", which means do it without asking.", "Check text Allowed: \(act)")
        try require(ask == lead + "\"Ask first\".", "Check text Ask first: \(ask)")
        try require(hand == lead + "\"Not allowed\", which means never do it.", "Check text Not allowed: \(hand)")

        let summary: String = NativeChatToolCatalog.tools(veraAPIConfigured: false).first { $0.id == NativeCommandTools.toolID }?.summary ?? ""
        let wanted = "Runs commands inside a folder you shared. Your rules decide whether each one is allowed, asks first, or isn't allowed."
        try require(summary == wanted, "The commands summary: \(summary)")
    }

    static func rulesWordingPlacesRead() throws {
        let require = NativeTaskFixture.require
        let places: RulePlaces = rulesWordingPlaces()
        guard let folder = NativeRuleTarget.make(.folder, "/Volumes/Notes") else { throw NativeTaskFixture.Failure.assertion("A folder target exists") }
        let scopes: [(NativeRuleScope, String)] = [
            (.everywhere, "everywhere"), (.conversation(rulesWordingChat), "in Greenhouse notes"), (.project("p1"), "in the Garden project"),
            (.schedule("s1"), "for the schedule Morning check"), (.task("w1"), "for Seed order"), (.conversation(rulesWordingThread), "in Sprout's thread"),
        ]
        for (scope, place) in scopes {
            let record = NativeRuleRecord(scope: scope, action: .fileEdits, target: folder, effect: .handOff, statement: "Folder")
            let why = NativeRuleWhy(kind: .rule, action: .fileEdits, handsOff: true, rule: .init(record))
            let shown: String = RefusalCopy.plain(why, places: places, name: "Sprout")
            try require(shown == "Your rule \"Not allowed: file edits in Notes\" applies \(place).", "A Not allowed rule reads with its place: \(shown)")
        }
        guard let prefix = NativeRuleTarget.make(.commandPrefix, "make pdf") else { throw NativeTaskFixture.Failure.assertion("A prefix target exists") }
        let allow = NativeRuleRecord(scope: .everywhere, action: .commands, toolID: NativeCommandTools.toolID, target: prefix, effect: .allow, statement: "Prefix")
        let allowWhy = NativeRuleWhy(kind: .rule, action: .commands, handsOff: false, rule: .init(allow))
        try require(RefusalCopy.plain(allowWhy) == "Your rule: Always allow commands that start with make pdf everywhere.", "Other effects read as before")
    }

    static func rulesWordingLabels() throws {
        let require = NativeTaskFixture.require
        var commandsOff = NativeRules.defaults
        commandsOff.set(.handOff, for: .commands)
        let setting: NativeRuleWhy? = rulesWordingResolver(commandsOff).explain(for: .commands)
        try require(setting.map(RefusalCopy.label) == RefusalCopy.notAllowed, "A Not allowed setting: \(String(describing: setting))")

        let chat = NativeConversationRules(choices: [.fileEdits: .handOff])
        let tightened: NativeRuleWhy? = rulesWordingResolver(chat: chat).explain(for: .fileEdits)
        try require(tightened.map(RefusalCopy.label) == RefusalCopy.notAllowed, "A chat set to Not allowed: \(String(describing: tightened))")

        guard let folder = NativeRuleTarget.make(.folder, "/Volumes/Notes") else { throw NativeTaskFixture.Failure.assertion("A folder target exists") }
        let handRule = NativeRuleRecord(action: .fileEdits, target: folder, effect: .handOff, statement: "Folder")
        let handResolver: NativeRuleResolver = rulesWordingResolver(records: [handRule]).tool(NativeFolderTools.toolID, targets: [folder])
        let saved: NativeRuleWhy? = handResolver.explain(for: .fileEdits)
        try require(handResolver.decision(for: .fileEdits) == .handOff, "A saved Not allowed rule hands off")
        try require(saved?.kind == .rule && saved.map(RefusalCopy.label) == RefusalCopy.notAllowed, "A saved Not allowed rule: \(String(describing: saved))")

        let held: NativeRuleWhy? = rulesWordingResolver().explain(for: .payments)
        try require(held?.kind == .held && held.map(RefusalCopy.label) == RefusalCopy.notAllowed, "A held item: \(String(describing: held))")

        let neverRule = NativeRuleRecord(action: .fileEdits, target: folder, effect: .forbid, statement: "Folder")
        let neverResolver: NativeRuleResolver = rulesWordingResolver(records: [neverRule]).tool(NativeFolderTools.toolID, targets: [folder])
        let never: NativeRuleWhy? = neverResolver.explain(for: .fileEdits)
        try require(never.map(RefusalCopy.label) == RefusalCopy.notRun, "A saved never: \(String(describing: never))")

        let asked: NativeRuleWhy? = rulesWordingResolver().explain(for: .trash)
        try require(asked?.choice == .ask && asked.map(RefusalCopy.label) == RefusalCopy.leftToYou, "Ask first with nobody to ask: \(String(describing: asked))")

        let kinds: [NativeRuleWhy.Kind] = [.outside, .tool, .folder, .unnamed]
        let others: [NativeRuleWhy] = RefusalCopy.samples().filter { kinds.contains($0.kind) }
        for why in others {
            try require(RefusalCopy.label(why) == RefusalCopy.leftToYou, "\(why.kind.rawValue) keeps its label")
        }
    }

    static func rulesWordingStored() throws {
        let require = NativeTaskFixture.require
        let queue = try DatabaseQueue()
        try queue.write { db in
            try NativeRuleRecordStore.migrate(db)
            try NativeRuleRecordStore.migrateActions(db)
            try NativeRuleRecordStore.migrateCards(db)
            try NativeRuleRecordStore.migrateToolNames(db)
            try db.execute(sql: """
                INSERT INTO native_rule_records(id, scope_kind, scope_id, action, tool_id, target_kind, target_value, effect, statement, origin,
                    status, created_at, updated_at)
                VALUES('saved-hand', 'everywhere', NULL, 'file_edits', NULL, 'folder', '/Volumes/Notes', 'hand_off', 'Saved before', 'confirm_card',
                    'active', 1800000000, 1800000000)
                """)
        }
        let records: [NativeRuleRecord] = try NativeRuleRecordStore(database: queue).all()
        guard let record = records.first, records.count == 1 else { throw NativeTaskFixture.Failure.assertion("The saved row reads back") }
        try require(record.effect == .handOff && record.effect.rawValue == "hand_off", "A saved hand_off row is still a hand off")
        try require(RuleRows.sentence(record) == "Not allowed: file edits in Notes", "It reads with the new words: \(RuleRows.sentence(record))")
        guard let folder = NativeRuleTarget.make(.folder, "/Volumes/Notes") else { throw NativeTaskFixture.Failure.assertion("A folder target exists") }
        let resolver: NativeRuleResolver = rulesWordingResolver(records: records).tool(NativeFolderTools.toolID, targets: [folder])
        try require(resolver.decision(for: .fileEdits) == .handOff, "A saved hand_off row still stops the change")

        let settingsText = "{\"file_edits\":\"act\",\"commands\":\"hand_off\",\"trash\":\"act_if_preapproved\",\"defaults_revision\":\"2\"}"
        let settings: NativeRules = try JSONDecoder().decode(NativeRules.self, from: Data(settingsText.utf8))
        try require(settings.choice(for: .fileEdits).title == "Allowed", "Saved act reads Allowed")
        try require(settings.choice(for: .commands).title == "Not allowed", "Saved hand_off reads Not allowed")
        try require(settings.choice(for: .trash).title == "Ask first", "Saved act_if_preapproved reads Ask first")
        let global: NativeRuleResolver = rulesWordingResolver(settings)
        try require(global.decision(for: .fileEdits) == .act(.rule), "Saved act still acts")
        try require(global.decision(for: .commands) == .handOff, "Saved hand_off still hands off")
        try require(global.decision(for: .trash) == .ask, "Saved act_if_preapproved still asks")

        let chatText = "{\"choices\":{\"network_sends\":\"hand_off\",\"commands\":\"ask\"}}"
        let chat: NativeConversationRules = try JSONDecoder().decode(NativeConversationRules.self, from: Data(chatText.utf8))
        try require(chat.choices[.networkSends] == .handOff && chat.choices[.networkSends]?.title == "Not allowed", "A saved chat hand_off reads Not allowed")
        let inChat: NativeRuleResolver = rulesWordingResolver(chat: chat)
        try require(inChat.decision(for: .networkSends) == .handOff, "A saved chat hand_off still hands off")
        try require(inChat.decision(for: .commands) == .ask, "A saved chat ask still asks")
        let encoded: String = String(data: try JSONEncoder().encode(chat), encoding: .utf8) ?? ""
        try require(encoded.contains("\"hand_off\"") && !encoded.contains("Not allowed"), "Saving keeps the stored value: \(encoded)")
    }
}
