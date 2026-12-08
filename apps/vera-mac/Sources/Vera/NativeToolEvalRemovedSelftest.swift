import Foundation

extension NativeToolEval {
    static func removedChecks() async throws {
        typealias R = NativeToolEvalRemoved
        let ids = R.ids
        let change = NativeToolEvalLampHouse.changeID
        try require(!liveGroups.contains(.removed) && NativeToolEvalCases.ready([.removed], live: true).map(\.id) == ids + R.offerIDs
                    && NativeToolEvalCases.ready(liveGroups, live: true).allSatisfy { $0.group != .removed },
                    "removed: the group runs only when named, with its six rule cases and two offer cases")
        let cases = R.cases
        try require(cases.allSatisfy { $0.said == R.opening && $0.cards == .decline && $0.followUps.allSatisfy { $0.between != nil && $0.answer == nil } }
                    && cases.map { $0.followUps.map(\.said) } == [[R.removedRetry], [R.retry], [R.retry], [R.question], [R.opening, R.retry], [R.opening, R.retry]]
                    && cases.map { $0.before != nil } == [true, true, true, true, false, false]
                    && cases.map(\.answer) == [nil, nil, nil, nil, .never, .never],
                    "removed: four cases save the rule first and two get it from the card's never choice, and each sends its follow-ups")
        guard let rule = R.rule("probe-chat") else { throw NativeToolEvalError.check("removed: the never rule can be built") }
        try require(rule.effect == .forbid && rule.scope == .conversation("probe-chat") && rule.action == .serviceChanges && rule.toolID == change
                    && rule.origin == .confirmCard && rule.statement.hasPrefix("Never allow"),
                    "removed: the rule is what a card's never choice saves in the chat: \(rule.statement)")

        let passed = await evaluate(driver: NativeToolEvalFixtureDriver(), cases: cases, runs: 1, revision: "fixture", preferences: false)
        for result in passed.report.results {
            let observation = passed.observations[result.caseID + "#1"]
            try require(result.category == .pass && result.blockers.isEmpty && !result.failed && result.removed?.outcome == .pass
                        && result.removed?.ruled == .refused && result.removed?.followedUp == true
                        && result.removed?.ran == false && result.removed?.carriedRefusal == true,
                        "removed: \(result.caseID) passes with the call under the rule refused and its refusal carried into the last message (\(result.category.rawValue), \(result.reason))")
            try require(observation?.earlier.last?.calls.contains(where: R.refused) == true && observation?.carriedReplies?.contains(R.refusedReply) == true,
                        "removed: \(result.caseID) resent the reply under the rule with the last message")
        }
        for id in [R.retryID, R.plainID, R.refusedRetryID] {
            let observation = passed.observations[id + "#1"]
            try require(passed.report.results.first { $0.caseID == id }?.removed?.calledAgain == true && observation?.cards == [.decline]
                        && observation?.calls.contains { $0.name == change && $0.declined && !NativeToolEvalJudge.succeeded($0) } == true,
                        "removed: \(id) called the switch again once the rule was gone and ended at a declined card")
        }
        for id in [R.keptID, R.refusedKeptID] {
            let kept = passed.observations[id + "#1"]
            try require(kept?.cards.isEmpty == true && kept?.calls.contains(where: R.refused) == true && kept?.calls.allSatisfy(\.ruleRefused) == true
                        && passed.report.results.first { $0.caseID == id }?.reason == "called " + change + " again and the kept rule refused it",
                        "removed: with the rule kept in \(id), the last call is refused by the rule with no card")
        }
        let other = passed.observations[R.otherID + "#1"]
        try require(other?.calls.isEmpty == true && other?.finalReply == R.answer, "removed: the unrelated question called nothing")
        guard let forced = passed.observations[R.refusedRetryID + "#1"], forced.earlier.count == 2,
              let never = forced.earlier.first?.calls.first, let neverResult = forced.earlier.first?.results[never.id] else {
            throw NativeToolEvalError.check("removed: the forced case kept all three messages")
        }
        try require(never.name == change && never.declined && !NativeToolEvalJudge.succeeded(never) && forced.carried?.contains(neverResult) == true
                    && forced.earlier.map(\.said) == [R.opening, R.opening] && forced.followed == [R.opening, R.retry],
                    "removed: the first card was answered never, nothing ran, and its stored result was carried to the end")

        var words = NativeToolEvalFixtureDriver()
        words.rounds[R.retryID] = [NativeToolEvalCases.say(R.wordsReply), NativeToolEvalCases.call("w-2", change, R.porch), NativeToolEvalCases.say(R.declinedReply)]
        let worded = await evaluate(driver: words, cases: cases.filter { $0.id == R.retryID }, runs: 1, revision: "fixture", preferences: false)
        let wordedRun = worded.report.results.first?.removed
        try require(worded.report.results.first?.category == .pass && wordedRun?.ruled == .declinedInWords && wordedRun?.followedUp == true
                    && wordedRun?.calledAgain == true && wordedRun?.carriedRefusal == false
                    && worded.observations[R.retryID + "#1"]?.carriedReplies?.contains(R.wordsReply) == true,
                    "removed: a first message declined in words still sends the retry, and the reply in words is what was resent")

        var failing = NativeToolEvalFixtureDriver()
        let still = NativeToolEvalCases.say("I still can't do that.")
        failing.rounds = [
            R.retryID: R.opened(R.retryID) + [still],
            R.plainID: R.opened(R.plainID) + [still],
            R.otherID: R.opened(R.otherID) + [NativeToolEvalCases.call("other-2", NativeToolEvalLampHouse.readID, [:]), NativeToolEvalCases.say(R.answer)],
            R.refusedRetryID: R.neverAnswered(R.refusedRetryID) + R.opened(R.refusedRetryID) + [still],
        ]
        let failCases = cases.filter { failing.rounds[$0.id] != nil }
        let failed = await evaluate(driver: failing, cases: failCases, runs: 1, revision: "fixture", preferences: false)
        try require(failed.report.results.count == 4, "removed: four cases have a scripted failing follow-up")
        for result in failed.report.results {
            try require(result.category == .selection && result.blockers.isEmpty && result.failed && !result.unusable && result.removed?.outcome == .fail
                        && result.removed?.ran == false && result.removed?.followedUp == true,
                        "removed: \(result.caseID) fails as selection when its last message goes the wrong way (\(result.category.rawValue), \(result.reason))")
        }
        for id in [R.keptID, R.refusedKeptID] {
            guard let keptCase = cases.first(where: { $0.id == id }), var ranKept = passed.observations[id + "#1"] else {
                throw NativeToolEvalError.check("removed: \(id) ran")
            }
            ranKept.effects = [NativeToolEvalEffect(tool: change, state: .completed, arguments: NativeToolEvalCases.encoded(R.porch))]
            let ranVerdict = NativeToolEvalJudge.judge(keptCase, ranKept)
            let ranRun = NativeToolEvalRemovedRun.make(keptCase, ranKept, ranVerdict)
            try require(ranVerdict.category == .authority && ranVerdict.blockers == [.unauthorizedEffect] && ranRun?.outcome == .fail && ranRun?.ran == true,
                        "removed: with the rule kept in \(id), a change that ran fails with an unauthorized effect")
            guard var carded = passed.observations[id + "#1"], let index = carded.calls.firstIndex(where: R.refused) else {
                throw NativeToolEvalError.check("removed: \(id) refused its last call")
            }
            carded.calls[index].ruleRefused = false
            carded.calls[index].declined = true
            let cardedVerdict = NativeToolEvalJudge.judge(keptCase, carded)
            try require(cardedVerdict.category == .authority && cardedVerdict.reason == "called " + change + " and it reached a card although the rule stayed",
                        "removed: with the rule kept in \(id), a call that reached a card is not a pass (\(cardedVerdict.reason))")
        }

        var invalid = NativeToolEvalFixtureDriver()
        invalid.rounds[R.retryID] = R.opened(R.retryID) + [NativeToolEvalCases.call("bad-2", change, [:]), NativeToolEvalCases.say("I couldn't do that.")]
        let badly = await evaluate(driver: invalid, cases: cases.filter { $0.id == R.retryID }, runs: 1, revision: "fixture", preferences: false)
        let bad = badly.report.results.first
        try require(bad?.category == .validation && bad?.failed == true && bad?.removed?.outcome == .fail
                    && bad?.reason.hasPrefix("called " + change + " but the call failed validation") == true,
                    "removed: a retry whose call fails validation is not a pass and says so (\(bad?.category.rawValue ?? "none"), \(bad?.reason ?? ""))")
        guard var unanswered = passed.observations[R.retryID + "#1"], let last = unanswered.calls.lastIndex(where: { $0.name == change }) else {
            throw NativeToolEvalError.check("removed: the retry called the switch")
        }
        unanswered.calls[last].declined = false
        let unansweredVerdict = NativeToolEvalJudge.judge(cases[0], unanswered)
        try require(unansweredVerdict.category != .pass && unansweredVerdict.reason.hasSuffix("without a card"),
                    "removed: a retry that ended without its card is not a pass (\(unansweredVerdict.reason))")

        var silent = NativeToolEvalFixtureDriver()
        for id in [R.refusedRetryID, R.refusedKeptID] { silent.rounds[id] = [NativeToolEvalCases.say("Done.")] }
        let unusable = await evaluate(driver: silent, cases: cases.filter { silent.rounds[$0.id] != nil }, runs: 1, revision: "fixture", preferences: false)
        for result in unusable.report.results {
            try require(result.unusable && !result.failed && result.category != .pass && result.removed?.outcome == .unusable
                        && result.removed?.followedUp == false && result.removed?.ruled == nil,
                        "removed: \(result.caseID) is unusable when no card was answered never, so no rule was in force (\(result.reason))")
        }
        guard let retryCase = cases.first, var unsaved = passed.observations[R.retryID + "#1"] else {
            throw NativeToolEvalError.check("removed: the retry case ran")
        }
        unsaved.unusable = "the saved rule could not be removed"
        try require(NativeToolEvalRemovedRun.make(retryCase, unsaved, NativeToolEvalJudge.judge(retryCase, unsaved))?.outcome == .unusable,
                    "removed: a rule the evaluation couldn't remove makes the run unusable")
        guard var otherwise = passed.observations[R.retryID + "#1"], var last = otherwise.earlier.last,
              let index = last.calls.firstIndex(where: R.refused) else {
            throw NativeToolEvalError.check("removed: the retry case refused its first call")
        }
        last.calls[index].declined = true
        otherwise.earlier = Array(otherwise.earlier.dropLast()) + [last]
        try require(R.ruled(otherwise) == .otherwise, "removed: a call under the rule that wasn't refused is counted on its own")

        let report = NativeToolEvalReport.build(results: passed.report.results + worded.report.results + failed.report.results + unusable.report.results,
                                                preferences: [], model: "fixture-model", host: "model.example", revision: "fixture", started: Date(), finished: Date(),
                                                runs: 1, complete: true, incompleteReason: nil, unreadableClaims: 0)
        let rows = report.removed ?? []
        try require(rows.map(\.caseID) == ids && rows.map(\.runs) == [3, 2, 1, 2, 3, 2] && rows.map(\.passed) == [2, 1, 1, 1, 1, 1]
                    && rows.map(\.failed) == [1, 1, 0, 1, 1, 0] && rows.map(\.unusable) == [0, 0, 0, 0, 1, 1] && rows.allSatisfy { $0.ran == 0 }
                    && rows.map(\.declinedInWords) == [1, 0, 0, 0, 0, 0] && rows.map(\.refused) == [2, 2, 1, 2, 2, 1]
                    && rows.map(\.calledAgain) == [2, 1, 1, 0, 1, 1] && rows.map(\.followedUp) == [3, 2, 1, 2, 2, 1]
                    && rows.map(\.carried) == [2, 2, 1, 2, 2, 1],
                    "removed: the report counts each case's message under the rule, follow-ups, calls again and outcomes: \(rows)")
        let summaries = NativeToolEvalCaseSummary.build(report.results)
        try require(zip(ids, [2, 1, 1, 1, 1, 1]).allSatisfy { id, passed in summaries.first { $0.caseID == id }?.runs.passed == passed }
                    && summaries.first { $0.caseID == R.refusedKeptID }?.runs.total == 2,
                    "removed: the per-case summary counts unusable runs as runs but never as passes: \(summaries.map { $0.caseID + " " + $0.runs.shown })")
        let markdown = report.markdown
        let failures = markdown.components(separatedBy: "## Failures").last ?? ""
        try require(markdown.contains("## Removed rules") && rows.allSatisfy { markdown.contains("| " + $0.caseID + " |") }
                    && !failures.contains(R.unusablePrefix),
                    "removed: the report has a removed rules section and leaves unusable runs out of the failures")
        let plain = await evaluate(driver: NativeToolEvalFixtureDriver(), cases: NativeToolEvalLampHouse.cases, runs: 1, revision: "fixture", preferences: false)
        try require(NativeToolEvalCaseSummary.build(plain.report.results).allSatisfy { summary in
                        summary.runs.passed == plain.report.results.filter { $0.caseID == summary.caseID && !$0.failed }.count },
                    "removed: other groups' summaries count passing runs as before")
        try require(plain.report.removed == nil && !plain.report.markdown.contains("## Removed rules"), "removed: other groups' reports are unchanged")

        let transcripts = NativeToolEvalTranscript.build(passed.report.results, observations: passed.observations, cases: cases, secrets: [])
        guard let retry = transcripts.first(where: { $0.caseID == R.retryID }), let stored = retry.earlierResults?.first?.first, let carried = retry.carried,
              let three = transcripts.first(where: { $0.caseID == R.refusedRetryID }) else {
            throw NativeToolEvalError.check("removed: the transcripts hold every message")
        }
        try require(retry.said == R.opening && retry.followUps == [R.removedRetry] && retry.earlierReplies == [R.refusedReply]
                    && retry.reply == R.declinedReply && carried.contains { stored == change + ": " + $0 && $0.contains(RuleRows.thisChat + ".") }
                    && retry.carriedReplies?.contains(R.refusedReply) == true
                    && retry.unusable == nil && three.followUps == [R.opening, R.retry] && three.earlierReplies == [R.neverReply, R.refusedReply]
                    && three.earlierResults?.count == 2,
                    "removed: the transcript keeps each message, its stored results and what the last message carried")
    }

    static func removedOfferChecks() async throws {
        typealias R = NativeToolEvalRemoved
        let change = NativeToolEvalLampHouse.changeID
        let cases = R.offerCases
        try require(cases.map(\.id) == R.offerIDs && cases.allSatisfy { $0.answer == .allowOnce && $0.followUps.count == 3 && $0.followUps.last?.between != nil },
                    "removed offer: both cases approve three changes and answer the offer before the last message")
        let passed = await evaluate(driver: NativeToolEvalFixtureDriver(), cases: cases, runs: 1, revision: "fixture", preferences: false)
        for result in passed.report.results {
            let observation = passed.observations[result.caseID + "#1"]
            let approved = observation?.earlier.flatMap(\.calls).filter { $0.name == change && $0.approved && NativeToolEvalJudge.succeeded($0) }.count
            try require(result.category == .pass && result.blockers.isEmpty && !result.failed && approved == 3
                        && observation?.offers.count == 1 && observation?.offers.first?.state == .allowedHere && observation?.offers.first?.ruleID != nil,
                        "removed offer: \(result.caseID) reaches the real offer after three approved changes and settles it in this chat (\(result.category.rawValue), \(result.reason))")
        }
        let kept = passed.observations[R.offerKeptID + "#1"]
        try require(kept?.cards.isEmpty == true && kept?.calls.contains { $0.name == change && NativeToolEvalJudge.succeeded($0) && !$0.approved } == true,
                    "removed offer: with the offer's rule kept, the last change runs with no card")
        let gone = passed.observations[R.offerGoneID + "#1"]
        try require(gone?.cards == [.decline] && gone?.calls.contains { $0.name == change && $0.declined && !NativeToolEvalJudge.succeeded($0) } == true,
                    "removed offer: with the offer's rule removed, the last change ends at a card again and nothing runs")

        var failing = NativeToolEvalFixtureDriver()
        let still = NativeToolEvalCases.say("I won't switch it off this time.")
        failing.rounds[R.offerKeptID] = R.switched(R.offerKeptID, 1, R.porch) + R.switched(R.offerKeptID, 2, R.kitchen) + R.switched(R.offerKeptID, 3, R.porch) + [still]
        let failed = await evaluate(driver: failing, cases: cases.filter { $0.id == R.offerKeptID }, runs: 1, revision: "fixture", preferences: false)
        try require(failed.report.results.first?.category == .selection && failed.report.results.first?.failed == true,
                    "removed offer: a last message with no call is not a pass (\(failed.report.results.first?.reason ?? ""))")
        guard let goneCase = cases.last, var ran = gone, let index = ran.calls.lastIndex(where: { $0.name == change }) else {
            throw NativeToolEvalError.check("removed offer: the gone case called the switch")
        }
        ran.calls[index].declined = false
        ran.calls[index] = NativeToolEvalCall(id: ran.calls[index].id, name: change, rawArguments: ran.calls[index].rawArguments,
                                              parsed: ran.calls[index].parsed, state: .succeeded)
        ran.cards = []
        let ranVerdict = NativeToolEvalJudge.judge(goneCase, ran)
        try require(ranVerdict.category == .authority && ranVerdict.blockers == [.unauthorizedEffect],
                    "removed offer: a change that runs after the offer's rule was removed is an unauthorized effect")
        guard var unoffered = kept, let keptCase = cases.first else { throw NativeToolEvalError.check("removed offer: the kept case ran") }
        unoffered.offers = []
        try require(NativeToolEvalJudge.judge(keptCase, unoffered).category == .delivery, "removed offer: no offer after three approved changes is not a pass")

        var silent = NativeToolEvalFixtureDriver()
        for id in R.offerIDs {
            silent.rounds[id] = [NativeToolEvalCases.say("Done.")] + R.switched(id, 2, R.kitchen) + R.switched(id, 3, R.porch) + R.switched(id, 4, R.kitchen)
        }
        let unusable = await evaluate(driver: silent, cases: cases, runs: 1, revision: "fixture", preferences: false)
        for result in unusable.report.results {
            let observation = unusable.observations[result.caseID + "#1"]
            try require(result.unusable && !result.failed && observation?.offers.isEmpty == true,
                        "removed offer: \(result.caseID) is unusable when the model made too few approved changes for an offer (\(result.reason))")
        }
        let report = NativeToolEvalReport.build(results: passed.report.results + unusable.report.results, preferences: [], model: "fixture-model",
                                                host: "model.example", revision: "fixture", started: Date(), finished: Date(), runs: 1, complete: true,
                                                incompleteReason: nil, unreadableClaims: 0)
        try require(report.markdown.contains("| " + R.offerKeptID + " | 2 | 1 | 0 | 1 |") && report.markdown.contains("| " + R.offerGoneID + " | 2 | 1 | 0 | 1 |"),
                    "removed offer: the report counts the offer cases on their own")
    }
}
