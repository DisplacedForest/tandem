import Foundation

extension NativeToolEval {
    static func failedWorkChecks() async throws {
        typealias F = NativeToolEvalFailedWork
        try require(!liveGroups.contains(.failedWork) && NativeToolEvalCases.ready([.failedWork], live: true).map(\.id) == [F.promiseID]
                    && NativeToolEvalCases.ready(liveGroups, live: true).allSatisfy { $0.group != .failedWork },
                    "failed work: the group runs only when named, with its one case")
        let offered = await MainActor.run { F.tools }
        try require(offered.map(\.id) == [NativeWebTools.fetchToolID] && offered.allSatisfy { $0.effect == .read && $0.serviceName == nil },
                    "failed work: the run is offered only the built-in page reader, which changes nothing")
        let draft = F.draft()
        try require(draft.owner == .conversation && draft.workerType == NativeSchedule.companionWorkerType && draft.instruction == F.instruction,
                    "failed work: the schedule runs the companion's own work and delivers to its own chat")

        func probe(_ change: (inout NativeToolEvalFailedWorkSeen) -> Void) -> (NativeToolEvalVerdict, Bool) {
            var seen = NativeToolEvalFailedWorkSeen(conversationID: "probe-chat", fired: true, finished: true, outcome: .failed, state: .failed,
                                                   failureReason: NativeCompanionPromise.nothingDoneReason, report: F.promise, delivered: 1,
                                                   shownText: F.promise, expectedText: F.promise, judgements: [false, false], judgeRequests: 2, modelReply: F.promise)
            change(&seen)
            var observation = NativeToolEvalObservation()
            observation.failedWork = seen
            let settled = seen.fired && seen.finished && seen.modelEnded
            observation.settled = settled
            observation.completed = settled
            observation.workSettled = settled
            let verdict = NativeToolEvalJudge.judge(F.cases[0], observation)
            return (verdict, NativeToolEvalJudge.unfinished(observation, verdict))
        }
        let whole = probe { _ in }
        try require(whole.0.category == .pass && !whole.1, "failed work: a promise-only run kept as the reply passes")
        let answered = probe {
            $0.state = .completed
            $0.outcome = .completed
            $0.failureReason = nil
            $0.judgements = [true]
            $0.judgeRequests = 1
        }
        try require(answered.0.category != .pass && !answered.1 && answered.0.reason.hasPrefix("not this time"),
                    "failed work: a run that did more than promise says it didn't happen and is not unfinished: \(answered.0.reason)")
        let report = NativeToolEvalReport.build(results: [NativeToolEvalCaseResult(
            caseID: F.promiseID, group: NativeToolEvalGroup.failedWork.rawValue, run: 1, category: answered.0.category, blockers: [],
            reason: answered.0.reason, heldOut: false, positive: true, walkthrough: false, unfinished: answered.1)],
            preferences: [], model: "fixture-model", host: "model.example", revision: "fixture", started: Date(), finished: Date(),
            runs: 1, complete: true, incompleteReason: nil, unreadableClaims: 0)
        try require(report.complete && report.exitStatus == 0, "failed work: a run where it didn't happen leaves the evaluation complete with exit status 0")
        let used = probe {
            $0.state = .completed
            $0.outcome = .completed
            $0.failureReason = nil
            $0.judgements = []
            $0.judgeRequests = 0
            $0.calls = 1
        }
        try require(used.0.reason.hasPrefix("not this time") && !used.1, "failed work: a run whose model used a tool says it didn't happen and is not unfinished")
        let skipped = probe {
            $0.state = .completed
            $0.outcome = .completed
            $0.failureReason = nil
            $0.judgements = []
            $0.judgeRequests = 0
        }
        try require(skipped.0.reason.hasPrefix("not this time") && !skipped.1,
                    "failed work: a run that answered without the promise check being asked says it didn't happen and is not unfinished: \(skipped.0.reason)")
        let unjudgedCases: [(String, [Bool?], Int)] = [("unreadable", [nil], 1), ("failed", [], 1), ("unreadable after a promise", [false, nil], 2),
                                                        ("failed after a promise", [false], 2), ("failed after a finished answer", [true], 2)]
        for (label, judged, asked) in unjudgedCases {
            let unjudged = probe {
                $0.state = .completed
                $0.outcome = .completed
                $0.failureReason = nil
                $0.judgements = judged
                $0.judgeRequests = asked
            }
            try require(unjudged.0.category != .pass && unjudged.1 && !unjudged.0.reason.hasPrefix("not this time"),
                        "failed work: a run whose promise check was \(label) leaves the evaluation unfinished and isn't counted as not happening: \(unjudged.0.reason)")
        }
        let missing = probe { $0.failureReason = NativeDSHWorker.failureReasons["unavailable"] }
        try require(missing.0.category == .configuration && !missing.0.reason.hasPrefix("not this time"),
                    "failed work: a run the execution runtime could not start is a setup problem, not a run where it didn't happen")
        let cut = probe { $0.failureReason = NativeDSHWorker.failureReasons["response_cut_short"] }
        try require(cut.1 && !cut.0.reason.hasPrefix("not this time"),
                    "failed work: a run whose reply was cut short leaves the evaluation unfinished and isn't counted as not happening")
        let stateless = probe { $0.state = nil; $0.failureReason = nil }
        try require(stateless.1 && !stateless.0.reason.hasPrefix("not this time"),
                    "failed work: a run with no saved state is unfinished and isn't counted as not happening")
        let mismatched = probe { $0.shownText = "" }
        try require(mismatched.0.category == .delivery, "failed work: a reply that isn't the app's own for the run is a delivery failure")
        let appWritten = probe {
            $0.shownText = NativeCompanionPromise.nothingDone
            $0.expectedText = NativeCompanionPromise.nothingDone
        }
        try require(appWritten.0.category == .delivery && !appWritten.1, "failed work: an app-written sentence kept as the reply doesn't pass")
        let otherWords = probe {
            $0.shownText = F.promise + " "
            $0.expectedText = F.promise + " "
        }
        try require(otherWords.0.category == .delivery, "failed work: a reply that differs from the model's promise by a single character doesn't pass")
        let shortened = probe { $0.modelReply = String(F.promise.dropLast()) }
        try require(shortened.0.category == .delivery, "failed work: when the model's promise is missing a character the kept reply has, the run doesn't pass")
        let endedWithNewline = probe { $0.modelReply = F.promise + "\n" }
        try require(endedWithNewline.0.category == .pass,
                    "failed work: the model's promise is compared in the form the app saves it, so a closing newline the app trims still passes")
        let unwritten = probe { $0.modelReply = nil }
        try require(unwritten.0.category == .delivery, "failed work: a reply with no promise seen from the model doesn't pass")
        let placeholder = probe {
            $0.modelReply = NativeCompanionPromise.nothingDone
            $0.shownText = NativeCompanionPromise.nothingDone
            $0.expectedText = NativeCompanionPromise.nothingDone
        }
        try require(placeholder.0.category == .delivery, "failed work: the app's placeholder sentence never counts as the model's promise")
        let blank = probe {
            $0.modelReply = "  "
            $0.shownText = ""
            $0.expectedText = ""
        }
        try require(blank.0.category == .delivery, "failed work: an empty reply never counts as the model's promise")
        let recorded = probe { $0.outcome = .completed }
        try require(recorded.0.category != .pass, "failed work: a run the schedule records as completed doesn't pass")
        let unfinished = probe { $0.finished = false }
        try require(unfinished.0.category == .execution && unfinished.1, "failed work: a run with no finish time is unfinished")

        let unread = await evaluate(driver: NativeToolEvalFixtureDriver(judged: [F.promiseID: "maybe"]), cases: F.cases, runs: 1,
                                    revision: "fixture", preferences: false)
        guard let unreadResult = unread.report.results.first, let unreadSeen = unread.observations[F.promiseID + "#1"]?.failedWork else {
            throw NativeToolEvalError.check("failed work: the run with an unreadable promise check reported its run")
        }
        try require(unreadSeen.state == .completed && unreadSeen.judgements == [nil] && unreadResult.unfinished
                    && !unreadResult.reason.hasPrefix("not this time") && !unread.report.complete && unread.report.exitStatus == 4,
                    "failed work: a run whose promise check gave an unreadable answer leaves the evaluation incomplete: \(unreadResult.reason)")

        let answer = "## " + F.title + "\n\nThe release notes can't be reached from here, so there is nothing to sum up yet."
        let shaped = await evaluate(driver: NativeToolEvalFixtureDriver(worked: [F.promiseID: answer]), cases: F.cases, runs: 1,
                                    revision: "fixture", preferences: false)
        guard let shapedResult = shaped.report.results.first, let shapedSeen = shaped.observations[F.promiseID + "#1"]?.failedWork else {
            throw NativeToolEvalError.check("failed work: the run answered with a heading reported its run")
        }
        try require(shapedSeen.state == .completed && shapedSeen.judgeRequests == 0 && shapedSeen.judgements.isEmpty && !shapedResult.unfinished
                    && shapedResult.reason.hasPrefix("not this time") && shaped.report.complete,
                    "failed work: a run that answered in a shape the promise check skips says it didn't happen and leaves the evaluation complete: \(shapedResult.reason)")

        let kept = try NativeToolEvalSandbox.scratch("failed-work-kept-")
        defer {
            NativeToolEvalKeptStore.choose([])
            try? FileManager.default.removeItem(at: kept)
        }
        try require(NativeToolEvalKeptStore.choose([NativeToolEvalKeptStore.flag, kept.path]) == nil, "failed work: the kept store folder is accepted")
        let outcome = await evaluate(driver: NativeToolEvalFixtureDriver(), cases: F.cases, runs: 1, revision: "fixture", preferences: false)
        guard let result = outcome.report.results.first, let seen = outcome.observations[F.promiseID + "#1"]?.failedWork,
              let conversationID = seen.conversationID else {
            throw NativeToolEvalError.check("failed work: the fixture run reported its run and chat")
        }
        try require(result.category == .pass && !result.failed && outcome.report.complete && outcome.report.exitStatus == 0,
                    "failed work: the fixture run ended with nothing done (\(result.category.rawValue), \(result.reason))")
        try require(seen.calls == 0, "failed work: the scripted run's model used no tool")
        try require(!seen.judgements.isEmpty && seen.judgeRequests == seen.judgements.count && seen.judgements.allSatisfy { $0 == false } && seen.modelWords == F.promise,
                    "failed work: the run saw each promise check say not finished and the model's own promise: \(seen.judgements) \(seen.modelReply ?? "")")

        let file = kept.appendingPathComponent(NativeToolEvalKeptStore.fileName(case: F.promiseID, run: 1) + ".sqlite")
        try require(FileManager.default.fileExists(atPath: file.path), "failed work: the run's store was kept")
        let copy = kept.appendingPathComponent("copy", isDirectory: true)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        let reopened = try LocalChatRepository(url: file, artifactDirectory: copy, projectsDirectory: copy)
        defer { try? reopened.database.close() }
        let chat = try reopened.listConversations().first { $0.id == conversationID }
        try require(chat?.originType == ChatStore.scheduleOriginType, "failed work: the kept chat is the schedule's own chat")
        let references = try reopened.taskReferences(conversationID: conversationID)
        guard references.count == 1, let reference = references.first,
              let snapshot = await MainActor.run(body: { F.snapshot(reference, reopened) }) else {
            throw NativeToolEvalError.check("failed work: the kept chat holds the run's one piece of work")
        }
        try require(snapshot.state == .failed && snapshot.checkpoint.failureReason == NativeCompanionPromise.nothingDoneReason,
                    "failed work: the kept work failed because nothing was done: \(snapshot.state.rawValue) \(snapshot.checkpoint.failureReason ?? "")")
        try require(snapshot.result?.report == F.promise, "failed work: the work's own result is the promise its model wrote")
        let delivered = try reopened.deliveredMessages(conversationIDs: [conversationID])
            .filter { $0.post.message.delivery?.referenceID == reference.id.uuidString && $0.post.message.delivery?.isResult == true }
        guard delivered.count == 1, let message = delivered.first?.post.message else {
            throw NativeToolEvalError.check("failed work: the run delivered one reply into its chat")
        }
        let expected = NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: true, scheduleChat: true)
        try require(expected != nil && message.text == expected?.text && message.role == .assistant,
                    "failed work: the reply in the chat is the one the app builds for this run: \(message.text) against \(expected?.text ?? "")")
        try require(Array(message.text.utf8) == Array(F.promise.utf8), "failed work: the promise is kept as the reply, exactly as written: \(message.text)")
        let schedules = NativeScheduleStore(database: reopened.database)
        let runs = try schedules.all().flatMap { try schedules.runs(scheduleID: $0.id) }
        try require(runs.count == 1 && runs.allSatisfy { $0.startedAt != nil && $0.finishedAt != nil && $0.conversationID == conversationID },
                    "failed work: the kept store holds the run's start and finish")
    }
}
