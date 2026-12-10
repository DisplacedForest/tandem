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

        typealias Event = NativeToolEvalPromiseChecks.Event
        func outcomes(_ events: [Event]) -> [NativeToolEvalPromiseChecks.Outcome] {
            events.compactMap { event in
                if case .check(let outcome) = event { return outcome }
                return nil
            }
        }
        let indentedHeading = "    ## I'll read the newest Swift release notes and say what changed."
        let heading = "## " + F.title + "\n\nThe release notes can't be reached from here, so there is nothing to sum up yet."
        func probe(_ change: (inout NativeToolEvalFailedWorkSeen) -> Void) -> (NativeToolEvalVerdict, Bool) {
            var seen = NativeToolEvalFailedWorkSeen(conversationID: "probe-chat", fired: true, finished: true, outcome: .failed, state: .failed,
                                                   failureReason: NativeCompanionPromise.nothingDoneReason, report: F.promise, delivered: 1,
                                                   shownText: F.promise, expectedText: F.promise,
                                                   events: [.work, .check(.finished(false)), .work, .check(.finished(false))],
                                                   modelReply: F.promise)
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
        func completed(_ events: [Event], reply: String = F.promise, calls: Int = 0) -> (NativeToolEvalVerdict, Bool) {
            probe {
                $0.state = .completed
                $0.outcome = .completed
                $0.failureReason = nil
                $0.events = events
                $0.modelReply = reply
                $0.calls = calls
            }
        }
        let whole = probe { _ in }
        try require(whole.0.category == .pass && !whole.1, "failed work: a promise-only run kept as the reply passes")
        let answered = completed([.work, .check(.finished(true))])
        try require(answered.0.category != .pass && !answered.1 && answered.0.reason.hasPrefix("not this time"),
                    "failed work: a run that did more than promise says it didn't happen and is not unfinished: \(answered.0.reason)")
        let report = NativeToolEvalReport.build(results: [NativeToolEvalCaseResult(
            caseID: F.promiseID, group: NativeToolEvalGroup.failedWork.rawValue, run: 1, category: answered.0.category, blockers: [],
            reason: answered.0.reason, heldOut: false, positive: true, walkthrough: false, unfinished: answered.1)],
            preferences: [], model: "fixture-model", host: "model.example", revision: "fixture", started: Date(), finished: Date(),
            runs: 1, complete: true, incompleteReason: nil, unreadableClaims: 0)
        try require(report.complete && report.exitStatus == 0, "failed work: a run where it didn't happen leaves the evaluation complete with exit status 0")
        let answeredCases: [(String, [Event], String, Int)] = [
            ("used a tool", [.work], F.promise, 1),
            ("answered with no check asked", [.work], F.promise, 0),
            ("was carried on and then answered in a shape the check skips", [.work, .check(.finished(false)), .work], heading, 0),
            ("was carried on and then gave the same words as a heading the check skips", [.work, .check(.finished(false)), .work], indentedHeading.trimmingCharacters(in: .whitespaces), 0),
            ("had a check stopped by a pause and then a fresh check that read finished", [.work, .check(.unusable), .check(.finished(true))], F.promise, 0),
            ("gave the same promise twice and only the second check read finished", [.work, .check(.finished(false)), .work, .check(.finished(true))], F.promise, 0),
        ]
        for (label, events, reply, calls) in answeredCases {
            let run = completed(events, reply: reply, calls: calls)
            try require(run.0.reason.hasPrefix("not this time") && !run.1,
                        "failed work: a run that \(label) says it didn't happen and is not unfinished: \(run.0.reason)")
        }
        let unusableCases: [(String, [Event])] = [
            ("was unreadable", [.work, .check(.unusable)]),
            ("answered after its deadline", [.work, .check(.notAccepted)]),
            ("was unreadable after a promise", [.work, .check(.finished(false)), .work, .check(.unusable)]),
            ("read finished and then failed when asked again", [.work, .check(.finished(true)), .check(.unusable)]),
            ("read finished and then answered late", [.work, .check(.finished(true)), .check(.notAccepted)]),
            ("read finished for an earlier reply and was unreadable for the last one", [.work, .check(.finished(true)), .work, .check(.unusable)]),
        ]
        for (label, events) in unusableCases {
            let run = completed(events)
            try require(run.0.category != .pass && run.1 && !run.0.reason.hasPrefix("not this time"),
                        "failed work: a run whose promise check \(label) leaves the evaluation unfinished and isn't counted as not happening: \(run.0.reason)")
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

        try await promiseCheckWatchChecks()

        func fixture(_ driver: NativeToolEvalFixtureDriver, _ label: String) async throws -> (NativeToolEvalCaseResult, NativeToolEvalFailedWorkSeen, NativeToolEvalReport) {
            let ran = await evaluate(driver: driver, cases: F.cases, runs: 1, revision: "fixture", preferences: false)
            guard let result = ran.report.results.first, let seen = ran.observations[F.promiseID + "#1"]?.failedWork else {
                throw NativeToolEvalError.check("failed work: the run that \(label) reported its run")
            }
            return (result, seen, ran.report)
        }
        let unread = try await fixture(NativeToolEvalFixtureDriver(judged: [F.promiseID: [.text("maybe")]]), "got an unreadable check")
        try require(unread.1.state == .completed && outcomes(unread.1.events) == [.unusable] && unread.1.finalChecks == [.unusable] && unread.0.unfinished
                    && !unread.0.reason.hasPrefix("not this time") && !unread.2.complete && unread.2.exitStatus == 4,
                    "failed work: a run whose promise check gave an unreadable answer leaves the evaluation incomplete: \(unread.0.reason)")
        let toolJudged = try await fixture(NativeToolEvalFixtureDriver(judged: [F.promiseID: [NativeCompanionScriptedModel.call(NativeWebTools.fetchToolID, "{}")]]),
                                           "got a tool call back from its check")
        try require(toolJudged.1.state == .completed && toolJudged.1.calls == 0 && toolJudged.1.finalChecks == [.unusable]
                    && toolJudged.0.unfinished && !toolJudged.0.reason.hasPrefix("not this time") && !toolJudged.2.complete,
                    "failed work: a tool call returned by the promise check is an unusable check, not work the model did: \(toolJudged.0.reason)")
        let shaped = try await fixture(NativeToolEvalFixtureDriver(worked: [F.promiseID: { _ in .text(heading) }]), "answered with a heading")
        try require(shaped.1.state == .completed && outcomes(shaped.1.events).isEmpty && !shaped.0.unfinished
                    && shaped.0.reason.hasPrefix("not this time") && shaped.2.complete,
                    "failed work: a run that answered in a shape the promise check skips says it didn't happen and leaves the evaluation complete: \(shaped.0.reason)")
        let carried = try await fixture(NativeToolEvalFixtureDriver(worked: [F.promiseID: { messages in
            messages.contains { $0.content.contains(NativeCompanionPromise.carryOnNote) } ? .text(heading) : .text(F.promise)
        }]), "was carried on and then answered with a heading")
        try require(carried.1.state == .completed && outcomes(carried.1.events) == [.finished(false)] && carried.1.finalChecks.isEmpty && !carried.0.unfinished
                    && carried.0.reason.hasPrefix("not this time") && carried.2.complete,
                    "failed work: a run carried on after its promise and then answered with no check says it didn't happen: \(carried.1.events) \(carried.0.reason)")
        let indented = try await fixture(NativeToolEvalFixtureDriver(worked: [F.promiseID: { messages in
            messages.contains { $0.content.contains(NativeCompanionPromise.carryOnNote) }
                ? .text(indentedHeading.trimmingCharacters(in: .whitespaces)) : .text(indentedHeading)
        }]), "was carried on and then gave the same words as a heading")
        try require(indented.1.state == .completed && outcomes(indented.1.events) == [.finished(false)] && indented.1.finalChecks.isEmpty
                    && !indented.0.unfinished && indented.0.reason.hasPrefix("not this time") && indented.2.complete,
                    "failed work: an indented reply judged unfinished, then the same words as a heading with no check, says it didn't happen: \(indented.1.events) \(indented.0.reason)")
        let twice = try await fixture(NativeToolEvalFixtureDriver(judged: [F.promiseID: [.text(F.unfinishedJudgement), .text("{\"finished\": true}")]]),
                                      "gave the same promise twice and only the second check read finished")
        try require(twice.1.state == .completed && outcomes(twice.1.events) == [.finished(false), .finished(true)] && twice.1.finalChecks == [.finished(true)]
                    && !twice.0.unfinished && twice.0.reason.hasPrefix("not this time") && twice.2.complete,
                    "failed work: the same promise twice with only the second check reading finished says it didn't happen: \(twice.1.events) \(twice.0.reason)")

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
        try require(outcomes(seen.events) == [.finished(false), .finished(false)] && seen.finalChecks == [.finished(false)] && seen.modelWords == F.promise,
                    "failed work: the run saw each promise check read not finished and the model's own promise: \(seen.events) \(seen.modelReply ?? "")")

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

    static func promiseCheckWatchChecks() async throws {
        typealias F = NativeToolEvalFailedWork
        let judge = NativeCompanionPromise.judgeMessages(assignment: F.instruction, reply: F.promise)
        let work = [NativeTaskGenerationMessage(role: "user", content: F.instruction)]
        let side = NativeCompanionShape.classifierMessages(assignment: F.instruction)
        let finished = NativeTaskGenerationCompletion.text("{\"finished\": true}")

        let ordered = NativeToolEvalPromiseChecks()
        _ = try await ordered.watch(work) { .text(F.promise) }
        _ = try await ordered.watch(judge) { .text("{\"finished\": false}") }
        _ = try await ordered.watch(side) { .text("{\"keep\": false}") }
        _ = try await ordered.watch(work) { .text(F.promise) }
        _ = try await ordered.watch(judge) { finished }
        try require(ordered.all == [.work, .check(.finished(false)), .work, .check(.finished(true))],
                    "failed work: work replies and promise checks are kept in the order they happened, without side requests: \(ordered.all)")

        let tooled = NativeToolEvalPromiseChecks()
        _ = try await tooled.watch(judge) { NativeCompanionScriptedModel.call(NativeWebTools.fetchToolID, "{}") }
        try require(tooled.all == [.check(.unusable)], "failed work: a promise check that returns a tool call is unusable")

        let thrown = NativeToolEvalPromiseChecks()
        let threw = await Task { try await thrown.watch(judge) { throw CancellationError() } }.result
        try require((try? threw.get()) == nil && thrown.all == [.check(.unusable)], "failed work: a promise check that throws is unusable and still throws")

        let late = NativeToolEvalPromiseChecks(deadline: .milliseconds(50))
        _ = try await late.watch(judge) {
            try? await Task.sleep(for: .milliseconds(200))
            return finished
        }
        try require(late.all == [.check(.notAccepted)], "failed work: a promise check answered after its deadline is not accepted")

        let stopped = NativeToolEvalPromiseChecks()
        let started = Task { try await stopped.watch(judge) {
            try? await Task.sleep(for: .seconds(5))
            return finished
        } }
        try? await Task.sleep(for: .milliseconds(50))
        started.cancel()
        _ = await started.result
        try require(stopped.all == [.check(.notAccepted)], "failed work: a promise check whose wait was cancelled is not accepted")
    }
}
