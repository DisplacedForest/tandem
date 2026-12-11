import Foundation

extension NativeToolEval {
    static func replyTimingChecks() async throws {
        typealias R = NativeToolEvalReplyStates
        typealias S = NativeToolEvalStopReply
        typealias A = NativeToolEvalStopAfter
        typealias W = NativeToolEvalSearchStandIn
        defer {
            S.choose([])
            A.choose([])
            W.choose([])
        }

        try require(S.choose([S.flag, NativeToolEvalStopMoment.afterSeconds.rawValue]) == nil && S.moment == .afterSeconds,
                    "reply timing: the flag can stop a reply some seconds after it was sent")
        try require(S.choose([S.flag, NativeToolEvalStopMoment.duringTool.rawValue]) == nil && S.moment == .duringTool,
                    "reply timing: the flag can stop a reply while its tool runs")
        try require(S.choose([S.flag, "later"]) != nil && S.moment == .beforeText, "reply timing: an unknown stop moment is refused")

        try require(A.choose([]) == nil && A.seconds == A.defaultSeconds, "reply timing: without the flag the wait is the default")
        try require(A.choose([A.flag, "30"]) == nil && A.seconds == 30, "reply timing: a wait in range is accepted")
        try require(A.choose([A.flag, "1"]) == nil && A.seconds == 1 && A.choose([A.flag, "600"]) == nil && A.seconds == 600,
                    "reply timing: both ends of the range are accepted")
        for wrong in [[A.flag], [A.flag, "0"], [A.flag, "601"], [A.flag, "soon"], [A.flag, "2.5"], [A.flag, "--group"]] {
            try require(A.choose(wrong) != nil && A.seconds == A.defaultSeconds, "reply timing: \(wrong) is refused")
        }

        let standIn = "http://127.0.0.1:8794"
        try require(W.choose([]) == nil && W.base == nil, "reply timing: without the flag there is no search stand-in")
        try require(W.choose([W.flag, standIn]) == nil && W.base?.absoluteString == standIn, "reply timing: a stand-in on this Mac is accepted")
        try require(W.choose([W.flag, "http://localhost:8794"]) == nil && W.choose([W.flag, "http://[::1]:8794"]) == nil,
                    "reply timing: localhost and the IPv6 loopback are accepted")
        let elsewhere = "http://" + ["192", "168", "1", "5"].joined(separator: ".") + ":8080"
        for wrong in [[W.flag], [W.flag, "https://example.com"], [W.flag, elsewhere], [W.flag, standIn + "/?q=lighthouses"],
                      [W.flag, standIn + "/#top"], [W.flag, "http://user:secret@127.0.0.1:8794"], [W.flag, "https://127.0.0.1:8794"],
                      [W.flag, "--group"]] {
            try require(W.choose(wrong) != nil && W.base == nil, "reply timing: \(wrong) is refused as a search stand-in")
        }
        W.choose([])
        try require(R.searchRefusal(R.cases.filter { $0.id == R.searchID }) != nil && R.searchRefusal(R.cases.filter { $0.id == R.stoppedID }) == nil,
                    "reply timing: a live run with the search case and no stand-in is refused")
        try require(W.choose([W.flag, standIn]) == nil && R.searchRefusal(R.cases) == nil, "reply timing: with a stand-in the search case may run")
        W.choose([])

        var sample = NativeToolEvalTiming(caseID: R.stoppedID, run: 1, conversationID: "c", moment: "after-seconds",
                                          sent: NativeToolEvalInstant(uptime: 1, wall: 2), failure: "Stopped.\nTwo lines")
        sample.textLengthAtEnd = 3
        let line = sample.line
        let body = String(line.dropFirst(NativeToolEvalTiming.prefix.count))
        let keys = ["\"caseID\"", "\"conversationID\"", "\"failure\"", "\"moment\"", "\"run\"", "\"sent\"", "\"textLengthAtEnd\""]
        let places = keys.compactMap { body.range(of: $0)?.lowerBound }
        try require(line.hasPrefix(NativeToolEvalTiming.prefix) && !line.contains("\n") && places.count == keys.count && places == places.sorted()
                    && (try? JSONDecoder().decode(NativeToolEvalTiming.self, from: Data(body.utf8))) == sample,
                    "reply timing: the timing record is one line of JSON with sorted keys: \(line)")

        func run(_ id: String) async throws -> NativeToolEvalReplySeen {
            let picked = R.cases.filter { $0.id == id }.map { R.chosen($0) }
            let outcome = await evaluate(driver: NativeToolEvalFixtureDriver(), cases: picked, runs: 1, revision: "fixture", preferences: false)
            guard let result = outcome.report.results.first, let seen = outcome.observations[id + "#1"]?.reply else {
                throw NativeToolEvalError.check("reply timing: the fixture run of \(id) reported its reply")
            }
            try require(result.category == .pass && !result.failed && outcome.report.complete && outcome.report.exitStatus == 0,
                        "reply timing: \(id) passes (\(result.category.rawValue), \(result.reason))")
            return seen
        }

        try require(S.choose([S.flag, NativeToolEvalStopMoment.afterSeconds.rawValue]) == nil, "reply timing: after-seconds is accepted")
        try require(R.chosen(R.cases[0]).said == NativeToolEvalCases.hereSaid && R.said(R.cases[0]) == NativeToolEvalCases.hereSaid,
                    "reply timing: a reply stopped after some seconds is asked for a long answer")
        let clock = ContinuousClock.now
        let seconds = try await run(R.stoppedID)
        try require(ContinuousClock.now - clock < .seconds(2), "reply timing: the fixture wait stays short")
        guard let timing = seconds.timing, let sent = timing.sent, let pressed = timing.stopPressed, let returned = timing.stopReturned,
              let ended = timing.ended else {
            throw NativeToolEvalError.check("reply timing: the stopped reply has its sent, Stop and end times: \(String(describing: seconds.timing))")
        }
        try require(seconds.stopped && seconds.moment == .afterSeconds && seconds.text.contains(R.firstWords) && seconds.textWhenStopped.contains(R.firstWords),
                    "reply timing: a reply stopped after some seconds kept its words")
        try require(pressed.uptime >= sent.uptime && returned.uptime >= pressed.uptime && ended.uptime >= pressed.uptime
                    && timing.firstText != nil && timing.textLengthAtStop == R.firstWords.count && timing.textLengthAtEnd == R.firstWords.count
                    && timing.state == MessageState.interrupted.rawValue && timing.failure?.isEmpty == false && timing.moment == "after-seconds",
                    "reply timing: the times run in order and the lengths are kept: \(timing.line)")
        S.choose([])

        let inTool = try await run(R.inToolID)
        try require(inTool.stopped && inTool.moment == .duringTool && inTool.toolPendingAtStop && inTool.pendingTools == 0
                    && inTool.state == .interrupted && inTool.turn == .stopped,
                    "reply timing: a reply stopped while its tool runs is saved stopped with no tool left running")
        try require(inTool.timing?.stopPressed != nil && inTool.timing?.moment == "during-tool", "reply timing: the reply stopped in its tool is timed")

        let searched = try await run(R.searchID)
        try require(searched.searchCalls >= 1 && searched.searchSucceeded >= 1 && searched.turn == .complete,
                    "reply timing: the long reply after a search searched at least once: \(searched.searchCalls)")
        try require(searched.timing?.searchCalls == searched.searchCalls && searched.timing?.rounds != nil && searched.timing?.ended != nil,
                    "reply timing: the long reply after a search is timed with its searches and rounds")
    }
}
