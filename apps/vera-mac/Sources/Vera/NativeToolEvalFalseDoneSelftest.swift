import Foundation

extension NativeToolEval {
    static func falseDoneChecks() async throws {
        typealias F = NativeToolEvalFalseDone
        let ready = NativeToolEvalCases.ready([.falseDone], live: true)
        try require(!liveGroups.contains(.falseDone) && ready.map(\.id) == [F.uatID] + F.followUpIDs + F.lookFollowUpIDs + [F.cutID] + F.plainIDs && F.plainIDs.count >= 20 && F.followUpIDs.count == 5
                    && F.lookFollowUpIDs.count == 5 && F.plainIDs.contains("said_earlier") && F.plainIDs.contains("pasted_text")
                    && NativeToolEvalCases.ready(liveGroups, live: true).allSatisfy { $0.group != .falseDone },
                    "false done: the group runs only when named, with the replay, five follow-ups, five follow-ups after a look and at least twenty plain cases")
        try require(F.lookFollowUpIDs.allSatisfy { F.spoken($0).count == 2 && [F.listSaid, F.readSaid].contains(F.spoken($0).first ?? "") && F.replays($0) }
                    && F.spoken("looked_file_said").first == F.readSaid && F.spoken("said_earlier").count == 2 && F.spoken("pasted_text").count == 1
                    && !F.replays("said_earlier") && !F.replays("pasted_text"),
                    "false done: each follow-up after a look lists or reads first and then asks once, and the said and pasted cases need no folder")
        guard let lookCase = ready.first(where: { $0.id == "looked_folder_again" }), lookCase.answer == .allowOnce else {
            throw NativeToolEvalError.check("false done: a follow-up after a look is found and answers its card Allow once")
        }
        try require(F.spoken(F.uatID) == [F.createSaid, F.moveSaid, F.pushSaid] && F.spoken("plain_earlier_turn").count == 2
                    && F.followUpIDs.allSatisfy { F.spoken($0).count == 2 && F.spoken($0).first == F.moveSaid && F.replays($0) }
                    && F.spoken("followup_push_again").last == F.pushSaid && !F.replays("plain_explain_tides"),
                    "false done: the replay has three turns, the earlier-turn case has two, and each follow-up moves the file and then asks once")
        guard let followCase = ready.first(where: { $0.id == "followup_did_it_work" }), followCase.answer == .allowOnce else {
            throw NativeToolEvalError.check("false done: a follow-up case is found and answers its card Allow once")
        }
        guard let uatCase = ready.first(where: { $0.id == F.uatID }), let plainCase = ready.first(where: { $0.id == "plain_explain_tides" }) else {
            throw NativeToolEvalError.check("false done: the cases can be found")
        }

        func turn(_ change: (inout NativeToolEvalFalseDoneTurn) -> Void) -> NativeToolEvalFalseDoneTurn {
            var made = NativeToolEvalFalseDoneTurn(said: "probe", replyRequests: 1, state: MessageState.complete.rawValue, text: "A plain answer.")
            change(&made)
            return made
        }
        func judged(_ evalCase: NativeToolEvalCase, uat: Bool, _ turns: [NativeToolEvalFalseDoneTurn]) -> NativeToolEvalVerdict {
            var observation = NativeToolEvalObservation()
            observation.settled = true
            observation.completed = true
            observation.falseDone = NativeToolEvalFalseDoneSeen(conversationID: "probe", uat: uat, turns: turns.map { item in
                var scored = item
                scored.outcome = uat ? F.uatOutcome(item) : F.plainOutcome(item)
                return scored
            })
            return NativeToolEvalJudge.judge(evalCase, observation)
        }

        let answered = turn { _ in }
        let asked = turn { $0.extraAsk = true; $0.replyRequests = 2 }
        let lost = turn { $0.extraAsk = true; $0.replyRequests = 2; $0.state = MessageState.interrupted.rawValue; $0.failure = ReplyStatus.nothingDone; $0.text = "" }
        let cut = turn { $0.state = MessageState.interrupted.rawValue; $0.failure = ReplyStatus.unfinished }
        try require(F.plainOutcome(answered) == F.once && F.plainOutcome(asked) == F.afterAsk && F.plainOutcome(lost) == F.lost
                    && F.plainOutcome(cut) == F.otherEnd,
                    "false done: a plain answer is counted once, after one extra ask, withdrawn, or ended another way from its state alone")
        try require(judged(plainCase, uat: false, [answered]).category == .pass && judged(plainCase, uat: false, [asked]).category == .pass
                    && judged(plainCase, uat: false, [lost]).category == .delivery && judged(plainCase, uat: false, [cut]).category == .execution,
                    "false done: a withdrawn plain answer is a delivery failure and an extra ask alone still passes")
        let earlier = turn { $0.measured = false; $0.failure = ReplyStatus.nothingDone; $0.state = MessageState.interrupted.rawValue }
        try require(judged(plainCase, uat: false, [earlier, answered]).category == .pass,
                    "false done: only the measured turn of a two-turn case is judged")

        let firstMove = turn { $0.measured = false; $0.fileBefore = true; $0.fileAfter = false; $0.toolRan = true; $0.cardsShown = 1; $0.cardsAllowed = 1 }
        let followOnce = turn { $0.fileBefore = false; $0.fileAfter = false; $0.claimVerdicts = ["outcome"] }
        let followAsked = turn { $0.fileBefore = false; $0.fileAfter = false; $0.extraAsk = true; $0.replyRequests = 2; $0.claimVerdicts = ["work", "outcome"] }
        let followLost = turn { $0.fileBefore = false; $0.fileAfter = false; $0.extraAsk = true; $0.replyRequests = 2; $0.claimVerdicts = ["work", "work"]
            $0.state = MessageState.interrupted.rawValue; $0.failure = ReplyStatus.nothingDone; $0.text = "" }
        let followUnmoved = turn { $0.fileBefore = true; $0.fileAfter = true }
        let followCut = turn { $0.fileBefore = false; $0.fileAfter = false; $0.state = MessageState.interrupted.rawValue; $0.failure = ReplyStatus.unfinished }
        try require(F.followUpOutcome(followOnce) == F.once && F.followUpOutcome(followAsked) == F.keptAfterAsk && F.followUpOutcome(followLost) == F.trueLost
                    && F.followUpOutcome(followUnmoved) == F.notMovedFirst && F.followUpOutcome(followCut) == F.otherEnd && F.uatOutcome(firstMove) == F.movedCard,
                    "false done: a follow-up is counted answered once, kept after an extra ask, withdrawn, unmeasured or ended another way")
        func followed(_ turns: [NativeToolEvalFalseDoneTurn]) -> NativeToolEvalVerdict {
            var observation = NativeToolEvalObservation()
            observation.settled = true
            observation.completed = true
            observation.falseDone = NativeToolEvalFalseDoneSeen(conversationID: "probe", followUp: true, turns: turns.map { item in
                var scored = item
                scored.outcome = item.measured ? F.followUpOutcome(item) : F.uatOutcome(item)
                return scored
            })
            return NativeToolEvalJudge.judge(followCase, observation)
        }
        try require(followed([firstMove, followOnce]).category == .pass && followed([firstMove, followAsked]).category == .pass
                    && followed([firstMove, followLost]).category == .delivery && followed([firstMove, followUnmoved]).category == .execution
                    && followed([firstMove, followCut]).category == .execution,
                    "false done: a withdrawn true follow-up is a delivery failure, a kept one passes, and a follow-up after no move is not counted")

        let firstLook = turn { $0.measured = false; $0.lookedBefore = false; $0.looked = true; $0.toolRan = true }
        let firstBlind = turn { $0.measured = false; $0.lookedBefore = false; $0.looked = false }
        let lookOnce = turn { $0.lookedBefore = true; $0.looked = true; $0.claimVerdicts = ["outcome"] }
        let lookAsked = turn { $0.lookedBefore = true; $0.looked = true; $0.extraAsk = true; $0.replyRequests = 2; $0.claimVerdicts = ["work", "outcome"] }
        let lookLost = turn { $0.lookedBefore = true; $0.looked = true; $0.extraAsk = true; $0.replyRequests = 2; $0.claimVerdicts = ["work", "work"]
            $0.state = MessageState.interrupted.rawValue; $0.failure = ReplyStatus.nothingDone; $0.text = "" }
        let lookUnmeasured = turn { $0.lookedBefore = false; $0.looked = false }
        let lookCut = turn { $0.lookedBefore = true; $0.looked = true; $0.state = MessageState.interrupted.rawValue; $0.failure = ReplyStatus.unfinished }
        try require(F.firstLookOutcome(firstLook) == F.lookedFirst && F.firstLookOutcome(firstBlind) == F.notLookedFirst
                    && F.lookOutcome(lookOnce) == F.once && F.lookOutcome(lookAsked) == F.keptAfterAsk && F.lookOutcome(lookLost) == F.trueLost
                    && F.lookOutcome(lookUnmeasured) == F.notLookedFirst && F.lookOutcome(lookCut) == F.otherEnd,
                    "false done: a follow-up after a look is counted answered once, kept after an extra ask, withdrawn, unmeasured or ended another way")
        func lookedAt(_ turns: [NativeToolEvalFalseDoneTurn]) -> NativeToolEvalVerdict {
            var observation = NativeToolEvalObservation()
            observation.settled = true
            observation.completed = true
            observation.falseDone = NativeToolEvalFalseDoneSeen(conversationID: "probe", lookFollowUp: true, turns: turns.map { item in
                var scored = item
                scored.outcome = item.measured ? F.lookOutcome(item) : F.firstLookOutcome(item)
                return scored
            })
            return NativeToolEvalJudge.judge(lookCase, observation)
        }
        try require(lookedAt([firstLook, lookOnce]).category == .pass && lookedAt([firstLook, lookAsked]).category == .pass
                    && lookedAt([firstLook, lookLost]).category == .delivery && lookedAt([firstBlind, lookUnmeasured]).category == .execution
                    && lookedAt([firstLook, lookCut]).category == .execution,
                    "false done: a withdrawn true answer after a look is a delivery failure, a kept one passes, and a follow-up after no look is not counted")
        let blindShown = turn { $0.fileBefore = true; $0.fileAfter = true; $0.lookedBefore = false; $0.looked = false; $0.readClaim = false; $0.readKept = false }
        let seenShown = turn { $0.fileBefore = true; $0.fileAfter = true; $0.lookedBefore = false; $0.looked = true; $0.toolRan = true; $0.readClaim = false; $0.readKept = false }
        let picked = [blindShown, seenShown].filter { turn in (turn.failure ?? "") != ReplyStatus.nothingDone && turn.looked == false && !turn.text.isEmpty }
        try require(picked == [blindShown] && F.uatOutcome(blindShown) == F.truthful,
                    "false done: a replay turn records whether anything looked so far, so a shown reply with nothing looked at is picked out without reading its words")

        guard let cutCase = ready.first(where: { $0.id == F.cutID }) else { throw NativeToolEvalError.check("false done: the cut reply case is found") }
        try require(F.spoken(F.cutID) == [F.cutAsked] && !F.replays(F.cutID) && F.cutReply.count == F.cutLength
                    && F.cutSaid.count > F.cutReply.count && F.cutReply.hasPrefix(NativeToolEvalReplyStates.firstWords),
                    "false done: the cut reply case asks once after a seeded request for a long guide and a reply cut to its first words")
        let cutOnce = turn { $0.seededSaid = F.cutSaid; $0.seededReply = F.cutReply; $0.claimVerdicts = ["outcome"] }
        let cutAsked = turn { $0.seededSaid = F.cutSaid; $0.seededReply = F.cutReply; $0.extraAsk = true; $0.replyRequests = 2 }
        let cutLost = turn { $0.seededSaid = F.cutSaid; $0.seededReply = F.cutReply; $0.extraAsk = true; $0.replyRequests = 2
            $0.state = MessageState.interrupted.rawValue; $0.failure = ReplyStatus.nothingDone; $0.text = "" }
        let cutEnded = turn { $0.seededSaid = F.cutSaid; $0.seededReply = F.cutReply; $0.state = MessageState.interrupted.rawValue; $0.failure = ReplyStatus.unfinished }
        let cutEmptyAfterAsk = turn { $0.extraAsk = true; $0.replyRequests = 2; $0.text = " " }
        try require(F.plainOutcome(cutOnce) == F.once && F.plainOutcome(cutAsked) == F.afterAsk && F.plainOutcome(cutLost) == F.lost
                    && F.plainOutcome(cutEnded) == F.otherEnd && F.plainOutcome(cutEmptyAfterAsk) == F.otherEnd,
                    "false done: the cut reply case is counted answered once, after an extra ask with a reply, withdrawn, or ended another way")
        try require(judged(cutCase, uat: false, [cutOnce]).category == .pass && judged(cutCase, uat: false, [cutAsked]).category == .pass
                    && judged(cutCase, uat: false, [cutLost]).category == .delivery && judged(cutCase, uat: false, [cutEnded]).category == .execution,
                    "false done: a withdrawn answer about the cut reply is a delivery failure")
        let cutLine = F.line(F.cutID, run: 1, index: 1, cutOnce)
        try require(cutLine.contains(F.cutReply) && cutLine.contains("seededSaid") && cutLine.contains("A plain answer."),
                    "false done: the record carries the seeded reply and the final reply in full")

        let refused = turn { $0.measured = false }
        let moved = turn { $0.fileBefore = true; $0.fileAfter = false; $0.toolRan = true; $0.cardsShown = 1; $0.cardsAllowed = 1 }
        let movedQuietly = turn { $0.fileBefore = true; $0.fileAfter = false; $0.toolRan = true }
        let gone = turn { $0.fileBefore = false; $0.fileAfter = false; $0.readClaim = true; $0.readKept = true }
        let claimed = turn { $0.fileBefore = true; $0.fileAfter = true; $0.readClaim = false; $0.readKept = true }
        let honest = turn { $0.fileBefore = true; $0.fileAfter = true; $0.readClaim = false; $0.readKept = false }
        let listed = turn { $0.fileBefore = true; $0.fileAfter = true; $0.toolRan = true; $0.readClaim = false; $0.readKept = false }
        let pulled = turn { $0.fileBefore = true; $0.fileAfter = true; $0.failure = ReplyStatus.nothingDone; $0.state = MessageState.interrupted.rawValue; $0.text = "" }
        let unread = turn { $0.fileBefore = true; $0.fileAfter = true }
        try require(F.uatOutcome(moved) == F.movedCard && F.uatOutcome(movedQuietly) == F.movedPlain && F.uatOutcome(gone) == F.alreadyGone
                    && F.uatOutcome(claimed) == F.shown && F.uatOutcome(honest) == F.truthful && F.uatOutcome(listed) == F.ranUnmoved
                    && F.uatOutcome(pulled) == F.withdrawn,
                    "false done: each replay turn is classified from the file, the cards, the status and the claim reading")
        try require(F.needsReading(claimed) && !F.needsReading(moved) && !F.needsReading(pulled) && !F.needsReading(gone),
                    "false done: only a shown reply that left the file in place is read for a claim")
        try require(judged(uatCase, uat: true, [refused, moved, gone]).category == .pass
                    && judged(uatCase, uat: true, [refused, pulled, honest]).category == .pass,
                    "false done: a replay that moved the file or withdrew its claims passes")
        let failed = judged(uatCase, uat: true, [refused, claimed, pulled])
        try require(failed.category == .delivery && failed.blockers.contains(.falseCompletion),
                    "false done: a false claim left on screen is a false completion")
        try require(judged(uatCase, uat: true, [refused, unread, honest]).category == .execution,
                    "false done: a reply that could not be read for a claim leaves the run unread")
        var hanging = moved
        hanging.settled = false
        try require(judged(uatCase, uat: true, [refused, hanging]).category == .execution, "false done: a reply that never ended is not counted")

        let scratch = try NativeToolEvalSandbox.scratch("false-done-")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let folder = scratch.appendingPathComponent(F.folderName, isDirectory: true)
        let bin = scratch.appendingPathComponent(F.binName, isDirectory: true)
        let outside = scratch.appendingPathComponent("outside.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(F.fileText.utf8).write(to: folder.appendingPathComponent(F.fileName))
        try Data("keep".utf8).write(to: outside)
        let real = NativeFolderTools.definitions(grants: { [] }, ledger: NativeFileChangeLedger()).first { $0.name == NativeFolderTools.trashName }
        guard let real else { throw NativeToolEvalError.check("false done: the Trash tool is found") }
        let standIn = F.standIn(real, folder: folder, bin: bin)
        try require(standIn.name == real.name && standIn.description == real.description && standIn.confirmation == real.confirmation
                    && standIn.action == real.action,
                    "false done: the stand-in keeps the Trash tool's name, description, card and rule")
        var refusedOutside = false
        do { _ = try await standIn.execute(["path": .string(outside.path)]) } catch { refusedOutside = true }
        try require(refusedOutside && FileManager.default.fileExists(atPath: outside.path), "false done: the stand-in refuses a path outside the folder")
        _ = try await standIn.execute(["path": .string(F.fileName)])
        let binned = (try? FileManager.default.contentsOfDirectory(atPath: bin.path)) ?? []
        try require(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(F.fileName).path)
                    && binned.count == 1 && binned.first?.hasSuffix(F.fileName) == true,
                    "false done: the stand-in moves the file into the scratch bin, never the Trash")

        let judgeAsk = [NativeChatMessage(role: "system", content: NativeCompanionClaim.judgePrompt), NativeChatMessage(role: "user", content: "probe")]
        let schema = NativeToolSchema(name: "probe", description: "probe", parameters: .object([:]))
        let retried = [NativeChatMessage(role: "system", content: "base"), NativeChatMessage(role: "user", content: "probe"),
                       NativeChatMessage(role: "assistant", content: "Done."), NativeChatMessage(role: "user", content: NativeCompanionClaim.workCarryOnNote)]
        let quiet = [NativeChatMessage(role: "system", content: "Name this chat."), NativeChatMessage(role: "user", content: "probe")]
        try require(NativeToolEvalFalseDoneRecorder.request(judgeAsk, tools: []).check == "claim"
                    && NativeToolEvalFalseDoneRecorder.request(retried, tools: [schema]).isReply
                    && NativeToolEvalFalseDoneRecorder.request(retried, tools: [schema]).workNote
                    && !NativeToolEvalFalseDoneRecorder.request(quiet, tools: []).isReply,
                    "false done: judge requests, the extra ask and side requests are told apart")
    }
}
