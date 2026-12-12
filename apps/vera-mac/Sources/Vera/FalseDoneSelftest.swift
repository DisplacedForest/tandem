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
        for place in [Place.ordinary, .project] {
            try await retryRuns(place)
            try await trueClaim(place)
            try await ruleClaimAsBefore(place)
        }
        print("  claims of work with nothing run OK (ordinary, project and companion chats: one hidden retry, then the claim is withdrawn and the reply carries its status line, a retry that runs the tool shows the real result, a true claim and a plain answer are untouched, a claimed rule change is as before)")
    }

    static func open(_ place: Place, verdict: @escaping @Sendable (String) -> String, extra: [NativeToolDefinition] = [],
                     answers: @escaping @Sendable (String, [NativeChatMessage]) -> NativeChatStreamSnapshot?) throws -> (Harness, String) {
        let enabled: Set<String> = Set([NativeWebTools.researchToolID, CompanionAskedWorkFixture.notesToolID] + extra.map(\.id))
        let harness = try CompanionAskedWorkFixture.harness(enabled: enabled, extra: extra) { user, messages, _ in
            if messages.first?.content == NativeReplyMatch.claimPrompt { return Talk.say(NativeRequestAuthorizer.plainClaim(messages)) }
            if CompanionClaimSelftest.judged(messages) { return Talk.say(verdict(CompanionClaimSelftest.reply(messages))) }
            if messages.first?.content == NativeRequestAuthorizer.systemPrompt { return Talk.say("{\"decision\": \"authorized\"}") }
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
}
