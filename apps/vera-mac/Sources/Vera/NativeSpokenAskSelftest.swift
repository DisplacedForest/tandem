import Foundation
import GRDB

@MainActor
enum NativeSpokenAskSelftest {
    static let start = Date(timeIntervalSince1970: 1_800_000_000)
    static let yes = "{\"decision\": \"authorized\"}"
    static let no = "{\"decision\": \"not_authorized\"}"
    static let folder = "/srv/garden"
    static let mailTool = "mail.send"
    static let notesTool = "notes.save"

    typealias Require = (Bool, String) throws -> Void

    static func run() async throws {
        let counter = NativeRuleRecordsCounter()
        let require: Require = { condition, name in
            try NativeTaskFixture.require(condition, name)
            counter.bump()
        }
        try saving(require)
        try standingRules(require)
        try savedRows(require)
        try askOverEarlierAllows(require)
        try handOffsAndUnchanged(require)
        try approvedQuestion(require)
        try card(require)
        try await typedYes(require)
        try holds(require)
        try loosening(require)
        print("NATIVE SPOKEN ASK SELFTEST OK (\(counter.value) checks)")
    }

    static func fail(_ message: String) -> NativeTaskFixture.Failure { NativeTaskFixture.Failure.assertion(message) }

    static func ruleStore() throws -> (NativeRuleRecordStore, LocalChatRepository) {
        let repository = try LocalChatRepository(inMemory: true)
        let clock = NativeEffectTestClock(start)
        return (NativeRuleRecordStore(database: repository.database, now: { clock.now }), repository)
    }

    static func resolver(_ records: [NativeRuleRecord], global: NativeRules = .defaults) -> NativeRuleResolver {
        NativeRuleResolver(global: global, conversation: NativeConversationRules(), requestText: "", records: records,
                           context: NativeRuleContext(conversationID: "c1"), now: start)
    }

    static func spoken(_ action: NativeActionClass, message: String = "m-spoken") -> NativeRuleRecord {
        var record = NativeSpokenAsk.record(action, conversationID: "c1", messageID: message, quote: "Ask me first", now: start)
        record.id = "spoken-" + action.rawValue
        return record
    }

    static func allow(_ id: String, action: NativeActionClass, tool: String? = nil, target: NativeRuleTarget? = nil, uses: Int? = nil) -> NativeRuleRecord {
        NativeRuleRecord(id: id, action: action, toolID: tool, target: target, effect: .allow, statement: "Allowed earlier",
                         origin: .confirmCard, originConversationID: "c1", remainingUses: uses, createdAt: start)
    }

    static func target(_ kind: NativeRuleTargetKind, _ value: String) throws -> NativeRuleTarget {
        guard let made = NativeRuleTarget.make(kind, value) else { throw fail("The target can be made") }
        return made
    }

    static func saving(_ require: Require) throws {
        let (store, _) = try ruleStore()
        let saved = try NativeSpokenAsk.save([.commands, .networkSends], conversationID: "c1", messageID: "m1", quote: "Ask me before commands or sending", store: store)
        let all = try store.all()
        try require(saved.count == 2 && all.count == 2, "One message names two kinds and saves two rules")
        try require(all.allSatisfy { $0.scope == .everywhere && $0.origin == .chat && $0.originMessageID == "m1" && $0.effect == .ask },
                "Each saved rule applies everywhere, came from the chat and keeps its message")
        try require(all.allSatisfy(NativeSpokenAsk.isSpoken), "Each saved rule reads as said in conversation")
        try require(Set(all.compactMap(\.action)) == [.commands, .networkSends], "The saved rules are for the two named kinds")
        try require(Set(all.compactMap(\.originToolCallID)) == [NativeSpokenAsk.discriminator(.commands), NativeSpokenAsk.discriminator(.networkSends)],
                "Each kind keeps its own marker so one message can hold several")
        _ = try NativeSpokenAsk.save([.commands, .networkSends, .commands], conversationID: "c1", messageID: "m1", quote: "Ask me before commands or sending", store: store)
        try require(try store.all().count == 2, "Saving the same message again adds nothing")
        try require(try store.all().allSatisfy { $0.action != .trash }, "A kind the message did not name gets no rule")
    }

    static func standingRules(_ require: Require) throws {
        let (store, _) = try ruleStore()
        let kept = try NativeSpokenAsk.save([.commands], conversationID: "c1", messageID: "m-kept", quote: nil, store: store)
        let revoked = try NativeSpokenAsk.save([.trash], conversationID: "c1", messageID: "m-revoked", quote: nil, store: store)
        let disabled = try NativeSpokenAsk.save([.networkSends], conversationID: "c1", messageID: "m-disabled", quote: nil, store: store)
        guard let keptRule = kept.first, let revokedRule = revoked.first, let disabledRule = disabled.first else { throw fail("Three rules were saved") }
        try store.revoke(id: revokedRule.id)
        try store.disable(id: disabledRule.id)
        try store.add(NativeRuleRecord(action: .otherChanges, effect: .ask, statement: "Ask from a card", origin: .confirmCard,
                                       originConversationID: "c1", originMessageID: "m-card", originToolCallID: NativeSpokenAsk.discriminator(.otherChanges)))
        try store.add(NativeRuleRecord(action: .reminders, effect: .ask, statement: "Ask from settings", origin: .settings))
        try store.add(NativeRuleRecord(action: .serviceChanges, effect: .ask, statement: "Ask carried over", origin: .migration))
        try store.add(NativeRuleRecord(action: .fileEdits, effect: .ask, statement: "Ask from chat without a message", origin: .chat))
        let all = try store.all()
        try require(all.count == 7, "Every record was stored")
        let standing = NativeSpokenAsk.standing(all, at: start)
        try require(standing.map(\.id) == [keptRule.id], "Only the active rule said in conversation stands")
        try require(NativeSpokenAsk.standing(for: .commands, in: all, context: NativeRuleContext(conversationID: "elsewhere"), at: start)?.id == keptRule.id,
                "A rule said in one chat applies in another")
        try require(NativeSpokenAsk.standing(for: .otherChanges, in: all, context: nil, at: start) == nil, "A card rule is not one said in conversation")
        try require(NativeSpokenAsk.standing(for: .trash, in: all, context: nil, at: start) == nil, "A removed rule no longer stands")
        try require(NativeSpokenAsk.standing(for: .networkSends, in: all, context: nil, at: start) == nil, "A switched off rule no longer stands")
    }

    static func savedRows(_ require: Require) throws {
        let (store, _) = try ruleStore()
        let saved = try NativeSpokenAsk.save([.networkSends], conversationID: "c1", messageID: "m-rows", quote: nil, store: store)
        guard let rule = saved.first else { throw fail("The rule was saved") }
        let rows = RuleRows.rows(records: try store.all(), chatRules: [], places: RulePlaces(), now: start)
        try require(rows.count == 1, "A rule said in conversation shows as one saved row")
        try require(rows.first?.source == .saved(rule.id), "The row points at the saved rule")
        try require(rows.first?.place == RuleRows.place(.everywhere, places: RulePlaces()), "The row is placed everywhere")
        try require(rows.first?.sentence.isEmpty == false, "The row reads as a sentence")
        try require(rows.first?.off == false && rows.first?.widens == false, "The row is on and has nowhere wider to go")
        try store.revoke(id: rule.id)
        try require(RuleRows.rows(records: try store.all(), chatRules: [], places: RulePlaces(), now: start).isEmpty, "Removing the rule removes its row")
    }

    static func askOverEarlierAllows(_ require: Require) throws {
        let prefix = try target(.commandPrefix, "git status")
        let place = try target(.folder, folder)
        let note = try target(.folder, folder + "/beds.md")
        let ana = try target(.recipient, "ana@greenhouse.test")
        let prefixAllow = allow("allow-prefix", action: .commands, tool: NativeCommandTools.toolID, target: prefix)
        let folderAllow = allow("allow-folder", action: .fileEdits, target: place)
        let toolAllow = allow("allow-tool", action: .networkSends, tool: mailTool)
        let limitedAllow = allow("allow-limited", action: .otherChanges, tool: notesTool, uses: 2)
        let recipientAllow = allow("allow-recipient", action: .networkSends, tool: mailTool, target: ana)
        let earlier = [prefixAllow, folderAllow, toolAllow, limitedAllow, recipientAllow]
        let cases: [(String, NativeRuleQuery, NativeActionClass, Bool)] = [
            ("command prefix", NativeRuleQuery(action: .commands, toolID: NativeCommandTools.toolID, targets: [try target(.commandPrefix, "git status")]), .commands, false),
            ("folder", NativeRuleQuery(action: .fileEdits, toolID: NativeFolderTools.toolID, targets: [note]), .fileEdits, false),
            ("whole tool", NativeRuleQuery(action: .networkSends, toolID: mailTool), .networkSends, false),
            ("limited use", NativeRuleQuery(action: .otherChanges, toolID: notesTool), .otherChanges, true),
            ("recipient", NativeRuleQuery(action: .networkSends, toolID: mailTool, targets: [ana]), .networkSends, false),
        ]
        for (name, query, action, limited) in cases {
            let before = resolver(earlier).resolve(query, honoringLimitedUse: limited)
            guard case .act = before.decision else { throw fail("Without the spoken rule the \(name) allow acts") }
            try require(!before.authorizedBy.isEmpty, "Without the spoken rule the \(name) allow authorizes the action")
            let outcome = resolver(earlier + [spoken(action)]).decideUnderSpokenAsk(query, honoringLimitedUse: limited)
            try require(outcome.decision == .ask, "A spoken rule asks over the earlier \(name) allow")
            try require(outcome.authorizedBy.isEmpty, "Nothing earlier authorizes the action under a spoken rule (\(name))")
            try require(outcome.rule?.id == spoken(action).id, "The outcome names the spoken rule (\(name))")
        }
        var asked = resolver([])
        asked.asked = NativeInstructionClaim()
        asked.typed = NativeTypedWords(typed: "Send the notes to ana@greenhouse.test")
        let direct = NativeRuleQuery(action: .networkSends, toolID: mailTool, targets: [ana])
        try require(asked.resolve(direct, honoringLimitedUse: false).decision == .act(.instruction), "Asking directly acts when no spoken rule stands")
        asked.records = [spoken(.networkSends)]
        let held = asked.decideUnderSpokenAsk(direct, honoringLimitedUse: false)
        try require(held.decision == .ask && held.authorizedBy.isEmpty, "Asking directly still asks while a spoken rule stands")
        asked.records = [spoken(.networkSends), recipientAllow]
        try require(asked.decideUnderSpokenAsk(direct, honoringLimitedUse: false).decision == .ask,
                "Asking directly with an earlier recipient allow still asks while a spoken rule stands")
        var command = resolver([prefixAllow, spoken(.commands)])
        command.asked = NativeInstructionClaim()
        command.typed = NativeTypedWords(typed: "Run git status in the garden folder")
        let typedCommand = command.tool(NativeCommandTools.toolID, targets: []).query(for: .commands, command: "git status")
        try require(command.decideUnderSpokenAsk(typedCommand, honoringLimitedUse: false).decision == .ask,
                "Typed words naming the command still ask while a spoken rule stands")
    }

    static func handOffsAndUnchanged(_ require: Require) throws {
        let prefix = try target(.commandPrefix, "git status")
        let bo = try target(.recipient, "bo@greenhouse.test")
        let ana = try target(.recipient, "ana@greenhouse.test")
        let prefixAllow = allow("allow-prefix", action: .commands, tool: NativeCommandTools.toolID, target: prefix)
        let commandQuery = NativeRuleQuery(action: .commands, toolID: NativeCommandTools.toolID, targets: [prefix])
        var notAllowed = NativeRules.defaults
        notAllowed.set(.handOff, for: .commands)
        let settingsOff = resolver([prefixAllow, spoken(.commands)], global: notAllowed).decideUnderSpokenAsk(commandQuery, honoringLimitedUse: false)
        try require(settingsOff.decision == .handOff && settingsOff.authorizedBy.isEmpty, "Not allowed in Settings stays a hand-off under a spoken rule")
        let forbid = NativeRuleRecord(id: "forbid-bo", action: .networkSends, target: bo, effect: .forbid, statement: "Never send to bo",
                                      origin: .confirmCard, createdAt: start)
        let forbidden = resolver([forbid, spoken(.networkSends)])
            .decideUnderSpokenAsk(NativeRuleQuery(action: .networkSends, toolID: mailTool, targets: [bo]), honoringLimitedUse: false)
        try require(forbidden.decision == .handOff, "A never rule stays a hand-off under a spoken rule")
        let floor = resolver([spoken(.payments)]).decideUnderSpokenAsk(NativeRuleQuery(action: .payments, toolID: "pay.send"), honoringLimitedUse: false)
        try require(floor.decision == .handOff, "A held kind stays a hand-off under a spoken rule")
        let toolAllow = allow("allow-tool", action: .networkSends, tool: mailTool)
        let limitedAllow = allow("allow-limited", action: .otherChanges, tool: notesTool, uses: 1)
        let others = [prefixAllow, toolAllow, limitedAllow, forbid, spoken(.reminders)]
        var asked = resolver(others)
        asked.asked = NativeInstructionClaim()
        asked.typed = NativeTypedWords(typed: "Send the notes to ana@greenhouse.test")
        let spread: [(NativeRuleResolver, NativeRuleQuery, Bool)] = [
            (resolver(others), commandQuery, false),
            (resolver(others), NativeRuleQuery(action: .commands, toolID: NativeCommandTools.toolID, targets: [try target(.commandPrefix, "make build")]), false),
            (resolver(others), NativeRuleQuery(action: .fileEdits, toolID: NativeFolderTools.toolID, targets: [try target(.folder, folder + "/beds.md")]), false),
            (resolver(others), NativeRuleQuery(action: .networkSends, toolID: mailTool), false),
            (resolver(others), NativeRuleQuery(action: .networkSends, toolID: mailTool, targets: [bo]), false),
            (asked, NativeRuleQuery(action: .networkSends, toolID: "mail.other", targets: [ana]), false),
            (resolver(others), NativeRuleQuery(action: .otherChanges, toolID: notesTool), true),
            (resolver(others), NativeRuleQuery(action: .otherChanges, toolID: notesTool), false),
            (resolver(others), NativeRuleQuery(action: .riskyCommands, toolID: NativeCommandTools.toolID), false),
            (resolver(others), NativeRuleQuery(action: .payments, toolID: "pay.send"), false),
            (resolver(others, global: notAllowed), commandQuery, false),
        ]
        var granted = 0
        var asking = 0
        for (index, entry) in spread.enumerated() {
            let (subject, query, limited) = entry
            let expected = subject.resolve(query, honoringLimitedUse: limited)
            let outcome = subject.decideUnderSpokenAsk(query, honoringLimitedUse: limited)
            try require(outcome.decision == expected.decision && outcome.resolution == expected.resolution && outcome.authorizedBy == expected.authorizedBy
                        && outcome.rule == nil, "With no spoken rule for the kind the outcome is unchanged (case \(index + 1))")
            if case .act = expected.decision { granted += 1 }
            if expected.decision == .ask { asking += 1 }
        }
        try require(granted >= 2 && asking >= 1, "The unchanged spread covers queries that act and queries that ask")
    }

    static func approvedQuestion(_ require: Require) throws {
        do {
            try NativeRuleResolver.gate(live: .ask, planned: .ask, action: .commands, approved: true)
            try require(true, "Approving the one question lets that one action run")
        } catch {
            throw fail("Approving the one question lets that one action run")
        }
        var stopped = false
        do {
            try NativeRuleResolver.gate(live: .ask, planned: .ask, action: .commands, approved: false)
        } catch {
            stopped = true
        }
        try require(stopped, "Without approval the action does not run")
    }

    static func card(_ require: Require) throws {
        let choices = NativeSpokenAskCard.choices()
        try require(choices.map(\.kind) == [.decline, .allowOnce], "The card offers only decline and allow once")
        try require(choices.allSatisfy { !$0.title.isEmpty }, "Each choice has a title")
        try require(NativeSpokenAskCard.permits(.allowOnce) && NativeSpokenAskCard.permits(.decline), "Allow once and decline are answers")
        try require(!NativeSpokenAskCard.permits(.never), "Never is not an answer under a spoken rule")
        for kind in NativeCardChoiceKind.allCases where kind.saves && kind.approves {
            try require(!NativeSpokenAskCard.permits(kind), "A choice that saves an allow is not an answer (\(kind.rawValue))")
        }
        let base = NativeCardSubject(action: .otherChanges, toolID: notesTool, toolTitle: "Save notes", scheduleInstructed: true)
        let place = NativeCardPlace.task(taskID: "t1", conversationID: "c1", scheduleID: "s1")
        try require(!NativeCardChoices.records(.allowAlways, subject: base, place: place, originMessageID: "m-card").isEmpty,
                "Without a spoken rule always allow saves a rule")
        let subject = NativeSpokenAskCard.subject(base)
        try require(subject.alwaysAsks && !subject.scheduleInstructed, "The spoken subject always asks and drops the schedule instruction")
        for kind in NativeCardChoiceKind.allCases where kind.saves && kind.approves {
            try require(NativeCardChoices.records(kind, subject: subject, place: place, originMessageID: "m-card", free: []).isEmpty,
                    "A spoken subject saves no allow (\(kind.rawValue))")
        }
        for choice in choices {
            try require(NativeCardChoices.records(choice.kind, subject: subject, place: place, originMessageID: "m-card").isEmpty,
                    "The offered answers save nothing (\(choice.kind.rawValue))")
        }
    }

    static func authorizer(_ reply: String?, calls: NativeRuleRecordsCounter) -> NativeRequestAuthorizer {
        NativeRequestAuthorizer(transport: { _ in
            calls.bump()
            guard let reply else { throw NativeChatClient.ClientError.http(500, "") }
            return reply
        }, deadline: .seconds(2))
    }

    static func typedYes(_ require: Require) async throws {
        let one = NativeSpokenAskQuestion(id: "q1", action: .fileEdits, description: "Save the document \"Garden plan\"", askedAt: start, messageID: "m-q1")
        let two = NativeSpokenAskQuestion(id: "q2", action: .fileEdits, description: "Save the document \"Seed list\"", askedAt: start, messageID: "m-q2")
        let calls = NativeRuleRecordsCounter()
        let agreed = try await NativeSpokenAskCard.typedYes(said: "Yes, save it", earlier: nil, pending: [one], authorizer: authorizer(yes, calls: calls))
        try require(agreed == one, "A clear yes answers the one waiting question")
        let refused = try await NativeSpokenAskCard.typedYes(said: "Not yet", earlier: nil, pending: [one], authorizer: authorizer(no, calls: calls))
        try require(refused == nil, "A reply that does not authorize answers nothing")
        let failed = try await NativeSpokenAskCard.typedYes(said: "Yes, save it", earlier: nil, pending: [one], authorizer: authorizer(nil, calls: calls))
        try require(failed == nil, "A failed check answers nothing")
        try require(calls.value == 3, "Each single waiting question was checked once")
        let none = try await NativeSpokenAskCard.typedYes(said: "Yes, save it", earlier: nil, pending: [], authorizer: authorizer(yes, calls: calls))
        try require(none == nil, "With nothing waiting a yes answers nothing")
        let both = try await NativeSpokenAskCard.typedYes(said: "Yes, save it", earlier: nil, pending: [one, two], authorizer: authorizer(yes, calls: calls))
        try require(both == nil, "With two waiting a yes answers neither")
        try require(calls.value == 3, "No check runs unless exactly one question waits")
    }

    static func holds(_ require: Require) throws {
        let bare = try DatabaseQueue()
        try bare.write { db in try NativeDocumentHoldStore.migrate(db) }
        try require(try bare.read { db in try db.tableExists("native_document_holds") }, "The hold table can be made on any database")
        let repository = try LocalChatRepository(inMemory: true)
        try require(try repository.database.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM native_document_holds") } == 0,
                "The app database starts with no holds")
        let clock = NativeEffectTestClock(start)
        let first = NativeDocumentHoldStore(database: repository.database, now: { clock.now })
        let opened = try first.open(NativeDocumentHold(conversationID: "c1", taskID: "t1", scheduleID: "s1", title: "Garden plan", ruleID: "spoken-file_edits"))
        try require(opened.state == .waiting && opened.answeredBy == nil && opened.answeredAt == nil, "A new hold waits")
        let again = try first.open(NativeDocumentHold(conversationID: "c1", taskID: "t1", title: "Garden plan", ruleID: "spoken-file_edits"))
        try require(again.id == opened.id, "Opening twice for the same piece of work gives the same hold")
        clock.advance(1)
        let byMessage = try first.open(NativeDocumentHold(conversationID: "c1", messageID: "m-doc", title: "Seed list", ruleID: "spoken-file_edits"))
        let byMessageAgain = try first.open(NativeDocumentHold(conversationID: "c1", messageID: "m-doc", title: "Seed list", ruleID: "spoken-file_edits"))
        try require(byMessage.id == byMessageAgain.id, "Opening twice for the same message gives the same hold")
        let second = NativeDocumentHoldStore(database: repository.database, now: { clock.now })
        let waiting = try second.waiting()
        try require(waiting.map(\.id) == [opened.id, byMessage.id], "A second store on the same database sees both holds waiting")
        try require(waiting.first?.scheduleID == "s1" && waiting.first?.title == "Garden plan", "The waiting hold keeps what it was opened with")
        clock.advance(5)
        try require(try second.answer(id: opened.id, allow: true, by: .card), "The first answer lands")
        try require(!(try second.answer(id: opened.id, allow: false, by: .typed)), "A second answer fails")
        let answered = try second.hold(id: opened.id)
        try require(answered?.state == .allowed && answered?.answeredBy == .card && answered?.answeredAt == start.addingTimeInterval(6),
                "The hold keeps the first answer")
        try require(try second.answer(id: byMessage.id, allow: false, by: .typed), "A decline lands")
        try require(try second.hold(id: byMessage.id)?.state == .declined, "A declined hold stays declined")
        try require(try second.waiting().isEmpty, "Answered holds no longer wait")
        _ = try second.open(NativeDocumentHold(conversationID: "c2", taskID: "t2", title: "Other", ruleID: "spoken-file_edits"))
        try require(try second.remove(conversationID: "c1") == 2, "Removing a chat removes its holds")
        try require(try second.waiting().map(\.conversationID) == ["c2"], "Holds in other chats stay")
    }

    static func loosening(_ require: Require) throws {
        let (store, _) = try ruleStore()
        try require(NativeSpokenAsk.change(wanted: .ask, action: .commands, records: try store.all(), at: start) == .tighten([.commands]),
                "Asking for ask with no spoken rule tightens")
        let saved = try NativeSpokenAsk.save([.commands], conversationID: "c1", messageID: "m-loose", quote: nil, store: store)
        let other = try store.add(NativeRuleRecord(action: .commands, effect: .ask, statement: "Ask from settings", origin: .settings))
        guard let rule = saved.first else { throw fail("The rule was saved") }
        try require(NativeSpokenAsk.change(wanted: .ask, action: .commands, records: try store.all(), at: start) == .none,
                "Asking for ask while a spoken rule stands changes nothing")
        try require(NativeSpokenAsk.change(wanted: .act, action: .trash, records: try store.all(), at: start) == .none,
                "Loosening a kind with no spoken rule needs no confirmation")
        let change = NativeSpokenAsk.change(wanted: .act, action: .commands, records: try store.all(), askedMessageID: "m-ask", at: start)
        guard case .confirmLoosening(let pending) = change else { throw fail("Loosening a spoken rule asks for confirmation first") }
        try require(pending.ruleIDs == [rule.id] && pending.askedMessageID == "m-ask", "The pending loosening names the spoken rule")
        try require(try store.record(id: rule.id)?.status == .active, "Asking to loosen removes nothing")
        try require(try NativeSpokenAsk.settle(pending, confirmed: false, store: store) == 0, "Declining the loosening removes nothing")
        try require(try store.record(id: rule.id)?.status == .active, "The rule stands after a declined loosening")
        var widened = pending
        widened.ruleIDs.append(other.id)
        try require(try NativeSpokenAsk.settle(widened, confirmed: true, store: store) == 1, "Confirming removes only the spoken rule")
        try require(try store.record(id: rule.id)?.status == .revoked, "The spoken rule is removed after confirmation")
        try require(try store.record(id: other.id)?.status == .active, "A rule from Settings is never removed this way")
        try require(NativeSpokenAsk.standing(try store.all(), at: start).isEmpty, "Nothing stands after the confirmed loosening")
    }
}
