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
        return lead == NativeCompanionClaim.judgePrompt
    }

    nonisolated static func reply(_ messages: [NativeChatMessage]) -> String {
        guard let asked = messages.last?.content, let start = asked.range(of: "The reply:\n<<<\n") else { return messages.last?.content ?? "" }
        return String(asked[start.upperBound...]).replacingOccurrences(of: "\n>>>", with: "")
    }

    static func harness(_ answers: @escaping @Sendable (String, [NativeChatMessage]) -> NativeChatStreamSnapshot?,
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
        try await changeRefusedOnRetry()
        try await changeDroppedOnRetry()
        try await changeUnmatchedOnRetry()
        try await changeCutOffOnRetry()
        try await changeNoOpOnRetry()
        try await changeStoppedOnRetry(reason: "Stopped.", "Stopped by the person")
        try await changeStoppedOnRetry(reason: tooLong, "Stopped at the time limit")
        try await changeStoppedAtSettlement(afterWrite: false, reason: "Stopped.")
        try await changeStoppedAtSettlement(afterWrite: false, reason: tooLong)
        try await changeStoppedAtSettlement(afterWrite: true, reason: "Stopped.")
        try await changeStoppedAtSettlement(afterWrite: true, reason: tooLong)
        try await changeFailsAtRetryStart()
        try await repeatedStart()
        try await twicePromised()
        try await knowledgeAnswer()
        try await nothingWanted()
        try await folderRoute()
        try folderNotePresent()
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

    static func changeRefusedOnRetry() async throws {
        let harness = try harness({ _, messages in
            if messages.first?.content == NativeRequestAuthorizer.systemPrompt { return Talk.say("{\"decision\": \"not_authorized\"}") }
            if Talk.answered(messages) { return Talk.say("Trash is now Not allowed.") }
            if retried(messages) {
                return Talk.hand([Talk.call(NativeCompanionProfileTools.name, ["action": .string("rule"), "category": .string("trash"), "value": .string("Not allowed")])])
            }
            return Talk.say(claimed)
        }, verdicts: { text in text == claimed ? "{\"kind\": \"change\", \"rule\": \"trash\"}" : "{\"kind\": \"outcome\"}" })
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, trash, typed: true)
        try require(answer.toolActivities.contains { $0.toolID == NativeCompanionProfileTools.toolID && $0.state == .failed },
                    "The extra turn tried the change and it was refused")
        try require(answer.text == unchangedLine && harness.store.ruleResolver(for: harness.threadID, requestText: "").choice(for: .trash) == .ask,
                    "When the extra turn's change is refused, a later success claim is still replaced: \(answer.text)")
    }

    static func changeUnmatchedOnRetry() async throws {
        let harness = try harness({ _, messages in
            if Talk.answered(messages) { return Talk.say("Trash is now Not allowed.") }
            if retried(messages) {
                let arguments = (try? NativeToolLoop.serializedResult(.object(["action": .string("rule"), "category": .string("trash"), "value": .string("Not allowed")]))) ?? "{}"
                let call = NativeChatToolCall(id: "same", name: NativeCompanionProfileTools.name, arguments: arguments)
                return Talk.hand([call, call])
            }
            if messages.contains(where: { $0.content.contains("could not be safely matched") }) { return Talk.say("Trash is now Not allowed.") }
            return Talk.say(claimed)
        }, verdicts: { text in text == claimed ? "{\"kind\": \"change\", \"rule\": \"trash\"}" : "{\"kind\": \"outcome\"}" })
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, trash, typed: true)
        try require(answer.text == unchangedLine && harness.store.ruleResolver(for: harness.threadID, requestText: "").choice(for: .trash) == .ask,
                    "When the extra turn's calls can't be run, the line still replaces any success claim: \(answer.text)")
    }

    static func changeCutOffOnRetry() async throws {
        let harness = try harness({ _, messages in
            retried(messages) ? Talk.say("Trash is now Not allowed.") : Talk.say(claimed)
        }, verdicts: { text in text == claimed ? "{\"kind\": \"change\", \"rule\": \"trash\"}" : "{\"kind\": \"outcome\"}" })
        defer { harness.store.conversationTurnLoop?.cancel() }
        harness.transport.failAfterStreaming { retried($0) }
        try require(harness.store.sendText(trash, conversationID: harness.threadID, fromComposer: true), "The message is accepted")
        var shown = ""
        try await NativeSessionFixture.eventually("The cut-off reply settles") {
            let saved = (try? harness.repository.messages(conversationID: harness.threadID)) ?? []
            guard let last = saved.last, last.role == .assistant, last.state != .streaming else { return false }
            shown = last.text
            return true
        }
        try require(shown.contains(unchangedLine) && !shown.contains("Trash is now Not allowed"),
                    "A retry that streams a success claim and then fails still shows the unchanged line: \(shown)")
    }

    static func changeNoOpOnRetry() async throws {
        let base = try harness({ _, _ in Talk.say("Okay.") }, verdicts: { _ in "{\"kind\": \"outcome\"}" })
        base.store.conversationTurnLoop?.cancel()
        guard let service = base.store.dotServiceOptions().first else { throw NativeTaskFixture.Failure.assertion("A service is offered") }
        let action = base.store.dotSelectedServices(base.store.dotServiceOptions()).contains(service.id) ? "connect" : "disconnect"
        let said = (action == "connect" ? "Use " : "Stop using ") + service.name + " here."
        let told = "I " + (action == "connect" ? "connected " : "disconnected ") + service.name + "."
        let harness = try harness({ _, messages in
            if messages.first?.content == NativeRequestAuthorizer.systemPrompt { return Talk.say("{\"decision\": \"authorized\"}") }
            if Talk.answered(messages) { return Talk.say(told) }
            if retried(messages) {
                return Talk.hand([Talk.call(NativeCompanionProfileTools.name, ["action": .string(action), "value": .string(service.name)])])
            }
            return Talk.say(told)
        }, verdicts: { text in text == told ? "{\"kind\": \"change\"}" : "{\"kind\": \"outcome\"}" })
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, said, typed: true)
        try require(answer.toolActivities.contains { $0.toolID == NativeCompanionProfileTools.toolID && $0.state == .succeeded },
                    "The extra turn's call ran and changed nothing: \(answer.toolActivities.map { $0.result ?? "" })")
        try require(answer.text == NativeCompanionClaim.unchanged(nil, choice: nil),
                    "A call that ran but changed nothing still ends with the unchanged line: \(answer.text)")
    }

    nonisolated static let tooLong = "This answer took too long and was stopped. You can ask a follow-up."

    static func changeStoppedOnRetry(reason: String, _ label: String) async throws {
        let harness = try harness({ _, messages in
            retried(messages) ? nil : Talk.say(claimed)
        }, verdicts: { text in text == claimed ? "{\"kind\": \"change\", \"rule\": \"trash\"}" : "{\"kind\": \"outcome\"}" })
        defer { harness.store.conversationTurnLoop?.cancel() }
        try require(harness.store.sendText(trash, conversationID: harness.threadID, fromComposer: true), "The message is accepted")
        try await NativeSessionFixture.eventually("The extra turn is waiting on the model") { harness.transport.holding }
        guard let reply = harness.store.conversations.first(where: { $0.id == harness.threadID })?.messages.last, reply.role == Message.Role.assistant else {
            throw NativeTaskFixture.Failure.assertion("The reply is on screen")
        }
        try require(reply.text.isEmpty, "\(label): during the extra turn the screen shows neither the claim nor the line: \(reply.text)")
        try await NativeSessionFixture.eventually("\(label): the claim is gone from storage") {
            (try? harness.repository.messages(conversationID: harness.threadID))?.last?.text == unchangedLine
        }
        harness.store.stopAnswer(reply.id, reason: reason)
        let saved = try harness.repository.messages(conversationID: harness.threadID).last
        let shown = harness.store.conversations.first(where: { $0.id == harness.threadID })?.messages.last
        let ended: Bool = saved?.state == MessageState.interrupted
        try require(saved?.text == unchangedLine && shown?.text == unchangedLine && ended,
                    "\(label): the turn ends with the line saved and shown: \(saved?.text ?? "none")")
    }

    static func changeStoppedAtSettlement(afterWrite: Bool, reason: String) async throws {
        let harness = try harness({ _, messages in
            if messages.first?.content == NativeRequestAuthorizer.systemPrompt { return Talk.say("{\"decision\": \"authorized\"}") }
            if Talk.answered(messages) { return Talk.say("Trash is now Not allowed.") }
            if retried(messages) {
                return Talk.hand([Talk.call(NativeCompanionProfileTools.name, ["action": .string("rule"), "category": .string("trash"), "value": .string("Not allowed")])])
            }
            return Talk.say(claimed)
        }, verdicts: { text in text == claimed ? "{\"kind\": \"change\", \"rule\": \"trash\"}" : "{\"kind\": \"outcome\"}" })
        defer {
            harness.store.companionChangeSettled = nil
            harness.store.conversationTurnLoop?.cancel()
        }
        var stopped: UUID?
        var before: Message?
        var checkpoint: String?
        var settling: String?
        var retriedBeforeStop = false
        var running: Task<Void, Never>?
        harness.store.companionChangeSettled = { turn, line in
            guard (line == nil) == afterWrite, stopped == nil else { return }
            before = harness.store.conversations.first(where: { $0.id == harness.threadID })?.messages.last
            checkpoint = harness.store.turnExecutions[turn.id]?.pendingCheckpoint?.message.text
            settling = harness.store.turnExecutions[turn.id]?.settlesTo
            retriedBeforeStop = harness.transport.records.contains { retried($0.messages) }
            running = harness.store.turnExecutions[turn.id]?.task
            harness.store.stopAnswer(turn.assistantMessageID, reason: reason)
            stopped = turn.assistantMessageID
        }
        try require(harness.store.sendText(trash, conversationID: harness.threadID, fromComposer: true), "The message is accepted")
        try await NativeSessionFixture.eventually("The reply stops at the settlement boundary") { stopped != nil }
        await running?.value
        let saved = try harness.repository.messages(conversationID: harness.threadID).last
        let shown = harness.store.conversations.first(where: { $0.id == harness.threadID })?.messages.last
        try require(before?.text.isEmpty == true && saved?.id == stopped && shown?.id == stopped,
                    "The claim is hidden at the boundary and the same reply is saved and shown")
        try require(saved?.state == .interrupted && shown?.state == .interrupted && saved?.failure == shown?.failure
                    && saved?.failure?.hasPrefix(reason) == true,
                    "The reply stops with the requested reason: \(reason)")
        let storedRules = try harness.repository.listConversations().first(where: { $0.id == harness.threadID })?.rules
        let choice = harness.store.ruleResolver(for: harness.threadID, requestText: "").choice(for: .trash)
        if afterWrite {
            try require(retriedBeforeStop && settling == nil && checkpoint == before?.text,
                        "The committed write clears settlement and replaces the queued checkpoint")
            try require(before?.toolActivities.contains(where: { $0.result != nil || $0.state == .succeeded }) == false,
                        "Stop runs before the successful result is consumed")
            try require(saved?.text == before?.text && shown?.text == before?.text && saved?.text.contains("Nothing was changed") == false,
                        "A committed change keeps the displayed reply instead of the unchanged line")
            try require(choice == .handOff && storedRules?.choices[.trash] == .handOff,
                        "The rule changed on screen and in storage before Stop")
        } else {
            try require(!retriedBeforeStop && settling == unchangedLine && checkpoint == unchangedLine,
                        "Settlement hides the claim and queues the line before the retry can stream")
            try require(saved?.text == unchangedLine && shown?.text == unchangedLine && choice == .ask,
                        "Stop before any retry snapshot saves and shows the unchanged line")
        }
    }

    static func changeFailsAtRetryStart() async throws {
        let harness = try harness({ _, messages in
            retried(messages) ? Talk.say("") : Talk.say(claimed)
        }, verdicts: { text in text == claimed ? "{\"kind\": \"change\", \"rule\": \"trash\"}" : "{\"kind\": \"outcome\"}" })
        defer { harness.store.conversationTurnLoop?.cancel() }
        harness.transport.failAfterStreaming { retried($0) }
        try require(harness.store.sendText(trash, conversationID: harness.threadID, fromComposer: true), "The message is accepted")
        var saved: Message?
        try await NativeSessionFixture.eventually("The failed extra turn settles") {
            let last = (try? harness.repository.messages(conversationID: harness.threadID))?.last
            guard let last, last.role == Message.Role.assistant, last.state == MessageState.interrupted else { return false }
            saved = last
            return true
        }
        try require(saved?.text == unchangedLine, "A failure as the extra turn starts ends with the line saved: \(saved?.text ?? "none")")
    }

    static func changeDroppedOnRetry() async throws {
        let harness = try harness({ _, messages in
            retried(messages) ? Talk.say("Okay.") : Talk.say(claimed)
        }, verdicts: { text in text == claimed ? "{\"kind\": \"change\", \"rule\": \"trash\"}" : "{\"kind\": \"promise\"}" })
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, trash, typed: true)
        try require(answer.text == unchangedLine && (try references(harness)).isEmpty,
                    "When the extra turn changes nothing, the line shows whatever that reply says: \(answer.text)")
    }

    static func repeatedStart() async throws {
        let harness = try harness({ user, messages in
            if messages.filter({ $0.role == "tool" }).count == 1 { return Talk.hand([Talk.general(research)]) }
            if Talk.answered(messages) { return Talk.say("I've started looking into that.") }
            return Talk.say(user == research ? madeUp : "Okay.")
        }, verdicts: { text in text == madeUp ? "{\"kind\": \"work\"}" : "{\"kind\": \"outcome\"}" })
        defer { harness.store.conversationTurnLoop?.cancel() }
        _ = try await CompanionAskedWorkFixture.send(harness, research, typed: true)
        let later = harness.transport.records.filter { record in record.messages.contains { $0.role == "tool" } }
        try require(!later.isEmpty && later.allSatisfy { !$0.tools.contains { $0.name == NativeTaskTools.toolName } },
                    "Once the app has started the work, the start tool isn't offered again in that turn")
        try require((try references(harness)).count == 1, "A repeated start after the app's start saves nothing more")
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
        }, verdicts: { text in text == promised ? "{\"kind\": \"promise\"}" : "{\"kind\": \"outcome\"}" })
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

    static func folderNotePresent() throws {
        let notes = NativeFolderTools.accessNotes(enabledIDs: [], grants: [], companionThread: true)
        let prompt = NativeContextAssembler.assemble(NativeContextInput(persona: "Persona", timestamp: Date(), timeZone: .current,
                                                                       companionThread: true, unavailableNotes: notes)).prompt
        try require(prompt.contains(NativeFolderTools.noFolderCompanion),
                    "With no folder shared, the companion's prompt carries the whole no-folder note")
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
