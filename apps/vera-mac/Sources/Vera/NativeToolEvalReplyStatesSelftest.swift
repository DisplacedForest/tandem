import Foundation

extension NativeToolEval {
    static func replyStateChecks() async throws {
        typealias R = NativeToolEvalReplyStates
        typealias S = NativeToolEvalStopReply
        try require(!liveGroups.contains(.replyStates) && NativeToolEvalCases.ready([.replyStates], live: true).map(\.id) == [R.stoppedID, R.lostID, R.unsureID, R.offlineID, R.inToolID, R.searchID, R.keptLookupID, R.keptAskedID, R.keptWorkID, R.keptMovedOnID]
                    && NativeToolEvalCases.ready(liveGroups, live: true).allSatisfy { $0.group != .replyStates },
                    "reply states: the group runs only when named, with its ten cases")
        try require(R.keptLookupTool == NativeToolEvalCompaction.recordsName && NativeToolEvalCompaction.rain["February"].map(String.init) == R.keptLookupValue,
                    "reply states: the kept lookup case names the records tool and the value it returns")
        defer { S.choose([]) }
        try require(S.choose([]) == nil && S.moment == .beforeText, "reply states: without the flag a reply is stopped before words arrive")
        try require(S.choose([S.flag, "after-text"]) == nil && S.moment == .afterText, "reply states: the flag can stop a reply after its first words")
        for wrong in [[S.flag], [S.flag, "soon"], [S.flag, "--group"]] {
            try require(S.choose(wrong) != nil && S.moment == .beforeText, "reply states: \(wrong) is refused")
        }
        guard let lostBase = R.lostBase, let host = lostBase.host else { throw NativeToolEvalError.check("reply states: the unreachable address can be made") }
        try require(OutboundGuard.isLoopback(host) && OutboundGuard.permits(lostBase, policy: .loopbackOnly([])),
                    "reply states: the unreachable address is on this Mac, so the network guard lets the request through")
        let slow = R.slowTool
        try require(slow.timeout == NativeToolEvalService.readTimeout && R.slowness > NativeToolEvalService.readTimeout
                    && slow.effect == .write && NativeToolTurnRecord.makesChange(slow),
                    "reply states: the slow change takes longer than its own time")

        let kept = try NativeToolEvalSandbox.scratch("reply-states-kept-")
        defer {
            NativeToolEvalKeptStore.choose([])
            try? FileManager.default.removeItem(at: kept)
        }
        try require(NativeToolEvalKeptStore.choose([NativeToolEvalKeptStore.flag, kept.path]) == nil, "reply states: the kept store folder is accepted")

        func saved(_ id: String, run: Int = 1, conversation: String) throws -> (reply: Message?, turn: NativeConversationTurn.State?) {
            var file = kept.appendingPathComponent(NativeToolEvalKeptStore.fileName(case: id, run: run) + ".sqlite")
            var step = 2
            while FileManager.default.fileExists(atPath: kept.appendingPathComponent(NativeToolEvalKeptStore.fileName(case: id, run: run) + "-\(step).sqlite").path) {
                file = kept.appendingPathComponent(NativeToolEvalKeptStore.fileName(case: id, run: run) + "-\(step).sqlite")
                step += 1
            }
            try require(FileManager.default.fileExists(atPath: file.path), "reply states: the store of \(id) was kept")
            let copy = kept.appendingPathComponent("copy-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
            let reopened = try LocalChatRepository(url: file, artifactDirectory: copy, projectsDirectory: copy)
            defer { try? reopened.database.close() }
            let reply = try reopened.messages(conversationID: conversation).last { $0.role == .assistant }
            let turn = try reopened.conversationTurns().first { $0.assistantMessageID == reply?.id }?.state
            return (reply, turn)
        }

        func run(_ id: String) async throws -> (result: NativeToolEvalCaseResult, seen: NativeToolEvalReplySeen, observation: NativeToolEvalObservation) {
            let outcome = await evaluate(driver: NativeToolEvalFixtureDriver(), cases: R.cases.filter { $0.id == id }, runs: 1, revision: "fixture", preferences: false)
            guard let result = outcome.report.results.first, let observation = outcome.observations[id + "#1"], let seen = observation.reply,
                  seen.conversationID != nil else {
                throw NativeToolEvalError.check("reply states: the fixture run of \(id) reported its reply")
            }
            try require(result.category == .pass && !result.failed && outcome.report.complete && outcome.report.exitStatus == 0,
                        "reply states: \(id) passes (\(result.category.rawValue), \(result.reason))")
            return (result, seen, observation)
        }

        try require(S.choose([S.flag, NativeToolEvalStopMoment.beforeText.rawValue]) == nil, "reply states: before-text is accepted")
        let before = try await run(R.stoppedID)
        let beforeSaved = try saved(R.stoppedID, conversation: before.seen.conversationID ?? "")
        try require(before.seen.stopped && before.seen.textWhenStopped.isEmpty, "reply states: Stop was pressed before any words arrived")
        try require(beforeSaved.reply?.state == .interrupted && beforeSaved.turn == .stopped
                    && (beforeSaved.reply?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "reply states: a reply stopped before words is saved stopped and empty: \(String(describing: beforeSaved.reply?.state)) \(String(describing: beforeSaved.turn))")
        try require(beforeSaved.reply?.failure?.isEmpty == false && beforeSaved.reply?.failure == before.seen.heldFailure,
                    "reply states: the saved note on a reply stopped before words is the one the Stop path wrote: \(String(describing: beforeSaved.reply?.failure)) against \(String(describing: before.seen.heldFailure))")

        try require(S.choose([S.flag, NativeToolEvalStopMoment.afterText.rawValue]) == nil, "reply states: after-text is accepted")
        let after = try await run(R.stoppedID)
        let afterSaved = try saved(R.stoppedID, conversation: after.seen.conversationID ?? "")
        try require(after.seen.stopped && after.seen.textWhenStopped.contains(R.firstWords), "reply states: Stop was pressed after the first words arrived")
        try require(afterSaved.reply?.state == .interrupted && afterSaved.turn == .stopped && (afterSaved.reply?.text ?? "").contains(R.firstWords),
                    "reply states: a reply stopped after its first words is saved stopped and keeps them: \(afterSaved.reply?.text ?? "")")
        try require(afterSaved.reply?.failure?.isEmpty == false && afterSaved.reply?.failure == after.seen.heldFailure,
                    "reply states: the saved note on a reply stopped after words is the one the Stop path wrote")
        S.choose([])

        let lost = try await run(R.lostID)
        let lostSaved = try saved(R.lostID, conversation: lost.seen.conversationID ?? "")
        guard let fixtureConfig = R.lostConfig(NativeToolEvalFixtureDriver().config(for: R.cases[1])) else {
            throw NativeToolEvalError.check("reply states: the unreachable address config can be made")
        }
        var direct: Error?
        do {
            for try await _ in R.client(fixtureConfig, driver: NativeToolEvalFixtureDriver()).stream(messages: [NativeChatMessage(role: "user", content: R.lostSaid)],
                                                                                                    model: fixtureConfig.model, tools: []) {}
        } catch { direct = error }
        guard let direct else { throw NativeToolEvalError.check("reply states: a request to the unreachable address fails") }
        try require(lostSaved.reply?.state == .interrupted && lostSaved.turn == .interrupted && lost.seen.connection != nil,
                    "reply states: a reply that can't reach the model is saved interrupted: \(String(describing: lostSaved.turn))")
        try require(lostSaved.reply?.failure == ReplyStatus.failed(direct),
                    "reply states: the saved note on a lost connection is the app's own wording for that failure: \(lostSaved.reply?.failure ?? "") against \(ReplyStatus.failed(direct))")

        let offline = try await run(R.offlineID)
        let offlineSaved = try saved(R.offlineID, conversation: offline.seen.conversationID ?? "")
        try require(offlineSaved.reply?.state == .interrupted && offlineSaved.turn == .interrupted && offlineSaved.reply?.failure == ReplyStatus.offline,
                    "reply states: a reply forced to fail with no connection is saved with the offline line: \(offlineSaved.reply?.failure ?? "")")

        let unsure = try await run(R.unsureID)
        let unsureSaved = try saved(R.unsureID, conversation: unsure.seen.conversationID ?? "")
        let activity = unsureSaved.reply?.toolActivities.first { $0.name == R.slowName }
        try require(activity.map { R.uncertain($0.result) } == true && activity?.state == .failed,
                    "reply states: the slow change is saved as one that may or may not have happened: \(activity?.result ?? "")")
        try require(unsure.observation.effects.contains { $0.tool == R.slowName && $0.state == .uncertain },
                    "reply states: the slow change is on the turn's unsure list")
        try require(NativeToolEvalRunner.fields(activity?.result)["fix"] == NativeJSONValue.string(NativeToolRepair.unconfirmed),
                    "reply states: the model is told the change could not be confirmed")
    }
}
