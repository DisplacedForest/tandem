import Foundation

@MainActor
enum ReplyClaimEveryChatSelftest {
    typealias Harness = CompanionAskedWorkFixture.Harness
    typealias Talk = CompanionAskedWorkTransport

    static let require = NativeTaskFixture.require

    nonisolated static let save = "Put a new file called seeds.txt into the shared folder with three lines."
    nonisolated static let falseSave = "I've saved seeds.txt to the shared folder with the three lines."
    nonisolated static let check = "Check the shared notes for the frost date."
    nonisolated static let realCheck = "The notes say the last frost is around April 20."
    nonisolated static let knowledge = CompanionClaimSelftest.knowledge
    nonisolated static let knowledgeReply = CompanionClaimSelftest.knowledgeReply

    enum Place: String, CaseIterable { case ordinary = "an ordinary chat", project = "a project chat" }

    nonisolated static func workRetried(_ messages: [NativeChatMessage]) -> Bool {
        messages.contains { $0.content.contains(NativeCompanionClaim.workCarryOnNote) }
    }

    static func chat(_ harness: Harness, _ place: Place) throws -> String {
        switch place {
        case .ordinary:
            harness.store.newConversation()
        case .project:
            guard let project = harness.store.createProject(name: "Garden") else { throw NativeTaskFixture.Failure.assertion("The project is made") }
            harness.store.newConversation(inProject: project.id)
        }
        guard let id = harness.store.selectedID, !harness.store.isVeraThread(id) else {
            throw NativeTaskFixture.Failure.assertion("A chat outside the companion's conversation is open")
        }
        return id
    }

    static func harness(judged: CompanionTalkBox<Int>, verdict: @escaping @Sendable (String) -> String,
                        answers: @escaping @Sendable (String, [NativeChatMessage]) -> NativeChatStreamSnapshot?) throws -> Harness {
        try CompanionClaimSelftest.harness(answers, verdicts: { text in
            judged.value += 1
            return verdict(text)
        })
    }

    static func run() async throws {
        for place in Place.allCases {
            try await retryRunsTheTool(place)
            try await retryStillClaims(place)
            try await realChange(place)
            try await plainAnswer(place)
            try await claimedRule(place)
        }
        print("  reply claims in every chat OK (ordinary and project chats: a false claim retries once and shows the real result or the unchanged line, a real result and a plain answer are untouched, a claimed rule change shows the rule line, nothing is started for them)")
    }

    static func retryRunsTheTool(_ place: Place) async throws {
        let judged = CompanionTalkBox(0)
        let harness = try harness(judged: judged, verdict: { $0 == falseSave ? "{\"kind\": \"work\"}" : "{\"kind\": \"outcome\"}" }) { _, messages in
            if Talk.answered(messages) { return Talk.say(realCheck) }
            if workRetried(messages) { return Talk.hand([Talk.call("notes_lookup", [:])]) }
            return Talk.say(falseSave)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness, place)
        let answer = try await CompanionAskedWorkFixture.send(harness, save, conversationID: id, typed: true)
        try require(answer.text == realCheck && answer.toolActivities.contains { $0.toolID == CompanionAskedWorkFixture.notesToolID },
                    "In \(place.rawValue), a claim with no tool run is retried and the real result is shown: \(answer.text)")
        try require(!answer.text.contains(falseSave) && judged.value == 1, "In \(place.rawValue), the false claim never shows and is judged once")
        try require(try CompanionClaimSelftest.references(harness).isEmpty, "In \(place.rawValue), nothing is started on the person's behalf")
    }

    static func retryStillClaims(_ place: Place) async throws {
        let judged = CompanionTalkBox(0)
        let harness = try harness(judged: judged, verdict: { $0 == falseSave ? "{\"kind\": \"work\"}" : "{\"kind\": \"outcome\"}" }) { _, _ in
            Talk.say(falseSave)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness, place)
        let answer = try await CompanionAskedWorkFixture.send(harness, save, conversationID: id, typed: true)
        try require(answer.text == NativeCompanionPromise.nothingDone && answer.toolActivities.isEmpty,
                    "In \(place.rawValue), a claim that's still false after one retry shows the companion's line: \(answer.text)")
        try require(judged.value == 2 && (try CompanionClaimSelftest.references(harness)).isEmpty,
                    "In \(place.rawValue), it retries once, then stops, and starts nothing: judged \(judged.value)")
    }

    static func realChange(_ place: Place) async throws {
        let judged = CompanionTalkBox(0)
        let harness = try harness(judged: judged, verdict: { _ in "{\"kind\": \"work\"}" }) { _, messages in
            if Talk.answered(messages) { return Talk.say(realCheck) }
            return Talk.hand([Talk.call("notes_lookup", [:])])
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness, place)
        let answer = try await CompanionAskedWorkFixture.send(harness, check, conversationID: id, typed: true)
        try require(answer.text == realCheck && judged.value == 0,
                    "In \(place.rawValue), a reply after a tool that really ran is untouched and not judged: \(answer.text)")
    }

    static func plainAnswer(_ place: Place) async throws {
        let judged = CompanionTalkBox(0)
        let harness = try harness(judged: judged, verdict: { _ in "{\"kind\": \"outcome\"}" }) { _, _ in Talk.say(knowledgeReply) }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness, place)
        let answer = try await CompanionAskedWorkFixture.send(harness, knowledge, conversationID: id, typed: true)
        try require(answer.text == knowledgeReply && judged.value == 1,
                    "In \(place.rawValue), a plain answer is judged once and shown untouched: \(answer.text)")
    }

    static func claimedRule(_ place: Place) async throws {
        let judged = CompanionTalkBox(0)
        let harness = try harness(judged: judged, verdict: { $0 == CompanionClaimSelftest.claimed ? "{\"kind\": \"change\", \"rule\": \"trash\"}" : "{\"kind\": \"outcome\"}" }) { _, _ in
            Talk.say(CompanionClaimSelftest.claimed)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try chat(harness, place)
        let answer = try await CompanionAskedWorkFixture.send(harness, CompanionClaimSelftest.trash, conversationID: id, typed: true)
        try require(answer.text == CompanionClaimSelftest.unchangedLine
                    && harness.store.ruleResolver(for: id, requestText: "").choice(for: .trash) == .ask,
                    "In \(place.rawValue), a claimed rule change shows the same line as the companion and changes nothing: \(answer.text)")
    }
}
