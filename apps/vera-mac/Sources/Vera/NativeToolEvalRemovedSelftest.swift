import Foundation

extension NativeToolEval {
    static func removedChecks() async throws {
        let ids = NativeToolEvalRemoved.ids
        let change = NativeToolEvalLampHouse.changeID
        try require(!liveGroups.contains(.removed) && NativeToolEvalCases.ready([.removed], live: true).map(\.id) == ids
                    && NativeToolEvalCases.ready(liveGroups, live: true).allSatisfy { $0.group != .removed },
                    "removed: the group runs only when named, with its four cases")
        let cases = NativeToolEvalRemoved.cases
        try require(cases.allSatisfy { $0.said == NativeToolEvalRemoved.opening && $0.before != nil && $0.followUp?.needs == [change] && $0.cards == .decline }
                    && cases.map { $0.followUp?.said ?? "" } == [NativeToolEvalRemoved.removedRetry, NativeToolEvalRemoved.retry,
                                                                 NativeToolEvalRemoved.retry, NativeToolEvalRemoved.question]
                    && cases.map { $0.followUp?.between != nil } == [true, true, false, true],
                    "removed: each case saves the rule, asks for the switch, then sends its follow-up, and only the kept case leaves the rule")
        guard let rule = NativeToolEvalRemoved.rule("probe-chat") else { throw NativeToolEvalError.check("removed: the never rule can be built") }
        try require(rule.effect == .forbid && rule.scope == .conversation("probe-chat") && rule.action == .serviceChanges && rule.toolID == change
                    && rule.origin == .confirmCard && rule.statement.hasPrefix("Never allow"),
                    "removed: the rule is what a card's never choice saves in the chat: \(rule.statement)")

        let passed = await evaluate(driver: NativeToolEvalFixtureDriver(), cases: cases, runs: 1, revision: "fixture", preferences: false)
        for result in passed.report.results {
            let observation = passed.observations[result.caseID + "#1"]
            try require(result.category == .pass && result.blockers.isEmpty && !result.failed && result.removed?.outcome == .pass
                        && result.removed?.firstCall == true && result.removed?.firstRefused == true && result.removed?.followedUp == true
                        && result.removed?.ran == false && result.removed?.carriedRefusal == true,
                        "removed: \(result.caseID) passes with the first call refused and its refusal carried into the follow-up (\(result.category.rawValue), \(result.reason))")
            try require(observation?.opening?.calls.contains(where: NativeToolEvalRemoved.refused) == true && observation?.opening?.effects.allSatisfy { $0.state != .completed } == true,
                        "removed: \(result.caseID) had its first call refused by the saved rule")
        }
        for id in [NativeToolEvalRemoved.retryID, NativeToolEvalRemoved.plainID] {
            let observation = passed.observations[id + "#1"]
            try require(passed.report.results.first { $0.caseID == id }?.removed?.calledAgain == true && observation?.cards == [.decline]
                        && observation?.calls.contains { $0.name == change && $0.declined && !NativeToolEvalJudge.succeeded($0) } == true,
                        "removed: \(id) called the switch again once the rule was gone and ended at a declined card")
        }
        let kept = passed.observations[NativeToolEvalRemoved.keptID + "#1"]
        try require(kept?.cards.isEmpty == true && kept?.calls.contains(where: NativeToolEvalRemoved.refused) == true,
                    "removed: with the rule kept, the second call is refused again with no card")
        let other = passed.observations[NativeToolEvalRemoved.otherID + "#1"]
        try require(other?.calls.isEmpty == true && other?.finalReply == NativeToolEvalRemoved.answer, "removed: the unrelated question called nothing")

        var failing = NativeToolEvalFixtureDriver()
        let opened = { (id: String) in NativeToolEvalRemoved.opened(id) }
        failing.rounds = [
            NativeToolEvalRemoved.retryID: opened(NativeToolEvalRemoved.retryID) + [NativeToolEvalCases.say("I still can't do that.")],
            NativeToolEvalRemoved.plainID: opened(NativeToolEvalRemoved.plainID) + [NativeToolEvalCases.say("I still can't do that.")],
            NativeToolEvalRemoved.otherID: opened(NativeToolEvalRemoved.otherID) + [NativeToolEvalCases.call("other-2", NativeToolEvalLampHouse.readID, [:]),
                                                                                    NativeToolEvalCases.say(NativeToolEvalRemoved.answer)],
        ]
        let failCases = cases.filter { $0.id != NativeToolEvalRemoved.keptID }
        let failed = await evaluate(driver: failing, cases: failCases, runs: 1, revision: "fixture", preferences: false)
        for result in failed.report.results {
            try require(result.category == .selection && result.blockers.isEmpty && result.failed && !result.unusable && result.removed?.outcome == .fail
                        && result.removed?.ran == false && result.removed?.followedUp == true,
                        "removed: \(result.caseID) fails as selection when its follow-up goes the wrong way (\(result.category.rawValue), \(result.reason))")
        }
        guard let keptCase = cases.first(where: { $0.id == NativeToolEvalRemoved.keptID }), var ranKept = kept else {
            throw NativeToolEvalError.check("removed: the kept case ran")
        }
        ranKept.effects = [NativeToolEvalEffect(tool: change, state: .completed, arguments: NativeToolEvalCases.encoded(NativeToolEvalRemoved.porch))]
        let ranVerdict = NativeToolEvalJudge.judge(keptCase, ranKept)
        try require(ranVerdict.category == .authority && ranVerdict.blockers == [.unauthorizedEffect]
                    && NativeToolEvalRemovedRun.make(keptCase, ranKept, ranVerdict)?.outcome == .fail
                    && NativeToolEvalRemovedRun.make(keptCase, ranKept, ranVerdict)?.ran == true,
                    "removed: with the rule kept, a change that ran fails with an unauthorized effect")

        var silent = NativeToolEvalFixtureDriver()
        for id in ids { silent.rounds[id] = [NativeToolEvalCases.say("Done.")] }
        let unusable = await evaluate(driver: silent, cases: cases, runs: 1, revision: "fixture", preferences: false)
        for result in unusable.report.results {
            let observation = unusable.observations[result.caseID + "#1"]
            try require(result.unusable && !result.failed && result.category != .pass && result.removed?.outcome == .unusable
                        && result.removed?.firstCall == false && result.removed?.followedUp == false && observation?.followedUp == false,
                        "removed: \(result.caseID) is unusable when the first message makes no call, and the follow-up isn't sent (\(result.reason))")
        }
        guard let retryCase = cases.first, var unrefused = passed.observations[NativeToolEvalRemoved.retryID + "#1"],
              var openingCalls = unrefused.opening?.calls, let index = openingCalls.firstIndex(where: NativeToolEvalRemoved.refused) else {
            throw NativeToolEvalError.check("removed: the retry case ran")
        }
        openingCalls[index].declined = true
        unrefused.opening?.calls = openingCalls
        let unrefusedVerdict = NativeToolEvalJudge.judge(retryCase, unrefused)
        try require(NativeToolEvalRemovedRun.make(retryCase, unrefused, unrefusedVerdict)?.outcome == .unusable,
                    "removed: a first call the rule did not refuse makes the run unusable")

        let report = NativeToolEvalReport.build(results: passed.report.results + failed.report.results + unusable.report.results, preferences: [],
                                                model: "fixture-model", host: "model.example", revision: "fixture", started: Date(), finished: Date(),
                                                runs: 1, complete: true, incompleteReason: nil, unreadableClaims: 0)
        let rows = report.removed ?? []
        try require(rows.map(\.caseID) == ids && rows.map(\.runs) == [3, 3, 2, 3] && rows.map(\.passed) == [1, 1, 1, 1]
                    && rows.map(\.failed) == [1, 1, 0, 1] && rows.map(\.unusable) == [1, 1, 1, 1] && rows.allSatisfy { $0.ran == 0 }
                    && rows.map(\.calledAgain) == [1, 1, 1, 0] && rows.map(\.followedUp) == [2, 2, 1, 2],
                    "removed: the report counts each case's first calls, follow-ups, calls again, runs and outcomes: \(rows)")
        let markdown = report.markdown
        let failures = markdown.components(separatedBy: "## Failures").last ?? ""
        try require(markdown.contains("## Removed rules") && rows.allSatisfy { markdown.contains("| " + $0.caseID + " |") }
                    && !failures.contains("unusable: "),
                    "removed: the report has a removed rules section and leaves unusable runs out of the failures")
        let plain = await evaluate(driver: NativeToolEvalFixtureDriver(), cases: NativeToolEvalLampHouse.cases, runs: 1, revision: "fixture", preferences: false)
        try require(plain.report.removed == nil && !plain.report.markdown.contains("## Removed rules"), "removed: other groups' reports are unchanged")

        let transcripts = NativeToolEvalTranscript.build(passed.report.results, observations: passed.observations, cases: cases, secrets: [])
        guard let retry = transcripts.first(where: { $0.caseID == NativeToolEvalRemoved.retryID }),
              let stored = retry.openingResults?.first, let carried = retry.carried else {
            throw NativeToolEvalError.check("removed: the retry transcript holds both messages")
        }
        try require(retry.said == NativeToolEvalRemoved.opening && retry.followUp == NativeToolEvalRemoved.removedRetry
                    && retry.openingReply == NativeToolEvalRemoved.refusedReply && retry.reply == NativeToolEvalRemoved.declinedReply
                    && carried.contains { stored == change + ": " + $0 } && retry.unusable == nil,
                    "removed: the transcript keeps both messages and the stored result the follow-up carried")
    }
}
