import Foundation

struct NativeCompanionProfileGate: Sendable {
    let typedHere: Bool
    let said: String
    let earlier: String?
    let authorizer: NativeRequestAuthorizer
}

final class NativeCompanionProfileAsks: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: Set<String> = []
    func keep(_ key: String) { lock.withLock { _ = asked.insert(key) } }
    func holds(_ key: String) -> Bool { lock.withLock { asked.contains(key) } }
}

enum NativeCompanionProfileTools {
    static let toolID = "companion.profile"
    static let name = "update_companion_profile"
    static let valueLimit = 2000
    static let retiredAction = "goal"

    static func retired(_ activity: NativeToolActivity) -> Bool {
        guard activity.name == name, let request = try? JSONSerialization.jsonObject(with: Data(activity.request.utf8)) as? [String: Any] else { return false }
        return request["action"] as? String == retiredAction
    }

    static func string(_ value: NativeJSONValue?) -> String? {
        if case .string(let text) = value { return text }
        return nil
    }

    static func shownChoice(_ value: String) -> NativeRuleChoice? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return NativeRuleChoice.allCases.first { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame } ?? NativeRuleChoice(rawValue: trimmed)
    }

    static func change(_ arguments: [String: NativeJSONValue]) throws -> (action: String, value: String, category: String?) {
        guard Set(arguments.keys).isSubset(of: ["action", "value", "category"]),
              let action = string(arguments["action"]),
              ["name", "rule", "note", "finish_setup"].contains(action),
              let value = string(arguments["value"]), value.count <= valueLimit,
              action == "finish_setup" || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NativeToolError.invalidArguments("Supply one supported profile change and a value of at most 2000 characters.")
        }
        if action == "name" && value.count > 80 { throw NativeToolError.invalidArguments("Use a name of at most 80 characters.") }
        if action == "rule" {
            guard let category = string(arguments["category"]), let actionClass = NativeActionClass(rawValue: category),
                  NativeActionClass.configurable.contains(actionClass), let choice = shownChoice(value) else {
                throw NativeToolError.invalidArguments("Choose a configurable rule and a supported choice.")
            }
            return (action, choice.rawValue, category)
        } else if arguments["category"] != nil {
            throw NativeToolError.invalidArguments("Only a rule change accepts a category.")
        }
        return (action, value.trimmingCharacters(in: .whitespacesAndNewlines), string(arguments["category"]))
    }

    static let guarded: Set<String> = ["rule"]
    static let notAsked = "Nothing was changed. The person's message didn't ask to change that, so don't say it changed. Carry on with what they asked."
    static let notFirstRound = "Nothing was changed. This only works straight from what the person typed, before anything else in the reply has come back. If they asked for it, tell them to say it again."
    static let modelSentences: [String] = [notAsked, notFirstRound]

    static func asks(_ change: (action: String, value: String, category: String?)) -> String? {
        switch change.action {
        case "rule":
            guard let category = change.category.flatMap(NativeActionClass.init(rawValue:)),
                  let choice = NativeRuleChoice(rawValue: change.value) else { return nil }
            return "Change a permission rule in this conversation: set " + CompanionTalkTools.quoted(category.title)
                + " to " + CompanionTalkTools.quoted(choice.title) + meaning(choice) + "."
        default:
            return nil
        }
    }

    static func meaning(_ choice: NativeRuleChoice) -> String {
        switch choice {
        case .act: return ", which means do it without asking"
        case .ask: return ""
        case .handOff: return ", which means never do it"
        }
    }

    static func cardPrompt(_ category: NativeActionClass, _ choice: NativeRuleChoice) -> String {
        "Set \(RefusalCopy.quoted(category.title)) to \(choice.title)?"
    }

    static func stopAskingPrompt(_ category: NativeActionClass) -> String {
        "Stop asking before \(RuleRows.doing(category)), everywhere?"
    }

    static func askFirstSaved(_ category: NativeActionClass) -> String {
        "Asking first before \(RuleRows.doing(category)) is already saved from the person's own message, as a rule that applies everywhere. Nothing more needed changing. Tell them so in a few words."
    }

    static func askFirstNotSaved(_ category: NativeActionClass, current: NativeRuleChoice) -> String {
        "Nothing was saved. \(category.title) is set to \(current.title) here. Asking first before \(RuleRows.doing(category)) is saved only from the person's own message, so tell them plainly that it isn't saved and that they need to say it themselves in a message."
    }

    static func stoppedAsking(_ category: NativeActionClass) -> String {
        "Rule updated. The saved rule to ask first before \(RuleRows.doing(category)) everywhere is removed, and \(category.title) is now set to \(NativeRuleChoice.act.title) in this conversation."
    }

    static func stoppedAskingSettingsDecide(_ category: NativeActionClass, setting: NativeRuleChoice) -> String {
        "The saved rule to ask first before \(RuleRows.doing(category)) everywhere is removed. Nothing else changed: \(category.title) is set to \(setting.title) in Settings, and that still decides. Tell the person so in a few words."
    }

    static let stopAskingFailed = "Nothing was changed. The saved rule to ask first couldn't be removed. Tell the person plainly."

    static func asksFirst(_ choice: NativeRuleChoice, current: NativeRuleChoice) -> Bool {
        choice == .ask && current.strictness <= choice.strictness
    }

    static func loosening(_ arguments: [String: NativeJSONValue], records: [NativeRuleRecord], at now: Date) -> NativeSpokenAskLoosening? {
        guard let change = try? change(arguments), change.action == "rule",
              let category = change.category.flatMap(NativeActionClass.init(rawValue:)),
              let choice = NativeRuleChoice(rawValue: change.value),
              case .confirmLoosening(let loosening) = NativeSpokenAsk.change(wanted: choice, action: category, records: records, at: now) else { return nil }
        return loosening
    }

    static func loosening(_ arguments: [String: NativeJSONValue], store: NativeRuleRecordStore?) -> NativeSpokenAskLoosening? {
        guard let store, let records = try? store.all() else { return nil }
        return loosening(arguments, records: records, at: store.now())
    }

    static func key(_ arguments: [String: NativeJSONValue]) -> String? {
        guard let change = try? change(arguments) else { return nil }
        return [change.action, change.category ?? "", change.value].joined(separator: "\u{0}")
    }

    static func prompt(_ request: NativeToolConfirmationRequest) -> String? {
        guard request.toolID == toolID,
              let data = request.request.data(using: .utf8),
              let arguments = try? NativeJSONValue.piRead(data).piObject,
              let change = try? change(arguments) else { return nil }
        if change.action == "rule", let category = change.category.flatMap(NativeActionClass.init(rawValue:)),
           let choice = NativeRuleChoice(rawValue: change.value) {
            return request.stopsAsking == category ? stopAskingPrompt(category) : cardPrompt(category, choice)
        }
        return nil
    }
}

extension ChatStore {
    func companionProfileTool(for turn: NativeConversationTurn, gate: NativeCompanionProfileGate? = nil) -> NativeToolDefinition? {
        guard isVeraThread(turn.conversationID), turn.mode == .chat, turn.companionEvent == nil else { return nil }
        let profile = dotProfile
        let rules = conversationRules(for: turn.conversationID)
        let global = nativeRules
        let generation = dotResetGeneration
        let asks = NativeCompanionProfileAsks()
        let ruleStore = nativeRuleRecordStore
        var definition = NativeToolDefinition(id: NativeCompanionProfileTools.toolID, name: NativeCompanionProfileTools.name,
            title: "Update companion profile",
            description: "Changes one thing about the companion in this conversation: its name, a rule for how it handles a kind of action here, a lasting preference, or whether first-time setup is finished. When to use: the person wants the companion renamed, wants a kind of action set to Allowed, Ask first or Not allowed, states a preference to keep, or answers or skips setup. When not to use: a question about the current name or rules, which you answer directly; any other change, which this cannot make; a rule the person's own message did not ask to change, which is refused. Effects: saves that one change; the app asks the person first before making a rule less strict. Inputs by action: name sets the name, up to 80 characters; rule needs category and a value of Allowed, Ask first or Not allowed, and cannot be less strict than the defaults in Settings; note saves value as a memory suggestion for the person to review and needs memory turned on; finish_setup takes an empty value. Returns result, a short sentence; confirm the change in one line. If it says something changed meanwhile, read the current rules and propose the change once more; otherwise tell the person plainly why it could not be done.",
            parameters: .object(["type": .string("object"), "properties": .object([
                "action": .object(["type": .string("string"), "minLength": .number(1),
                                   "enum": .array(["name", "rule", "note", "finish_setup"].map { NativeJSONValue.string($0) }),
                                   "description": .string("Which change to make.")]),
                "value": .object(["type": .string("string"), "minLength": .number(0),
                                  "description": .string("The new value: the name, the rule choice (Allowed, Ask first or Not allowed), or the preference text. Up to 2000 characters; empty only for finish_setup.")]),
                "category": .object(["type": .string("string"), "minLength": .number(1),
                                     "enum": .array(NativeActionClass.configurable.map { NativeJSONValue.string($0.rawValue) }),
                                     "description": .string("For rule only: the kind of action the rule covers. Omit for every other action.")]),
            ]), "required": .array([.string("action"), .string("value")]), "additionalProperties": .bool(false)]), confirmation: .none,
            confirmationFor: { arguments in
                guard let change = try? NativeCompanionProfileTools.change(arguments) else { return true }
                if change.action == "rule", let category = change.category.flatMap(NativeActionClass.init(rawValue:)),
                   let choice = NativeRuleChoice(rawValue: change.value) {
                    if NativeCompanionProfileTools.loosening(arguments, store: ruleStore) != nil { return true }
                    return choice.strictness < (rules.choices[category] ?? global.choice(for: category)).strictness
                }
                return false
            }, isAvailable: { true }, execute: { [weak self] arguments in
                if let change = try? NativeCompanionProfileTools.change(arguments), NativeCompanionProfileTools.guarded.contains(change.action) {
                    guard let key = NativeCompanionProfileTools.key(arguments), asks.holds(key) else {
                        throw NativeToolError.failed(NativeCompanionProfileTools.notAsked)
                    }
                }
                return try await MainActor.run {
                    guard let self, self.turnOwned(turn), self.dotResetGeneration == generation,
                          self.dotProfile == profile, self.conversationRules(for: turn.conversationID) == rules,
                          self.nativeRules == global else {
                        throw NativeToolError.failed("Something changed meanwhile. Read the current rules and propose the change again.")
                    }
                    return try self.applyCompanionProfile(arguments, turn: turn)
                }
            })
        definition.admission = { [weak self] arguments, round in
            guard let change = try? NativeCompanionProfileTools.change(arguments),
                  NativeCompanionProfileTools.guarded.contains(change.action) else { return }
            guard let key = NativeCompanionProfileTools.key(arguments),
                  let action = NativeCompanionProfileTools.asks(change) else {
                throw NativeToolError.failed(NativeCompanionProfileTools.notAsked)
            }
            guard let gate, gate.typedHere else { throw NativeToolError.failed(CompanionTalkCopy.notTyped) }
            guard round == 1 else { throw NativeToolError.failed(NativeCompanionProfileTools.notFirstRound) }
            guard let self else { throw NativeToolError.failed(CompanionTalkCopy.notCurrent) }
            guard await MainActor.run(body: { self.turnOwned(turn) }) else { throw NativeToolError.failed(CompanionTalkCopy.notCurrent) }
            guard await CompanionTalkTools.checkable(gate.said, action: action, earlier: gate.earlier, authorizer: gate.authorizer) else {
                throw NativeToolError.failed(CompanionTalkCopy.tooLong)
            }
            let cleared = try await gate.authorizer.confirms(said: gate.said, action: action, earlier: gate.earlier)
            try Task.checkCancellation()
            guard cleared else { throw NativeToolError.failed(NativeCompanionProfileTools.notAsked) }
            guard await MainActor.run(body: { self.turnOwned(turn) }) else { throw NativeToolError.failed(CompanionTalkCopy.notCurrent) }
            asks.keep(key)
        }
        definition.argumentValidator = {
            let change = try NativeCompanionProfileTools.change($0)
            if change.action == "rule", let category = change.category.flatMap(NativeActionClass.init(rawValue:)),
               let choice = NativeRuleChoice(rawValue: change.value), choice.strictness < global.choice(for: category).strictness,
               NativeCompanionProfileTools.loosening($0, store: ruleStore) == nil {
                throw NativeToolError.invalidArguments("The rule cannot exceed the defaults in Settings.")
            }
        }
        return definition
    }

    func spokenLoosening(_ activity: NativeToolActivity) -> NativeSpokenAskLoosening? {
        guard activity.toolID == NativeCompanionProfileTools.toolID, activity.name == NativeCompanionProfileTools.name,
              let data = activity.request.data(using: .utf8), let arguments = try? NativeJSONValue.piRead(data).piObject,
              let ruleStore = nativeRuleRecordStore else { return nil }
        return NativeCompanionProfileTools.loosening(arguments, store: ruleStore)
    }

    func applyCompanionProfile(_ arguments: [String: NativeJSONValue], turn: NativeConversationTurn) throws -> NativeJSONValue {
        let change = try NativeCompanionProfileTools.change(arguments)
        guard let profileStore = nativeDotProfileStore else { throw NativeToolError.failed("The profile couldn't be saved.") }
        var profile = dotProfile
        switch change.action {
        case "name":
            guard let companionNameWriter else { throw NativeToolError.failed("The name couldn't be saved.") }
            NativeToolCallContext.effectStarts()
            try companionNameWriter(change.value)
            let effective = companionNameResolver.map { $0() } ?? change.value
            adoptAssistantName(effective)
            settleCompanionChange(nil, turn: turn)
            guard CompanionSubject(effective).name == CompanionSubject(change.value).name else {
                return .object(["result": .string("The name was saved, but a setting outside Tandem fixes the name, so it stays \(CompanionSubject(effective).inline). Tell the user that plainly.")])
            }
            return .object(["result": .string("Name updated.")])
        case "finish_setup":
            profile.setupCompleted = true
            profile.needsIntroduction = false
        case "rule":
            let ruleStore = nativeRuleRecordStore
            let records = (try? ruleStore?.all()) ?? []
            let now = ruleStore?.now() ?? Date()
            let loosened = NativeCompanionProfileTools.loosening(arguments, records: records, at: now)
            guard let category = change.category.flatMap(NativeActionClass.init(rawValue:)),
                  let choice = NativeRuleChoice(rawValue: change.value),
                  loosened != nil || choice.strictness >= nativeRules.choice(for: category).strictness,
                  let index = conversations.firstIndex(where: { $0.id == turn.conversationID }), let repository else {
                throw NativeToolError.failed("That change exceeds the defaults in Settings. Change those defaults yourself first.")
            }
            let current = conversations[index].rules.choices[category] ?? nativeRules.choice(for: category)
            if NativeCompanionProfileTools.asksFirst(choice, current: current) {
                if case .tighten = NativeSpokenAsk.change(wanted: choice, action: category, records: records, at: now) {
                    return .object(["result": .string(NativeCompanionProfileTools.askFirstNotSaved(category, current: current)), "changed": .bool(false)])
                }
                settleCompanionChange(nil, turn: turn)
                return .object(["result": .string(NativeCompanionProfileTools.askFirstSaved(category))])
            }
            var conversation = conversations[index]
            conversation.rules.choices[category] = choice
            NativeToolCallContext.effectStarts()
            if let loosened {
                guard let ruleStore, (try? NativeSpokenAsk.settle(loosened, confirmed: true, store: ruleStore)) != nil else {
                    throw NativeToolError.failed(NativeCompanionProfileTools.stopAskingFailed)
                }
                reloadRuleRecords()
                announceRuleChange()
                let setting = nativeRules.choice(for: category)
                guard choice.strictness >= setting.strictness else {
                    settleCompanionChange(nil, turn: turn)
                    return .object(["result": .string(NativeCompanionProfileTools.stoppedAskingSettingsDecide(category, setting: setting))])
                }
            }
            try repository.saveConversation(conversation)
            conversations[index] = conversation
            syncRuleSource()
            settleCompanionChange(nil, turn: turn)
            return .object(["result": .string(loosened == nil ? "Rule updated." : NativeCompanionProfileTools.stoppedAsking(category))])
        case "note":
            guard nativeMemorySettings.enabled, let memoryRepository = repository as? any NativeMemoryRepository else {
                throw NativeToolError.failed("Memory is off. Turn it on before saving a preference.")
            }
            let proposal = NativeMemoryProposal(id: UUID().uuidString, kind: .create,
                title: String(change.value.prefix(80)), summary: change.value, details: [change.value],
                group: .profile, category: .preference, bank: "personal", durability: .durable,
                expiry: nil, targetIDs: [], sourceConversationID: turn.conversationID,
                sourceMessageID: turn.userMessageID.uuidString, createdAt: Date(), status: .pending)
            NativeToolCallContext.effectStarts()
            try memoryRepository.saveProposal(proposal)
            reloadNativeMemory()
            settleCompanionChange(nil, turn: turn)
            return .object(["result": .string("Preference saved as a memory suggestion for review.")])
        default: throw NativeToolError.invalidArguments("Unsupported profile change.")
        }
        profile.updatedAt = Date()
        NativeToolCallContext.effectStarts()
        try profileStore.save(profile)
        dotProfile = profile
        settleCompanionChange(nil, turn: turn)
        return .object(["result": .string("Profile updated.")])
    }
}
