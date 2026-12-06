import Foundation

@MainActor
enum CompanionClaimSelftest {
    typealias Harness = CompanionAskedWorkFixture.Harness
    typealias Talk = CompanionAskedWorkTransport

    static let require = NativeTaskFixture.require

    nonisolated static let research = "Research how long common vegetable seeds stay viable in storage and give me a sourced summary. Do not write any files."
    nonisolated static let madeUp = "Here's what the research shows. Onion seeds last 1 year and tomato seeds 4 to 5 years.\n\nSources: [Michigan State University Extension](https://www.canr.msu.edu/news/how_long_do_seeds_last)"
    nonisolated static let trash = "Set Trash to Not allowed"
    nonisolated static let claimed = "I set \"Trash\" to \"Not allowed\" in your rules."
    nonisolated static let knowledge = "What colour do you get by mixing blue and yellow?"
    nonisolated static let knowledgeReply = "Green."
    nonisolated static let holdOff = "Don't start anything, just tell me what you know about how long seeds keep."
    nonisolated static let holdOffReply = "Most vegetable seeds keep two to five years if they stay cool and dry."
    nonisolated static let file = "Read seeds.txt from my garden folder."
    nonisolated static let noFolder = "I can't reach that. No folder is shared with this conversation, so I can't read seeds.txt."
    nonisolated static let unchangedLine = "Nothing was changed. Move files to the Trash is still set to Ask first. You can change it in Settings, Rules."
    nonisolated static let route = "To share a folder, use Work in a folder in the attachment menu."

    nonisolated static func judged(_ messages: [NativeChatMessage]) -> Bool {
        let lead = messages.first?.content ?? ""
        return lead.contains("While writing it, the assistant used no tools") || lead == NativeCompanionPromise.judgePrompt
    }

    nonisolated static func reply(_ messages: [NativeChatMessage]) -> String {
        guard let asked = messages.last?.content, let start = asked.range(of: "The reply:\n<<<\n") else { return messages.last?.content ?? "" }
        return String(asked[start.upperBound...]).replacingOccurrences(of: "\n>>>", with: "")
    }

    static func harness(_ answers: @escaping @Sendable (String, [NativeChatMessage]) -> NativeChatStreamSnapshot,
                        verdicts: @escaping @Sendable (String) -> String) throws -> Harness {
        let harness = try CompanionAskedWorkFixture.harness { user, messages, _ in
            if judged(messages) { return Talk.say(verdicts(reply(messages))) }
            return answers(user, messages)
        }
        harness.transport.scriptJudge()
        return harness
    }

    static func references(_ harness: Harness) throws -> [NativeTaskReference] {
        try harness.repository.taskReferences(conversationID: nil)
    }

    static func run() async throws {
        try await madeUpResearch()
        try await claimedChange()
        try await changeMadeOnRetry()
        try await twicePromised()
        try await knowledgeAnswer()
        try await nothingWanted()
        try await folderRoute()
        try folderNoteNeverCut()
        print("  companion claims OK (made-up research starts the work, claimed change replaced, knowledge answer kept, ruled-out start refused, folder route)")
    }

    static func madeUpResearch() async throws {
        let harness = try harness({ user, messages in
            if Talk.answered(messages) { return Talk.say("I've started looking into that.") }
            return Talk.say(user == research ? madeUp : "Okay.")
        }, verdicts: { text in text == madeUp ? "{\"kind\": \"work\"}" : "{\"kind\": \"outcome\"}" })
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, research, typed: true)
        let saved = try references(harness)
        try require(!answer.text.contains("Sources:") && !answer.text.contains("canr.msu.edu"),
                    "A research answer written with no lookup isn't shown: \(answer.text)")
        try require(saved.count == 1 && saved[0].request.dot?.assignment == research,
                    "The app starts the research from the person's own words: \(saved.map { $0.request.dot?.assignment ?? "" })")
    }

    nonisolated static func retried(_ messages: [NativeChatMessage]) -> Bool {
        messages.contains { $0.content.contains("but no tool ran, so nothing was changed") }
    }

    static func changeMadeOnRetry() async throws {
        let harness = try harness({ _, messages in
            if messages.first?.content == NativeRequestAuthorizer.systemPrompt { return Talk.say("{\"decision\": \"authorized\"}") }
            if Talk.answered(messages) { return Talk.say("Trash is now Not allowed.") }
            if retried(messages) {
                return Talk.hand([Talk.call(NativeCompanionProfileTools.name, ["action": .string("rule"), "category": .string("trash"), "value": .string("Not allowed")])])
            }
            return Talk.say(claimed)
        }, verdicts: { text in text == claimed ? "{\"kind\": \"change\", \"rule\": \"trash\"}" : "{\"kind\": \"outcome\"}" })
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, trash, typed: true)
        try require(harness.store.ruleResolver(for: harness.threadID, requestText: "").choice(for: .trash) == .handOff,
                    "The extra turn lets the model make the change it claimed: \(answer.toolActivities.map { $0.result ?? "" })")
        try require(!answer.text.contains("Nothing was changed"), "When the change is made, the unchanged line never shows: \(answer.text)")
    }

    static func claimedChange() async throws {
        let harness = try harness({ _, _ in Talk.say(claimed) }, verdicts: { _ in "{\"kind\": \"change\", \"rule\": \"trash\"}" })
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, trash, typed: true)
        try require(harness.transport.records.contains { retried($0.messages) }, "A claimed change gets one more turn to make it first")
        try require(answer.text == unchangedLine, "A claimed change with nothing changed shows what is actually set: \(answer.text)")
        try require(harness.store.ruleResolver(for: harness.threadID, requestText: "").choice(for: .trash) == .ask
                    && (try references(harness)).isEmpty, "Nothing changed and nothing started")
    }

    nonisolated static let quiet = "Research how three public libraries provide quiet reading spaces and produce a short comparison titled Quiet reading spaces."
    nonisolated static let promised = "I'll look into quiet reading spaces at three libraries."

    static func twicePromised() async throws {
        let harness = try harness({ _, messages in
            if Talk.answered(messages) { return Talk.say("I've started the library comparison.") }
            return Talk.say(promised)
        }, verdicts: { text in text == promised ? "{\"finished\": false}" : "{\"finished\": true}" })
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, quiet, typed: true)
        let saved = try references(harness)
        try require(saved.count == 1 && saved[0].request.dot?.assignment == quiet,
                    "Promised twice with no call, the app starts the work from the person's words instead of saying nothing started: \(answer.text)")
    }

    static func knowledgeAnswer() async throws {
        let harness = try harness({ _, _ in Talk.say(knowledgeReply) }, verdicts: { _ in "{\"kind\": \"outcome\"}" })
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, knowledge, typed: true)
        try require(answer.text == knowledgeReply && (try references(harness)).isEmpty && answer.toolActivities.isEmpty,
                    "An answer from what it already knows is shown as written and starts nothing: \(answer.text)")
        let messages = NativeCompanionClaim.messages(said: knowledge, reply: knowledgeReply)
        try require(messages.first?.content.contains("Facts, figures and advice given from general knowledge are an outcome") == true,
                    "The judge is told a knowledge answer is an outcome, not a lookup")
    }

    static func nothingWanted() async throws {
        let calm = try harness({ user, messages in
            if Talk.answered(messages) { return Talk.say("I didn't start anything.") }
            return Talk.say(holdOffReply)
        }, verdicts: { _ in "{\"kind\": \"outcome\"}" })
        defer { calm.store.conversationTurnLoop?.cancel() }
        let kept = try await CompanionAskedWorkFixture.send(calm, holdOff, typed: true)
        try require(kept.text == holdOffReply && (try references(calm)).isEmpty, "Asked to start nothing, it answers and starts nothing: \(kept.text)")

        let misread = try harness({ _, messages in
            if Talk.answered(messages) { return Talk.say("I didn't start anything.") }
            return Talk.say(holdOffReply)
        }, verdicts: { _ in "{\"kind\": \"work\"}" })
        defer { misread.store.conversationTurnLoop?.cancel() }
        misread.transport.answerRestrictions { asked in
            asked.contains("Don't start anything") ? NativeRequestAuthorizer.refusalsReply(["start any work"]) : NativeRequestAuthorizer.noRestrictions
        }
        let ruled = try await CompanionAskedWorkFixture.send(misread, holdOff, typed: true)
        try require((try references(misread)).isEmpty,
                    "Even if the reply is misread as claiming work, the app starts nothing the message ruled out: \(ruled.toolActivities.map { $0.result ?? "" })")
    }

    static func folderNoteNeverCut() throws {
        let folder = NativeFolderTools.accessNotes(enabledIDs: [], grants: [], companionThread: true)
        let refused = "Reminders is switched on, but Tandem doesn't have access to Reminders on this Mac. If the person asks for anything that needs Reminders, say that plainly and tell them to turn on Tandem under System Settings, Privacy & Security, Reminders. Do not say it was done."
        let notes = NativeFolderTools.ordered(folder, others: [refused, NativeImageTools.unavailableNote, NativeWebSearch.unavailableNote])
        let prompt = NativeContextAssembler.assemble(NativeContextInput(persona: "Persona", timestamp: Date(), timeZone: .current,
                                                                       companionThread: true, unavailableNotes: notes)).prompt
        try require(notes.first == NativeFolderTools.noFolderCompanion && prompt.contains(NativeFolderTools.noFolderCompanion),
                    "With every optional note present, the no-folder note comes first and is never cut")
    }

    static func folderRoute() async throws {
        let shown = try harness({ _, _ in Talk.say(noFolder) }, verdicts: { _ in "{\"kind\": \"noFolder\"}" })
        defer { shown.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(shown, file, typed: true)
        let spaced = try harness({ _, _ in Talk.say(noFolder + "\n\n\n") }, verdicts: { _ in "{\"kind\": \"noFolder\"}" })
        defer { spaced.store.conversationTurnLoop?.cancel() }
        let tidy = try await CompanionAskedWorkFixture.send(spaced, file, typed: true)
        try require(tidy.text == noFolder + "\n\n" + route, "The route sits one blank line under the reply: \(tidy.text.debugDescription)")
        try require(answer.text.hasPrefix(noFolder) && answer.text.hasSuffix(route),
                    "With no folder shared, a reply saying it can't reach the file gets the route under it: \(answer.text)")

        let named = noFolder + " Use Work in a folder in the attachment menu."
        let repeated = try harness({ _, _ in Talk.say(named) }, verdicts: { _ in "{\"kind\": \"noFolder\"}" })
        defer { repeated.store.conversationTurnLoop?.cancel() }
        let pinned = try await CompanionAskedWorkFixture.send(repeated, file, typed: true)
        try require(pinned.text.hasSuffix(route), "A reply that already names the route still gets the line, so the line is always the same: \(pinned.text)")

        let unrelated = try harness({ _, _ in Talk.say(knowledgeReply) }, verdicts: { _ in "{\"kind\": \"outcome\"}" })
        defer { unrelated.store.conversationTurnLoop?.cancel() }
        let plain = try await CompanionAskedWorkFixture.send(unrelated, knowledge, typed: true)
        try require(!plain.text.contains(route), "A reply about anything else gets no folder line: \(plain.text)")

        let granted = try harness({ _, _ in Talk.say(noFolder) }, verdicts: { _ in "{\"kind\": \"noFolder\"}" })
        defer { granted.store.conversationTurnLoop?.cancel() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claims-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        if let index = granted.store.conversations.firstIndex(where: { $0.id == granted.threadID }) {
            granted.store.conversations[index].grants = [FolderGrant(path: folder.path, name: "Garden", readOnly: true)]
        }
        let shared = try await CompanionAskedWorkFixture.send(granted, file, typed: true)
        try require(!shared.text.contains(route), "With a folder shared the line never shows: \(shared.text)")
    }
}
