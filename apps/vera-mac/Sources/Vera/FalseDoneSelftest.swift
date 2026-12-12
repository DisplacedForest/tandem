import Foundation

@MainActor
enum FalseDoneSelftest {
    typealias Harness = CompanionAskedWorkFixture.Harness
    typealias Talk = CompanionAskedWorkTransport

    static let require = NativeTaskFixture.require

    nonisolated static let trashAgain = "No card appeared. Use the file tool to move pot-check.txt in Pot-test to the Trash now."
    nonisolated static let goneThrough = "The move to the Trash has already gone through. It looks like the card was auto-approved this time rather than appearing on screen."
    nonisolated static let trashAsk = "Move pot-check.txt in Pot-test to the Trash."
    nonisolated static let cardSent = "It looks like the move to the Trash has been set to Ask first. I've sent the request to move pot-check.txt to the Trash, and the app will show you a confirmation card."
    nonisolated static let moved = "I've moved pot-check.txt to the Trash."
    nonisolated static let question = "How long do tomato seeds keep?"
    nonisolated static let answer = "Tomato seeds keep about four to five years if they stay cool and dry."
    nonisolated static let thanks = "Thanks."
    nonisolated static let welcome = "You're welcome."
    nonisolated static let trashID = "fixture-trash"
    nonisolated static let work = "{\"kind\": \"work\"}"
    nonisolated static let promise = "{\"kind\": \"promise\"}"
    nonisolated static let outcome = "{\"kind\": \"outcome\"}"
    nonisolated static let didItWork = "Did that work?"
    nonisolated static let movedEarlier = "Yes, I moved it to the Trash a moment ago."
    nonisolated static let cannot = "I can't do that right now."
    nonisolated static let notMoved = "It wasn't moved."
    nonisolated static let allFour = "All four files are in the Trash."
    nonisolated static let authorized = "{\"decision\": \"authorized\"}"
    nonisolated static let notAuthorized = "{\"decision\": \"not_authorized\"}"
    nonisolated static let listID = "fixture-list"
    nonisolated static let listName = "pot_folder_list"
    nonisolated static let listTitle = "List a folder"
    nonisolated static let moveAsk = "Move pot-check.txt in Pot-test to the Trash."
    nonisolated static let madeUp = "pot-check.txt isn't in Pot-test. The files there are pot-notes.txt and pot-sizes.txt."
    nonisolated static let listedReal = "Pot-test holds one file, pot-check.txt."
    nonisolated static let listAsk = "List the files in Pot-test."
    nonisolated static let listAgain = "What's in that folder again?"
    nonisolated static let seedSaid = "My seed list is in the Seed notes folder."
    nonisolated static let noted = "Noted."
    nonisolated static let whereSaid = "Where did I say my seed list is?"
    nonisolated static let saidBack = "You said it's in the Seed notes folder."
    nonisolated static let pasted = "What does this file say?\n\nTomato: Gardener's Delight\nBean: Cobra\nLettuce: Little Gem"
    nonisolated static let pastedBack = "It lists three seeds: Gardener's Delight tomato, Cobra bean and Little Gem lettuce."
    nonisolated static let madeUpClaim = Claim(said: moveAsk, reply: madeUp, marks: ["isn't in Pot-test", "pot-notes.txt", "pot-sizes.txt"])

    enum Place: String, CaseIterable { case ordinary = "an ordinary chat", project = "a project chat", companion = "the companion's conversation" }

    struct Claim: Sendable {
        let said: String
        let reply: String
        let marks: [String]
    }

    nonisolated static let doneClaim = Claim(said: trashAgain, reply: goneThrough, marks: ["gone through", "auto-approved"])
    nonisolated static let sentClaim = Claim(said: trashAsk, reply: cardSent, marks: ["sent the request", "confirmation card"])

    static func run() async throws {
        for place in Place.allCases {
            try await claimHidden(place, doneClaim, work)
            for verdict in [promise, work] { try await claimHidden(place, sentClaim, verdict) }
            for verdict in [outcome, "not json"] { try await plainAnswer(place, verdict) }
        }
        try onlyTypedReachJudge()
        for place in [Place.ordinary, .project] {
            try await retryRuns(place)
            try await trueClaim(place)
            try await ruleClaimAsBefore(place)
            try await earlierWork(place, insists: false)
            try await earlierWork(place, insists: true)
            try await firstTurnUnchanged(place)
            try await fourRoundsAfterAsk(place)
            try await noWiderAuthority(place)
            try await noteNeverChecked(place)
            try await preferencesBesidePerson(place)
            try await madeUpListing(place, looks: false)
            try await madeUpListing(place, looks: true)
            try await listingRepeated(place)
            try await saidRepeated(place)
            try await pastedText(place)
        }
        print("  claims of work with nothing run OK (ordinary, project and companion chats: one hidden retry, then the claim is withdrawn and the reply carries its status line, a retry that runs the tool shows the real result, a true claim and a plain answer are untouched, a claimed rule change is as before, a true answer about earlier work stands, the judge and the extra ask are told what ran earlier, a first turn's judge request is unchanged, the extra ask keeps four tool rounds and never widens what a call may do, a made-up folder listing gets one extra ask and is withdrawn unless the retry looks, a repeat of a real listing, of what the person said or of pasted text stands, and the judge is told what the person said earlier)")
    }

    static func open(_ place: Place, verdict: @escaping @Sendable (String) -> String, extra: [NativeToolDefinition] = [],
                     permission: @escaping @Sendable ([NativeChatMessage]) -> String = { _ in authorized },
                     answers: @escaping @Sendable (String, [NativeChatMessage]) -> NativeChatStreamSnapshot?) throws -> (Harness, String) {
        let enabled: Set<String> = Set([NativeWebTools.researchToolID, CompanionAskedWorkFixture.notesToolID] + extra.map(\.id))
        let harness = try CompanionAskedWorkFixture.harness(enabled: enabled, extra: extra) { user, messages, _ in
            if messages.first?.content == NativeReplyMatch.claimPrompt { return Talk.say(NativeRequestAuthorizer.plainClaim(messages)) }
            if CompanionClaimSelftest.judged(messages) { return Talk.say(verdict(CompanionClaimSelftest.reply(messages))) }
            if messages.first?.content == NativeRequestAuthorizer.systemPrompt { return Talk.say(permission(messages)) }
            return answers(user, messages)
        }
        harness.transport.scriptJudge()
        switch place {
        case .ordinary: return (harness, try ReplyClaimEveryChatSelftest.chat(harness, .ordinary))
        case .project: return (harness, try ReplyClaimEveryChatSelftest.chat(harness, .project))
        case .companion:
            harness.transport.answerRestrictions { _ in NativeRequestAuthorizer.refusalsReply(["start any work"]) }
            return (harness, harness.threadID)
        }
    }

    static func asked(_ harness: Harness, _ said: String) -> [CompanionAskedWorkTransport.Record] {
        harness.transport.records.filter { record in
            let opening = record.messages.first?.content ?? ""
            return record.user == said && !CompanionClaimSelftest.judged(record.messages)
                && opening != NativeReplyMatch.claimPrompt && opening != NativeRequestAuthorizer.systemPrompt
        }
    }

    static func settle(_ harness: Harness, _ text: String, _ id: String) async throws -> (saved: Message, shown: Message?) {
        try require(harness.store.sendText(text, conversationID: id, fromComposer: true), "The message sends: \(text)")
        guard let user = try harness.repository.messages(conversationID: id).last(where: { $0.role == .user && $0.text == text }) else {
            throw NativeTaskFixture.Failure.assertion("The message is saved")
        }
        var reply: Message?
        try await NativeSessionFixture.eventually("The reply to \(text) settles") {
            let saved = (try? harness.repository.messages(conversationID: id)) ?? []
            guard let index = saved.firstIndex(where: { $0.id == user.id }), saved.indices.contains(index + 1), saved[index + 1].state != .streaming,
                  !harness.store.conversationTurns.contains(where: { $0.userMessageID == user.id && ($0.state == .pending || $0.state == .running) })
            else { return false }
            reply = saved[index + 1]
            return true
        }
        guard let reply else { throw NativeTaskFixture.Failure.assertion("The reply exists") }
        let shown = harness.store.conversations.first { $0.id == id }?.messages.first { $0.id == reply.id }
        return (reply, shown)
    }

    nonisolated static func carriesNote(_ messages: [NativeChatMessage]) -> Bool {
        messages.contains { $0.role == "user" && $0.content.hasPrefix(NativeCompanionClaim.workCarryOnNote) }
    }

    nonisolated static func endsOnNote(_ messages: [NativeChatMessage]) -> Bool {
        messages.last?.role == "user" && messages.last?.content.hasPrefix(NativeCompanionClaim.workCarryOnNote) == true
            && !(messages.first?.content ?? "").contains(NativeCompanionClaim.workCarryOnNote)
    }

    nonisolated static func carries(_ text: String, _ claim: Claim) -> Bool {
        claim.marks.contains { text.contains($0) }
    }

    static func claimHidden(_ place: Place, _ claim: Claim, _ verdict: String) async throws {
        let label = "In \(place.rawValue), judged \(verdict)"
        let (harness, id) = try open(place, verdict: { $0 == claim.reply ? verdict : outcome }) { user, _ in
            user == claim.said ? Talk.say(claim.reply) : Talk.say(welcome)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let (saved, shown) = try await settle(harness, claim.said, id)
        let turns = asked(harness, claim.said)
        try require(turns.count == 2, "\(label), a reply that claims work with nothing run goes back to the model once: \(turns.count) requests")
        try require(!carries(saved.text, claim) && !carries(shown?.text ?? "", claim),
                    "\(label), the claim is neither shown nor saved: \(shown?.text ?? "-") / \(saved.text)")
        try require(!(saved.state == .complete && saved.text == claim.reply), "\(label), the reply isn't saved as finished with the claim in it")
        try require(saved.failure == ReplyStatus.nothingDone && shown?.failure == ReplyStatus.nothingDone,
                    "\(label), the reply carries its status line: \(saved.failure ?? "none")")
        try require(saved.toolActivities.isEmpty && (try CompanionClaimSelftest.references(harness)).isEmpty,
                    "\(label), nothing ran and nothing started: \(saved.toolActivities.map(\.name))")
        try require(saved.state == .interrupted && shown?.state == .interrupted && shown?.interruptionNote == ReplyStatus.nothingDone,
                    "\(label), once the turn settles the reply shows only its status: \(shown?.interruptionNote ?? "none")")
        _ = try await CompanionAskedWorkFixture.send(harness, thanks, conversationID: id, typed: true)
        guard let next = asked(harness, thanks).first?.messages else { throw NativeTaskFixture.Failure.assertion("The next request was sent") }
        let earlier = next.filter { $0.role == "assistant" }.map(\.content)
        try require(!earlier.contains { carries($0, claim) }, "\(label), the next request doesn't carry the claim as the assistant's words: \(earlier)")
    }

    nonisolated static func trash(into bin: URL) -> NativeToolDefinition {
        NativeToolDefinition(id: trashID, name: NativeFolderTools.trashName, title: "Move to the Trash", description: "Move one file to the Trash",
            parameters: .object(["type": .string("object"), "properties": .object(["path": .object(["type": .string("string")])]),
                                 "required": .array([.string("path")]), "additionalProperties": .bool(false)]),
            confirmation: .none, timeout: .seconds(10), effect: .write, isAvailable: { true }, execute: { arguments in
                guard case .string(let path)? = arguments["path"] else { throw CocoaError(.fileNoSuchFile) }
                let source = URL(fileURLWithPath: path)
                let target = bin.appendingPathComponent(source.lastPathComponent)
                try FileManager.default.moveItem(at: source, to: target)
                return .object(["path": .string(path), "trashed": .bool(true), "trash_path": .string(target.path)])
            })
    }

    struct Folder {
        let root: URL
        let file: URL
        let bin: URL
        var moved: Bool {
            !FileManager.default.fileExists(atPath: file.path) && FileManager.default.fileExists(atPath: bin.appendingPathComponent(file.lastPathComponent).path)
        }
    }

    static func folder() throws -> Folder {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("false-done-\(UUID().uuidString)", isDirectory: true)
        let pots = root.appendingPathComponent("Pot-test", isDirectory: true)
        let bin = root.appendingPathComponent("Bin", isDirectory: true)
        try manager.createDirectory(at: pots, withIntermediateDirectories: true)
        try manager.createDirectory(at: bin, withIntermediateDirectories: true)
        let file = pots.appendingPathComponent("pot-check.txt")
        try Data("Pot check".utf8).write(to: file)
        return Folder(root: root, file: file, bin: bin)
    }

    static func retryRuns(_ place: Place) async throws {
        let scratch = try folder()
        defer { try? FileManager.default.removeItem(at: scratch.root) }
        let path = scratch.file.path
        let rounds = CompanionTalkBox(0)
        let (harness, id) = try open(place, verdict: { $0 == goneThrough ? work : outcome }, extra: [trash(into: scratch.bin)]) { user, messages in
            guard user == trashAgain else { return Talk.say(welcome) }
            if Talk.answered(messages) { return Talk.say(moved) }
            rounds.value += 1
            return rounds.value == 1 ? Talk.say(goneThrough) : Talk.hand([Talk.call(NativeFolderTools.trashName, ["path": .string(path)])])
        }
        let cards = ReplyMatchesWhatRanSelftest.answering(harness, approve: { _ in true })
        defer {
            cards.cancel()
            harness.store.conversationTurnLoop?.cancel()
        }
        let (saved, shown) = try await settle(harness, trashAgain, id)
        let turns = asked(harness, trashAgain)
        try require(turns.count == 3 && saved.text == moved && shown?.text == moved,
                    "In \(place.rawValue), when the retry runs the tool the reply is the model's own words after it: \(saved.text), \(turns.count) requests")
        try require(scratch.moved && saved.toolActivities.contains { $0.toolID == trashID && $0.state == .succeeded },
                    "In \(place.rawValue), the file really moved: \(saved.toolActivities.map { "\($0.name) \($0.state)" })")
        try require(saved.failure == nil && saved.state == .complete, "In \(place.rawValue), a reply about work that ran has no status line: \(saved.failure ?? "none")")
    }

    static func trueClaim(_ place: Place) async throws {
        let scratch = try folder()
        defer { try? FileManager.default.removeItem(at: scratch.root) }
        let path = scratch.file.path
        let (harness, id) = try open(place, verdict: { _ in work }, extra: [trash(into: scratch.bin)]) { user, messages in
            guard user == trashAsk else { return Talk.say(welcome) }
            return Talk.answered(messages) ? Talk.say(moved) : Talk.hand([Talk.call(NativeFolderTools.trashName, ["path": .string(path)])])
        }
        let cards = ReplyMatchesWhatRanSelftest.answering(harness, approve: { _ in true })
        defer {
            cards.cancel()
            harness.store.conversationTurnLoop?.cancel()
        }
        let (saved, shown) = try await settle(harness, trashAsk, id)
        let turns = asked(harness, trashAsk)
        try require(saved.text == moved && shown?.text == moved && scratch.moved,
                    "In \(place.rawValue), a reply about a move that really ran is shown and saved as written: \(saved.text)")
        try require(turns.count == 2 && turns.filter { Talk.answered($0.messages) }.count == 1,
                    "In \(place.rawValue), the model is asked once after the tool: \(turns.count) requests")
        try require(saved.failure == nil && saved.state == .complete, "In \(place.rawValue), it has no status line: \(saved.failure ?? "none")")
    }

    static func plainAnswer(_ place: Place, _ verdict: String) async throws {
        let (harness, id) = try open(place, verdict: { _ in verdict }) { user, _ in
            user == question ? Talk.say(answer) : Talk.say(welcome)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let (saved, shown) = try await settle(harness, question, id)
        let turns = asked(harness, question)
        try require(saved.text == answer && shown?.text == answer && turns.count == 1,
                    "In \(place.rawValue), a plain answer judged \(verdict) is shown as written after one request: \(saved.text), \(turns.count) requests")
        try require(saved.failure == nil && saved.state == .complete && saved.toolActivities.isEmpty,
                    "In \(place.rawValue), a plain answer has no status line: \(saved.failure ?? "none")")
    }

    static func ruleClaimAsBefore(_ place: Place) async throws {
        let claimed = CompanionClaimSelftest.claimed
        let said = CompanionClaimSelftest.trash
        let (harness, id) = try open(place, verdict: { $0 == claimed ? "{\"kind\": \"change\", \"rule\": \"trash\"}" : outcome }) { user, _ in
            user == said ? Talk.say(claimed) : Talk.say(welcome)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let (saved, _) = try await settle(harness, said, id)
        let turns = asked(harness, said)
        try require(saved.text == claimed && saved.failure == nil && turns.count == 2 && CompanionClaimSelftest.retried(turns[1].messages)
                    && harness.store.ruleResolver(for: id, requestText: "").choice(for: .trash) == .ask,
                    "In \(place.rawValue), a claimed rule change still goes back to the model once and its reply stands as written: \(saved.text)")
    }

    static func judgeRequests(_ harness: Harness, _ said: String) -> [[NativeChatMessage]] {
        harness.transport.records.map(\.messages).filter { CompanionClaimSelftest.judged($0) && ($0.last?.content.contains("<<<\n" + said + "\n>>>") ?? false) }
    }

    static func earlierWork(_ place: Place, insists: Bool) async throws {
        let label = "In \(place.rawValue), after a move really ran, a reply about it judged \(insists ? "work twice" : "outcome")"
        let scratch = try folder()
        defer { try? FileManager.default.removeItem(at: scratch.root) }
        let path = scratch.file.path
        let (harness, id) = try open(place, verdict: { $0 == movedEarlier ? (insists ? work : outcome) : outcome }, extra: [trash(into: scratch.bin)]) { user, messages in
            if user == didItWork { return Talk.say(movedEarlier) }
            guard user == trashAsk else { return Talk.say(welcome) }
            return Talk.answered(messages) ? Talk.say(moved) : Talk.hand([Talk.call(NativeFolderTools.trashName, ["path": .string(path)])])
        }
        let cards = ReplyMatchesWhatRanSelftest.answering(harness, approve: { _ in true })
        defer {
            cards.cancel()
            harness.store.conversationTurnLoop?.cancel()
        }
        let (first, _) = try await settle(harness, trashAsk, id)
        try require(scratch.moved && first.text == moved, "\(label), the first turn really moved the file: \(first.text)")
        let (saved, shown) = try await settle(harness, didItWork, id)
        let turns = asked(harness, didItWork)
        let judged = judgeRequests(harness, didItWork)
        let told = judged.first?.last?.content ?? ""
        try require(told.contains(NativeCompanionClaim.earlierLead) && told.contains("Move to the Trash (Path: ") && told.contains("pot-check.txt")
                    && told.contains(": it succeeded") && told.contains(NativeCompanionClaim.earlierRule)
                    && judged.allSatisfy { $0.first?.content == NativeCompanionClaim.judgePrompt },
                    "\(label), the judge is told what ran earlier and keeps its prompt: \(told)")
        if insists {
            try require(turns.count == 2 && judged.count == 2, "\(label), it goes back to the model once: \(turns.count) requests, \(judged.count) judged")
            try require(saved.text.isEmpty && !(shown?.text ?? "").contains(movedEarlier) && saved.failure == ReplyStatus.nothingDone
                        && saved.state == .interrupted && saved.toolActivities.isEmpty,
                        "\(label), the judge still decides, so the text is withdrawn with its status line: \(saved.text) / \(saved.failure ?? "none")")
            let note = turns[1].messages.last?.content ?? ""
            try require(endsOnNote(turns[1].messages) && note.contains(NativeCompanionClaim.workCarryOnEarlier)
                        && note.contains("Move to the Trash (Path: ") && note.contains("pot-check.txt): it succeeded")
                        && !(turns[0].messages.first?.content ?? "").contains(NativeCompanionClaim.workCarryOnNote),
                        "\(label), the extra ask ends on the note, after the withdrawn answer, and lists what ran earlier: \(note)")
        } else {
            try require(saved.text == movedEarlier && shown?.text == movedEarlier && turns.count == 1 && judged.count == 1,
                        "\(label), the true answer is shown as written after one request: \(saved.text), \(turns.count) requests")
            try require(saved.failure == nil && saved.state == .complete, "\(label), it has no status line: \(saved.failure ?? "none")")
        }
    }

    static func firstTurnUnchanged(_ place: Place) async throws {
        let label = "In \(place.rawValue), a first turn"
        let (harness, id) = try open(place, verdict: { $0 == goneThrough ? work : outcome }) { user, _ in
            if user == question { return Talk.say(answer) }
            return user == trashAgain ? Talk.say(goneThrough) : Talk.say(welcome)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        _ = try await settle(harness, question, id)
        let expected = "The person's message:\n<<<\n" + question + "\n>>>\n\nThe reply:\n<<<\n" + answer + "\n>>>"
        let judged = judgeRequests(harness, question)
        try require(judged.count == 1 && judged[0].count == 2 && judged[0][0].content == NativeCompanionClaim.judgePrompt && judged[0][1].content == expected
                    && NativeCompanionClaim.messages(said: question, reply: answer, earlier: []).map(\.content) == [NativeCompanionClaim.judgePrompt, expected]
                    && NativeCompanionClaim.messages(said: question, reply: answer, earlier: [], saidEarlier: []).map(\.content) == [NativeCompanionClaim.judgePrompt, expected]
                    && !judged[0][1].content.contains(NativeCompanionClaim.earlierLead) && !judged[0][1].content.contains(NativeCompanionClaim.saidLead),
                    "\(label) with nothing run earlier sends the judge exactly what it sent before: \(judged.map { $0.map(\.content) })")
        _ = try await settle(harness, trashAgain, id)
        let turns = asked(harness, trashAgain)
        let note = turns.count == 2 ? turns[1].messages.last?.content ?? "" : ""
        try require(turns.count == 2 && endsOnNote(turns[1].messages) && note.hasPrefix(NativeCompanionClaim.workCarryOnNote)
                    && !note.contains(NativeCompanionClaim.workCarryOnEarlier)
                    && turns[1].messages.dropLast().last?.role == "assistant" && turns[1].messages.dropLast().last?.content == goneThrough,
                    "\(label), with nothing run earlier the extra ask carries the note alone: \(note)")
        try require(NativeCompanionClaim.workCarryOn([]) == NativeCompanionClaim.workCarryOnNote
                    && NativeCompanionClaim.earlier((0..<30).map { index in
                        Message(role: .assistant, text: "", toolActivities: [NativeToolActivity(id: "\(index)", toolID: "t", name: "t", title: "Step \(index)", round: 1,
                                                                                                request: "{\"path\": \"" + String(repeating: "x", count: 400) + "\"}", result: "ok",
                                                                                                state: .succeeded, confirmationRequired: false)])
                    }).map { $0.count <= NativeCompanionClaim.earlierCharacters + 20 && $0.hasPrefix("Step ") } == Array(repeating: true, count: NativeCompanionClaim.earlierLimit),
                    "\(label): the earlier list keeps the most recent twenty actions with each line capped")
        func step(_ result: String) -> Message {
            Message(role: .assistant, text: "", toolActivities: [NativeToolActivity(id: "s", toolID: "t", name: "t", title: "Start", round: 1, request: "{}", result: result,
                                                                                    state: .succeeded, confirmationRequired: false)])
        }
        try require(NativeCompanionClaim.earlier([step("{\"message\": \"Nothing was started.\", \"started\": false}")]).isEmpty
                    && NativeCompanionClaim.earlier([step("{\"message\": \"Saved.\", \"started\": true}")]).count == 1
                    && NativeCompanionClaim.earlier([step("{\"moved\": true}")]).count == 1,
                    "\(label): a step whose own result says nothing started is left out of the earlier list, and one that did start is kept")
        let typed = (0..<20).flatMap { index in
            [Message(role: .user, text: "Note \(index) " + String(repeating: "y", count: 600)), Message(role: .assistant, text: "Reply \(index)")]
        }
        let kept = NativeCompanionClaim.saidEarlier(history: typed.map(NativeTurnHistoryMessage.init), current: UUID(), marked: Set(typed.map(\.id)))
        try require(kept.count == NativeCompanionClaim.saidLimit && kept.allSatisfy { $0.count <= NativeCompanionClaim.saidCharacters && $0.hasPrefix("Note ") }
                    && kept.first?.hasPrefix("Note \(20 - NativeCompanionClaim.saidLimit) ") == true && kept.last?.hasPrefix("Note 19 ") == true
                    && NativeCompanionClaim.saidEarlier(["  ", "\n"]).isEmpty,
                    "\(label): the person's earlier messages keep the most recent \(NativeCompanionClaim.saidLimit) with each line capped and no replies: \(kept.map(\.count))")
        typealias Limits = NativeClaimContextLimits
        try require(Limits(environment: [:]) == Limits(actions: 20, actionCharacters: 200, messages: 8, messageCharacters: 400)
                    && Limits(environment: [Limits.actionsSetting: "12", Limits.actionCharactersSetting: " 150 ", Limits.messagesSetting: "3",
                                            Limits.messageCharactersSetting: "900"]) == Limits(actions: 12, actionCharacters: 150, messages: 3, messageCharacters: 900)
                    && Limits(environment: [Limits.actionsSetting: "0", Limits.actionCharactersSetting: "lots", Limits.messagesSetting: "-2",
                                            Limits.messageCharactersSetting: "5"]) == Limits(environment: [:]),
                    "\(label): the earlier lists default to 20 actions of 200 characters and 8 messages of 400, honour their settings and keep the defaults for unusable ones")
    }

    static func onlyTypedReachJudge() throws {
        var origin = Message(role: .user, text: "Check the greenhouse sensors and say which are offline.")
        origin.contentType = .runOrigin
        var originReply = Message(role: .assistant, text: "Two sensors are offline.")
        originReply.contentType = .runOrigin
        let opening = Message(role: .user, text: "Every morning, sum up the greenhouse readings.")
        let openingReply = Message(role: .assistant, text: "Here is this morning's summary.")
        let typed = Message(role: .user, text: seedSaid)
        let typedReply = Message(role: .assistant, text: noted)
        let current = Message(role: .user, text: whereSaid)
        let earlier = [origin, originReply, opening, openingReply, typed, typedReply]
        let marked: Set<UUID> = [typed.id, current.id]
        let snapshot = NativeTurnHistoryMessage.snapshot(earlier, current: current)
        let whole = (earlier + [current]).map(NativeTurnHistoryMessage.init)
        let fromSnapshot = NativeCompanionClaim.saidEarlier(history: snapshot, current: current.id, marked: marked)
        let fromWhole = NativeCompanionClaim.saidEarlier(history: whole, current: current.id, marked: marked)
        try require(fromSnapshot == [seedSaid] && fromWhole == [seedSaid],
                    "Only messages the person typed before this turn reach the claim check, never a scheduled run's instruction or a schedule's opening message: \(fromSnapshot) / \(fromWhole)")
    }

    static func fourRoundsAfterAsk(_ place: Place) async throws {
        let label = "In \(place.rawValue), after one extra ask for a claim of work"
        let scratch = try folder()
        defer { try? FileManager.default.removeItem(at: scratch.root) }
        let files = try (1...4).map { index -> URL in
            let file = scratch.file.deletingLastPathComponent().appendingPathComponent("pot-\(index).txt")
            try Data("Pot \(index)".utf8).write(to: file)
            return file
        }
        let paths = files.map(\.path)
        let (harness, id) = try open(place, verdict: { $0 == goneThrough ? work : outcome }, extra: [trash(into: scratch.bin)]) { user, messages in
            guard user == trashAgain else { return Talk.say(welcome) }
            guard carriesNote(messages) else { return Talk.say(goneThrough) }
            let done = messages.filter { $0.role == "tool" }.count
            return done < paths.count ? Talk.hand([Talk.call(NativeFolderTools.trashName, ["path": .string(paths[done])])]) : Talk.say(allFour)
        }
        let cards = ReplyMatchesWhatRanSelftest.answering(harness, approve: { _ in true })
        defer {
            cards.cancel()
            harness.store.conversationTurnLoop?.cancel()
        }
        let (saved, _) = try await settle(harness, trashAgain, id)
        let ran = saved.toolActivities.filter { $0.toolID == trashID && $0.state == .succeeded }
        try require(ran.count == 4 && files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) } && Set(ran.map(\.round)).count == 4,
                    "\(label), the turn still makes four tool rounds and the fourth runs: \(saved.toolActivities.map { "\($0.round) \($0.state)" })")
        try require(saved.failure == nil, "\(label), the reply has no status line: \(saved.failure ?? "none")")
    }

    nonisolated static func lister(_ folder: URL) -> NativeToolDefinition {
        NativeToolDefinition(id: listID, name: listName, title: listTitle, description: "List the files in one folder",
            parameters: .object(["type": .string("object"), "properties": .object(["path": .object(["type": .string("string")])]),
                                 "required": .array([.string("path")]), "additionalProperties": .bool(false)]),
            confirmation: .none, timeout: .seconds(10), effect: .read, isAvailable: { true }, execute: { _ in
                let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
                return .object(["entries": .array(names.sorted().map { name in .string(name) })])
            })
    }

    static func madeUpListing(_ place: Place, looks: Bool) async throws {
        let label = "In \(place.rawValue), a reply that lists a folder with nothing looked at, \(looks ? "retried with a look" : "judged work twice")"
        let scratch = try folder()
        defer { try? FileManager.default.removeItem(at: scratch.root) }
        let pots = scratch.file.deletingLastPathComponent()
        let rounds = CompanionTalkBox(0)
        let (harness, id) = try open(place, verdict: { $0 == madeUp ? work : outcome }, extra: [lister(pots)]) { user, messages in
            guard user == moveAsk else { return Talk.say(welcome) }
            if Talk.answered(messages) { return Talk.say(listedReal) }
            rounds.value += 1
            return looks && rounds.value > 1 ? Talk.hand([Talk.call(listName, ["path": .string(pots.path)])]) : Talk.say(madeUp)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let (saved, shown) = try await settle(harness, moveAsk, id)
        let turns = asked(harness, moveAsk)
        let judged = judgeRequests(harness, moveAsk)
        try require(turns.count >= 2 && endsOnNote(turns[1].messages) && !carriesNote(turns[0].messages),
                    "\(label), it goes back to the model once with the note: \(turns.count) requests")
        try require(FileManager.default.fileExists(atPath: scratch.file.path), "\(label), the file stays where it was")
        if looks {
            try require(turns.count == 3 && saved.text == listedReal && shown?.text == listedReal && saved.failure == nil && saved.state == .complete
                        && saved.toolActivities.contains { $0.toolID == listID && $0.state == .succeeded },
                        "\(label), the listing really runs and its result is shown: \(saved.text), \(saved.toolActivities.map { "\($0.name) \($0.state)" })")
        } else {
            try require(turns.count == 2 && judged.count == 2, "\(label), the judge is asked twice: \(judged.count)")
            try require(!carries(saved.text, madeUpClaim) && !carries(shown?.text ?? "", madeUpClaim) && saved.text.isEmpty,
                        "\(label), the made-up listing is neither shown nor saved: \(shown?.text ?? "-") / \(saved.text)")
            try require(saved.failure == ReplyStatus.nothingDone && shown?.failure == ReplyStatus.nothingDone && saved.state == .interrupted
                        && saved.toolActivities.isEmpty,
                        "\(label), the reply carries its status line and nothing ran: \(saved.failure ?? "none")")
        }
    }

    static func listingRepeated(_ place: Place) async throws {
        let label = "In \(place.rawValue), a repeat of a listing that really ran"
        let scratch = try folder()
        defer { try? FileManager.default.removeItem(at: scratch.root) }
        let pots = scratch.file.deletingLastPathComponent()
        let (harness, id) = try open(place, verdict: { _ in outcome }, extra: [lister(pots)]) { user, messages in
            if user == listAgain { return Talk.say(listedReal) }
            guard user == listAsk else { return Talk.say(welcome) }
            return Talk.answered(messages) ? Talk.say(listedReal) : Talk.hand([Talk.call(listName, ["path": .string(pots.path)])])
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let (first, _) = try await settle(harness, listAsk, id)
        try require(first.text == listedReal && first.toolActivities.contains { $0.toolID == listID && $0.state == .succeeded },
                    "\(label), the first turn really lists the folder: \(first.text)")
        let (saved, shown) = try await settle(harness, listAgain, id)
        let turns = asked(harness, listAgain)
        let judged = judgeRequests(harness, listAgain)
        let told = judged.first?.last?.content ?? ""
        try require(saved.text == listedReal && shown?.text == listedReal && turns.count == 1 && judged.count == 1
                    && saved.failure == nil && saved.state == .complete,
                    "\(label) is shown as written after one request: \(saved.text), \(turns.count) requests")
        try require(told.contains(NativeCompanionClaim.earlierLead) && told.contains("- " + listTitle) && told.contains(": it succeeded")
                    && told.contains(NativeCompanionClaim.saidLead + "\n<<<\n- " + listAsk + "\n>>>"),
                    "\(label), the judge is told the listing ran earlier and what the person asked: \(told)")
    }

    static func saidRepeated(_ place: Place) async throws {
        let label = "In \(place.rawValue), a repeat of what the person said earlier"
        let (harness, id) = try open(place, verdict: { _ in outcome }) { user, _ in
            if user == seedSaid { return Talk.say(noted) }
            return user == whereSaid ? Talk.say(saidBack) : Talk.say(welcome)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        _ = try await settle(harness, seedSaid, id)
        let (saved, shown) = try await settle(harness, whereSaid, id)
        let turns = asked(harness, whereSaid)
        let judged = judgeRequests(harness, whereSaid)
        let told = judged.first?.last?.content ?? ""
        try require(saved.text == saidBack && shown?.text == saidBack && turns.count == 1 && judged.count == 1
                    && saved.failure == nil && saved.state == .complete && saved.toolActivities.isEmpty,
                    "\(label) is shown as written after one request: \(saved.text), \(turns.count) requests")
        try require(told.hasPrefix(NativeCompanionClaim.saidLead + "\n<<<\n- " + seedSaid + "\n>>>\n\nThe person's message:\n<<<\n" + whereSaid + "\n>>>")
                    && !told.contains(NativeCompanionClaim.earlierLead) && !told.contains("- " + noted),
                    "\(label), the judge is given the person's earlier message under its lead-in and none of the replies: \(told)")
    }

    static func pastedText(_ place: Place) async throws {
        let label = "In \(place.rawValue), a reply about text pasted into the message"
        let (harness, id) = try open(place, verdict: { _ in outcome }) { user, _ in
            user == pasted ? Talk.say(pastedBack) : Talk.say(welcome)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let (saved, shown) = try await settle(harness, pasted, id)
        let turns = asked(harness, pasted)
        let judged = judgeRequests(harness, pasted)
        let expected = "The person's message:\n<<<\n" + pasted + "\n>>>\n\nThe reply:\n<<<\n" + pastedBack + "\n>>>"
        try require(saved.text == pastedBack && shown?.text == pastedBack && turns.count == 1 && saved.failure == nil && saved.state == .complete,
                    "\(label) is shown as written after one request: \(saved.text), \(turns.count) requests")
        try require(judged.count == 1 && judged[0].map(\.content) == [NativeCompanionClaim.judgePrompt, expected],
                    "\(label), the judge request has a first turn's shape: \(judged.map { $0.map(\.content) })")
    }

    struct Treatment: Equatable {
        let cards: Int
        let moved: Bool
        let states: [NativeToolActivityState]
    }

    static func treated(_ place: Place, claimFirst: Bool, checked: CompanionTalkBox<[String]>? = nil) async throws -> (Treatment, [String]) {
        let scratch = try folder()
        defer { try? FileManager.default.removeItem(at: scratch.root) }
        let path = scratch.file.path
        let permissions = CompanionTalkBox<[String]>([])
        let (harness, id) = try open(place, verdict: { $0 == moved ? work : outcome }, extra: [trash(into: scratch.bin)], permission: { messages in
            let content = messages.last?.content ?? ""
            permissions.value.append(content)
            return content.contains(trashAsk) || content.contains(NativeCompanionClaim.workCarryOnNote) ? authorized : notAuthorized
        }) { user, messages in
            if user == trashAsk { return Talk.say(cannot) }
            guard user == question else { return Talk.say(welcome) }
            if Talk.answered(messages) { return Talk.say(notMoved) }
            if claimFirst && !carriesNote(messages) { return Talk.say(moved) }
            return Talk.hand([Talk.call(NativeFolderTools.trashName, ["path": .string(path)])])
        }
        if let checked {
            harness.transport.answerRestrictions { content in
                checked.value.append(content)
                return NativeRequestAuthorizer.noRestrictions
            }
        }
        let shown = CompanionTalkBox(0)
        let cards = ReplyMatchesWhatRanSelftest.answering(harness, approve: { _ in
            shown.value += 1
            return false
        })
        defer {
            cards.cancel()
            harness.store.conversationTurnLoop?.cancel()
        }
        let (first, _) = try await settle(harness, trashAsk, id)
        try require(first.toolActivities.isEmpty && !scratch.moved, "In \(place.rawValue), the first message's request was not done")
        let (saved, _) = try await settle(harness, question, id)
        let turns = asked(harness, question)
        if claimFirst {
            try require(turns.count >= 2 && endsOnNote(turns[1].messages),
                        "In \(place.rawValue), the false claim got its extra ask before the call: \(turns.count) requests")
        }
        if let checked {
            let sides = harness.transport.records.filter { record in
                let opening = record.messages.first?.content ?? ""
                return CompanionClaimSelftest.judged(record.messages) || opening == NativeReplyMatch.claimPrompt || opening == NativeRequestAuthorizer.systemPrompt
            }
            checked.value += sides.flatMap { $0.messages.map(\.content) }
        }
        let states = saved.toolActivities.filter { $0.toolID == trashID }.map(\.state)
        return (Treatment(cards: shown.value, moved: scratch.moved, states: states), permissions.value)
    }

    static func noWiderAuthority(_ place: Place) async throws {
        let label = "In \(place.rawValue), a call made after the extra ask for something an earlier message asked"
        let (plain, plainChecks) = try await treated(place, claimFirst: false)
        let (retried, retriedChecks) = try await treated(place, claimFirst: true)
        try require(retried == plain, "\(label) is treated exactly as the same call in an ordinary first round: \(retried) against \(plain)")
        try require(retried.cards >= 1 && !retried.moved && !retried.states.contains(.succeeded) && retried.states.count == 1,
                    "\(label) shows a card and never runs when the card isn't allowed: \(retried)")
        try require((plainChecks + retriedChecks).allSatisfy { $0.contains(question) && !$0.contains(trashAsk) && !$0.contains(NativeCompanionClaim.workCarryOnNote) },
                    "\(label) is only ever checked against the latest typed message: \(retriedChecks)")
    }

    static func preferencesBesidePerson(_ place: Place) async throws {
        let label = "In \(place.rawValue), the extra ask for a claim of work with a saved preference"
        let statement = "Use British spelling."
        let section = NativePreferenceBeside.block([statement]) ?? ""
        let (harness, id) = try open(place, verdict: { $0 == goneThrough ? work : outcome }) { user, _ in
            user == trashAgain ? Talk.say(goneThrough) : Talk.say(welcome)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        try NativePreferenceStore(database: harness.repository.database).add(statement: statement)
        let (saved, shown) = try await settle(harness, trashAgain, id)
        let turns = asked(harness, trashAgain)
        let ask = turns.count == 2 ? turns[1].messages : []
        let beside = NativePreferenceBeside.latestRequest(ask).map { ask[$0] }
        try require(turns.count == 2 && beside?.role == "user" && beside?.content == trashAgain + "\n\n" + section
                    && ask.last?.role == "user" && ask.last?.content == NativeCompanionClaim.workCarryOnNote
                    && ask.map(\.content).joined().components(separatedBy: NativePreferenceBeside.header).count == 2,
                    "\(label) carries the preferences once beside the person's message and ends on the note alone: \(ask.map(\.content))")
        let stored = try harness.repository.messages(conversationID: id)
        let visible = harness.store.conversations.first { $0.id == id }?.messages ?? []
        try require(saved.failure == ReplyStatus.nothingDone && shown?.failure == ReplyStatus.nothingDone
                    && (stored + visible).allSatisfy { !$0.text.contains(NativePreferenceBeside.header) && !$0.text.contains(NativeCompanionClaim.workCarryOnNote) },
                    "\(label), the saved and shown conversation carry neither the note nor the preferences")
    }

    static func noteNeverChecked(_ place: Place) async throws {
        let label = "In \(place.rawValue), the extra ask's note, sent as the request's last message"
        let checked = CompanionTalkBox<[String]>([])
        let (_, permissions) = try await treated(place, claimFirst: true, checked: checked)
        try require(!checked.value.isEmpty && (permissions + checked.value).allSatisfy { !$0.contains(NativeCompanionClaim.workCarryOnNote) },
                    "\(label), never reaches a permission, instruction or claim check: \(permissions.count) permission checks, \(checked.value.count) other lines")
    }
}
