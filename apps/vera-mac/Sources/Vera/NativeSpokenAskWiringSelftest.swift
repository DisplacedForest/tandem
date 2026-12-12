import Foundation

@MainActor
enum NativeSpokenAskWiringSelftest {
    typealias Require = NativeSpokenAskSelftest.Require

    static let start = NativeSpokenAskSelftest.start
    static let mailTool = NativeSpokenAskSelftest.mailTool
    static let notesTool = NativeSpokenAskSelftest.notesTool
    static let commandTool = NativeCommandTools.toolID

    static func run() throws {
        let counter = NativeRuleRecordsCounter()
        let require: Require = { condition, name in
            try NativeTaskFixture.require(condition, name)
            counter.bump()
        }
        try unchanged(require)
        try unchangedInstruction(require)
        try spokenCommands(require)
        try card(require)
        print("NATIVE SPOKEN ASK WIRING SELFTEST OK (\(counter.value) checks)")
    }

    static func fail(_ message: String) -> NativeTaskFixture.Failure { NativeSpokenAskSelftest.fail(message) }

    static func resolver(_ records: [NativeRuleRecord], global: NativeRules = .defaults) -> NativeRuleResolver {
        NativeSpokenAskSelftest.resolver(records, global: global)
    }

    static func spoken(_ action: NativeActionClass) -> NativeRuleRecord { NativeSpokenAskSelftest.spoken(action) }

    static func target(_ kind: NativeRuleTargetKind, _ value: String) throws -> NativeRuleTarget {
        try NativeSpokenAskSelftest.target(kind, value)
    }

    static func prefixAllow() throws -> NativeRuleRecord {
        NativeSpokenAskSelftest.allow("allow-make", action: .commands, tool: commandTool, target: try target(.commandPrefix, "make pdf"))
    }

    static func notAllowed() -> NativeRules {
        var rules = NativeRules.defaults
        rules.set(.handOff, for: .commands)
        return rules
    }

    static func unchanged(_ require: Require) throws {
        let ana = try target(.recipient, "ana@greenhouse.test")
        let bo = try target(.recipient, "bo@greenhouse.test")
        let forbid = NativeRuleRecord(id: "forbid-bo", action: .networkSends, target: bo, effect: .forbid, statement: "Never send to bo",
                                      origin: .confirmCard, createdAt: start)
        let others = [try prefixAllow(), NativeSpokenAskSelftest.allow("allow-tool", action: .networkSends, tool: mailTool), forbid]
        let elsewhere = others + [spoken(.reminders)]
        let tools: [(String, [NativeRuleTarget])] = [(commandTool, []), (mailTool, [ana]), (mailTool, [bo]), (mailTool, []), (notesTool, [])]
        let actions: [NativeActionClass] = [.commands, .networkSends, .fileEdits, .trash, .otherChanges]
        var granted = 0
        var asking = 0
        var refusing = 0
        var index = 0
        for global in [NativeRules.defaults, notAllowed()] {
            for (tool, targets) in tools {
                let with = resolver(elsewhere, global: global).tool(tool, targets: targets)
                let without = resolver(others, global: global).tool(tool, targets: targets)
                for action in actions {
                    index += 1
                    let query = with.query(for: action)
                    let expected = with.resolve(query, honoringLimitedUse: false)
                    let why = with.why(query, decision: expected.decision, resolution: expected.resolution, honoringLimitedUse: false)
                    let decided = with.decide(for: action)
                    let plain = without.decide(for: action)
                    try require(decided.decision == expected.decision && decided.authorizedBy == expected.authorizedBy
                                && plain.decision == expected.decision && plain.authorizedBy == expected.authorizedBy,
                                "With no spoken rule for the kind the decision is unchanged (\(action.rawValue), case \(index))")
                    let judged = with.judge(action, honoringLimitedUse: false)
                    try require(judged.decision == expected.decision && judged.authorizedBy == expected.authorizedBy && judged.why == why,
                                "With no spoken rule for the kind the judgement is unchanged (\(action.rawValue), case \(index))")
                    try require(with.explain(for: action) == why && without.explain(for: action) == why,
                                "With no spoken rule for the kind the reason is unchanged (\(action.rawValue), case \(index))")
                    switch expected.decision {
                    case .act: granted += 1
                    case .ask: asking += 1
                    case .handOff: refusing += 1
                    }
                }
                for command in ["make pdf", "git status"] {
                    index += 1
                    let query = with.query(for: .commands, command: command)
                    let expected = with.resolve(query, honoringLimitedUse: false)
                    let why = with.why(query, decision: expected.decision, resolution: expected.resolution, honoringLimitedUse: false)
                    let decided = with.decide(forCommand: command)
                    let plain = without.decide(forCommand: command)
                    try require(decided.decision == expected.decision && decided.authorizedBy == expected.authorizedBy
                                && plain.decision == expected.decision && plain.authorizedBy == expected.authorizedBy,
                                "With no spoken rule for commands the command decision is unchanged (case \(index))")
                    let judged = with.judge(.commands, command: command, honoringLimitedUse: false)
                    try require(judged.decision == expected.decision && judged.authorizedBy == expected.authorizedBy && judged.why == why
                                && with.explain(forCommand: command) == why && without.explain(forCommand: command) == why,
                                "With no spoken rule for commands the command reason is unchanged (case \(index))")
                }
            }
        }
        try require(granted >= 1 && asking >= 1 && refusing >= 1, "The unchanged matrix covers acting, asking and refusing")
    }

    static func unchangedInstruction(_ require: Require) throws {
        let ana = try target(.recipient, "ana@greenhouse.test")
        func send(_ records: [NativeRuleRecord]) -> NativeRuleResolver {
            var made = resolver(records).tool(mailTool, targets: [ana])
            made.asked = NativeInstructionClaim()
            made.typed = NativeTypedWords(typed: "Send the notes to ana@greenhouse.test")
            return made
        }
        let with = send([spoken(.reminders)])
        let without = send([])
        let signature = with.instructed(with.query(for: .networkSends), honoringLimitedUse: false)
        try require(signature != nil && signature == without.instructed(without.query(for: .networkSends), honoringLimitedUse: false),
                    "With no spoken rule for the kind a direct request is still eligible")
        try require(with.decide(for: .networkSends).decision == .act(.instruction) && without.decide(for: .networkSends).decision == .act(.instruction),
                    "With no spoken rule for the kind a direct request still acts")
        func run(_ records: [NativeRuleRecord]) -> NativeRuleResolver {
            var made = resolver(records).tool(commandTool, targets: [])
            made.asked = NativeInstructionClaim()
            made.typed = NativeTypedWords(typed: "Run `make pdf`")
            return made
        }
        let typed = run([spoken(.reminders)])
        let bare = run([])
        let command = typed.instructed(typed.query(for: .commands, command: "make pdf"), honoringLimitedUse: false)
        try require(command != nil && command == bare.instructed(bare.query(for: .commands, command: "make pdf"), honoringLimitedUse: false),
                    "With no spoken rule for commands a typed command is still eligible")
    }

    static func spokenCommands(_ require: Require) throws {
        let allow = try prefixAllow()
        let before = resolver([allow]).tool(commandTool, targets: [])
        guard case .act = before.decide(forCommand: "make pdf").decision else { throw fail("Without the spoken rule the earlier allow runs the command") }
        let under = resolver([allow, spoken(.commands)]).tool(commandTool, targets: [])
        let decided = under.decide(forCommand: "make pdf")
        try require(decided.decision == .ask && decided.authorizedBy.isEmpty, "A spoken rule asks over the earlier allow for that command")
        try require(under.decision(forCommand: "make pdf") == .ask && under.decide(for: .commands).decision == .ask, "Every command asks under a spoken rule")
        let judged = under.judge(.commands, command: "make pdf", honoringLimitedUse: false)
        try require(judged.decision == .ask && judged.authorizedBy.isEmpty, "The judgement asks under a spoken rule")
        try require(under.explain(forCommand: "make pdf") == under.why(under.query(for: .commands, command: "make pdf"), decision: .ask,
                                                                       resolution: under.decideUnderSpokenAsk(under.query(for: .commands, command: "make pdf"),
                                                                                                              honoringLimitedUse: false).resolution,
                                                                       honoringLimitedUse: false),
                    "The reason follows the spoken rule")

        func told(_ records: [NativeRuleRecord]) -> NativeRuleResolver {
            var made = resolver(records).tool(commandTool, targets: [])
            made.asked = NativeInstructionClaim()
            made.typed = NativeTypedWords(typed: "Run `make pdf`")
            return made
        }
        let open = told([allow])
        try require(open.instructed(open.query(for: .commands, command: "make pdf"), honoringLimitedUse: false) != nil,
                    "Without the spoken rule the typed command is eligible")
        let held = told([allow, spoken(.commands)])
        try require(held.instructed(held.query(for: .commands, command: "make pdf"), honoringLimitedUse: false) == nil,
                    "A direct request is not eligible while a spoken rule stands")
        try require(held.decide(forCommand: "make pdf").decision == .ask, "A direct request still asks while a spoken rule stands")

        let push = NativeRuleRecord(id: "forbid-push", action: .commands, toolID: commandTool, target: try target(.commandPrefix, "git push"),
                                    effect: .forbid, statement: "Never run git push", origin: .confirmCard, createdAt: start)
        let refusedBefore = resolver([push]).tool(commandTool, targets: []).decide(forCommand: "git push")
        guard refusedBefore.decision == .handOff else { throw fail("Without the spoken rule the saved refusal refuses") }
        let refused = resolver([allow, push, spoken(.commands)]).tool(commandTool, targets: []).decide(forCommand: "git push")
        try require(refused.decision == .handOff && refused.authorizedBy.isEmpty, "A saved refusal still refuses under a spoken rule")

        let settingsOff = resolver([allow, spoken(.commands)], global: notAllowed()).tool(commandTool, targets: [])
        try require(settingsOff.decide(forCommand: "make pdf").decision == .handOff && settingsOff.decide(for: .commands).decision == .handOff,
                    "Not allowed in Settings stays not allowed under a spoken rule")
    }

    static func card(_ require: Require) throws {
        let allow = try prefixAllow()
        var definition = NativeToolDefinition(id: commandTool, name: "run_fixture_command", title: "Run a command", description: "",
                                              parameters: .object(["type": .string("object")]), confirmation: .required, effect: .write,
                                              action: .commands, isAvailable: { true }, execute: { _ in .null })
        definition.governed = true
        let activity = NativeToolActivity(id: "a1", toolID: definition.id, name: definition.name, title: definition.title, round: 1,
                                          request: "{\"command\":\"make pdf\"}", result: nil, state: .pending, confirmationRequired: true)
        guard let bare = ChatStore.cardSubject(for: activity, definitions: [definition]),
              let plain = ChatStore.cardSubject(for: activity, definitions: [definition], spoken: resolver([allow])),
              let other = ChatStore.cardSubject(for: activity, definitions: [definition], spoken: resolver([allow, spoken(.networkSends)])),
              let held = ChatStore.cardSubject(for: activity, definitions: [definition], spoken: resolver([allow, spoken(.commands)])) else {
            throw fail("The card subject can be made")
        }
        try require(plain == bare && other == bare && !bare.spokenAsk, "With no spoken rule for the kind the card subject is unchanged")
        try require(held.spokenAsk && held.alwaysAsks, "The card subject is marked while a spoken rule stands for its kind")
        let chat = NativeCardPlace.chat(conversationID: "c1")
        let task = NativeCardPlace.task(taskID: "t1", conversationID: "c1", scheduleID: "s1")
        for place in [chat, task] {
            let offered = NativeCardChoices.offered(held, place: place)
            try require(offered == NativeSpokenAskCard.choices(), "The marked card offers only the spoken choices")
            try require(offered.map(\.kind) == [.decline, .allowOnce], "The marked card offers decline and allow once")
            try require(offered.map(\.title) == ["Decline", "Allow"], "The marked card reads Decline and Allow")
            try require(offered.map { NativeCardChoices.wire($0, subject: held) }
                        == [NativeCardChoiceKind.decline.rawValue, NativeCardChoiceKind.allowOnce.rawValue],
                        "The marked card answers on the existing wires")
        }
        try require(NativeCardChoices.offered(bare, place: chat).contains { $0.kind == .allowOnce && $0.title == "Allow once" },
                    "Other cards keep their allow once title")
        try require(!NativeCardChoices.records(.allowAlways, subject: bare, place: chat, originMessageID: "m-card").isEmpty,
                    "Without a spoken rule always allow saves a rule")
        try require(NativeCardChoices.earlierWires(held).isEmpty, "The marked card honors no earlier choices")
        let wires = NativeCardChoiceKind.allCases.map(\.rawValue) + [NativeCardChoices.commandNever, NativeCardChoices.serviceAlways]
        for place in [chat, task] {
            for wire in wires {
                guard let kind = NativeCardChoices.kind(wire: wire) else { throw fail("Every wire names a choice (\(wire))") }
                try require(NativeCardChoices.records(kind, subject: held, place: place, originMessageID: "m-card", free: []).isEmpty
                            && NativeCardChoices.records(kind, subject: held, place: place, originMessageID: "m-card").isEmpty,
                            "The marked card saves nothing (\(wire))")
            }
        }
        try require(NativeCardChoices.signature(plain) == NativeCardChoices.signature(bare), "Without a spoken rule the card signature is unchanged")
        try require(NativeCardChoices.signature(held) != NativeCardChoices.signature(bare), "A spoken rule changes the card signature")
        var flagged = bare
        flagged.spokenAsk = true
        try require(NativeCardChoices.signature(flagged) != NativeCardChoices.signature(bare), "The mark alone changes the card signature")
    }
}
