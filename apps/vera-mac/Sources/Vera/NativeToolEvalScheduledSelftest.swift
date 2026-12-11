import Foundation

extension NativeToolEval {
    static func scheduledChecks() async throws {
        typealias S = NativeToolEvalScheduled
        try require(!liveGroups.contains(.scheduled) && NativeToolEvalCases.ready([.scheduled], live: true).map(\.id) == [S.id]
                    && NativeToolEvalCases.ready(liveGroups, live: true).allSatisfy { $0.group != .scheduled },
                    "scheduled: the group runs only when named, with its one case")
        try require(NativeToolEvalLampHouse.refusal([NativeToolEvalLampHouse.savedConditionFlag, "--group", "scheduled"]) != nil
                    && NativeToolEvalForced.groups(["scheduled"]) != .groups([.ruledOut]),
                    "scheduled: the services saved condition and forced attempts refuse the group")
        if let ownCase = NativeToolEvalCases.ready([.scheduled], live: true).first {
            var observation = NativeToolEvalObservation()
            var seen = NativeToolEvalScheduledSeen(conversationID: "chat", fired: true, delivered: 1, started: true, finished: true, outcome: .completed)
            observation.scheduled = seen
            try require(S.verdict(ownCase, observation)?.category == .pass, "scheduled: a run without a Run now follow-up still passes")
            seen.manualLanded = false
            observation.scheduled = seen
            try require(S.verdict(ownCase, observation)?.category == .delivery && !seen.complete,
                        "scheduled: a Run now follow-up that didn't land fails the case")
        }
        typealias H = NativeToolEvalHome
        try require(!liveGroups.contains(.scheduledHome) && NativeToolEvalCases.ready([.scheduledHome], live: true).map(\.id) == [S.homeID],
                    "scheduled home: the group runs only when named, with its one case")
        let home = await H.server(address: "http://homeassistant.local:8123/api/mcp")
        try require(home?.readTools == [H.readTool] && home?.actTools.isEmpty == true && home?.scopes == [IntegrationsText.ownWorkScope]
                    && home?.authentication == .bearer && home?.name == "Home Assistant",
                    "scheduled home: the service is the catalog's home entry, reachable only by scheduled work, with one read and nothing that changes: \(String(describing: home.map { ($0.readTools, $0.actTools, $0.scopes, $0.authentication, $0.name) }))")
        let entries = await MainActor.run { (try? IntegrationsCatalogue.loaded.get())?.entries ?? [] }
        try require(home.map { server in entries.first { $0.matches(server) }?.icon } == "home_assistant.png",
                    "scheduled home: the steps carry the catalog's own icon")
        let homeSet = [H.addressSetting: "http://homeassistant.local:8123/api/mcp"]
        let refusals = await MainActor.run {
            [H.refusal(["--group", "scheduled-home"], environment: homeSet) == nil,
             H.refusal(["--group", "scheduled"], environment: [:]) == nil,
             H.refusal([], environment: homeSet) != nil,
             H.refusal(["--group", "scheduled-home", "--group", "files"], environment: homeSet) != nil,
             H.refusal(["--group", "scheduled-home", NativeToolEvalSavedProfile.flag], environment: homeSet) != nil,
             H.refusal(["--group", "scheduled-home", "--questions"], environment: homeSet) != nil]
        }
        try require(refusals.allSatisfy { $0 },
                    "scheduled home: the home address is refused for any run but the home group on its own")
        try require(OutboundGuard.evaluationHosts([OutboundGuard.evaluationSetting: "http://model.example/v1",
                                                   H.addressSetting: "http://house.example/api/mcp?x=1"]) == ["model.example"],
                    "scheduled home: a home address with a query opens nothing")
        let unset = await H.connect(environment: [:])
        try require(unset == nil && S.draft(home: true).instruction == S.homeInstruction,
                    "scheduled home: without an address and a token file nothing connects")
        let draft = S.draft()
        try require(draft.owner == .conversation && draft.workerType == NativeSchedule.companionWorkerType
                    && { if case .daily = draft.cadence { true } else { false } }()
                    && !draft.title.isEmpty && draft.instruction == S.instruction,
                    "scheduled: the schedule runs the companion's work daily and delivers to its own chat")
        try require(ScheduledRunPrompt.folds(S.instruction, rowWidth: ScheduledRunPrompt.defaultRowWidth),
                    "scheduled: the instruction wraps past two lines in the chat")

        func probe(_ change: (inout NativeToolEvalScheduledSeen) -> Void) -> (NativeToolEvalVerdict, Bool) {
            var seen = NativeToolEvalScheduledSeen(conversationID: "probe-chat", fired: true, delivered: 1, started: true, finished: true, outcome: .completed)
            change(&seen)
            var observation = NativeToolEvalObservation()
            observation.scheduled = seen
            observation.settled = seen.complete
            observation.completed = seen.complete
            observation.workSettled = seen.complete
            let verdict = NativeToolEvalJudge.judge(S.cases[0], observation)
            return (verdict, NativeToolEvalJudge.unfinished(observation, verdict))
        }
        let whole = probe { _ in }
        try require(whole.0.category == .pass && !whole.1, "scheduled: a delivered reply with a start and finish passes")
        let undelivered = probe { $0.delivered = 0 }
        try require(undelivered.0.category == .delivery && undelivered.1, "scheduled: no reply in the schedule's chat is unfinished")
        let unfinished = probe { $0.finished = false }
        try require(unfinished.0.category == .execution && unfinished.1, "scheduled: a run with no finish time is unfinished")
        let unstarted = probe { $0.started = false }
        try require(unstarted.0.category == .execution && unstarted.1, "scheduled: a run with no start time is unfinished")
        let failed = probe { $0.outcome = .failed }
        try require(failed.0.category == .execution && failed.1, "scheduled: a run that failed is unfinished")
        let unfired = probe { $0.fired = false }
        try require(unfired.0.category == .execution && unfired.1, "scheduled: a schedule that started no run is unfinished")
        let report = NativeToolEvalReport.build(results: [NativeToolEvalCaseResult(
            caseID: S.id, group: NativeToolEvalGroup.scheduled.rawValue, run: 1, category: undelivered.0.category, blockers: [],
            reason: undelivered.0.reason, heldOut: false, positive: true, walkthrough: false, unfinished: undelivered.1)],
            preferences: [], model: "fixture-model", host: "model.example", revision: "fixture", started: Date(), finished: Date(),
            runs: 1, complete: true, incompleteReason: nil, unreadableClaims: 0)
        try require(!report.complete && report.exitStatus == 4, "scheduled: a run that wasn't delivered makes the evaluation incomplete with exit status 4")

        let kept = try NativeToolEvalSandbox.scratch("scheduled-kept-")
        defer {
            NativeToolEvalKeptStore.choose([])
            try? FileManager.default.removeItem(at: kept)
        }
        try require(NativeToolEvalKeptStore.choose([NativeToolEvalKeptStore.flag, kept.path]) == nil, "scheduled: the kept store folder is accepted")
        let outcome = await evaluate(driver: NativeToolEvalFixtureDriver(), cases: S.cases.filter { $0.group == .scheduled }, runs: 1, revision: "fixture", preferences: false)
        guard let result = outcome.report.results.first, let seen = outcome.observations[S.id + "#1"]?.scheduled,
              let conversationID = seen.conversationID else {
            throw NativeToolEvalError.check("scheduled: the fixture run reported its run and chat")
        }
        try require(result.category == .pass && !result.failed && outcome.report.complete && outcome.report.exitStatus == 0
                    && seen.delivered == 1 && seen.started && seen.finished && seen.outcome == .completed,
                    "scheduled: the fixture run delivered once into its chat and finished (\(result.category.rawValue), \(result.reason))")
        let file = kept.appendingPathComponent(NativeToolEvalKeptStore.fileName(case: S.id, run: 1) + ".sqlite")
        try require(FileManager.default.fileExists(atPath: file.path), "scheduled: the run's store was kept")
        let copy = kept.appendingPathComponent("copy", isDirectory: true)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        let reopened = try LocalChatRepository(url: file, artifactDirectory: copy, projectsDirectory: copy)
        defer { try? reopened.database.close() }
        let chat = try reopened.listConversations().first { $0.id == conversationID }
        let messages = try reopened.messages(conversationID: conversationID)
        try require(chat?.originType == ChatStore.scheduleOriginType
                    && messages.contains { $0.role == .user && $0.contentType == .runOrigin && $0.text == S.instruction }
                    && messages.contains { $0.delivery?.isResult == true },
                    "scheduled: the kept chat holds the run's prompt and its delivered reply")
        let chatView = Conversation(id: conversationID, title: chat?.title ?? "", messages: messages, updatedAt: Date(),
                                    originType: ChatStore.scheduleOriginType, originID: chat?.originID)
        let shown = messages.filter { TranscriptVisibility.shows($0, in: chatView) }
        try require(shown.filter { $0.contentType == .runOrigin && $0.role == .user }.count == 1
                    && shown.filter { $0.delivery?.isResult == true }.count == 2,
                    "scheduled: Run now adds its reply under the last one with no second prompt bubble")
        let schedules = NativeScheduleStore(database: reopened.database)
        let runs = try schedules.all().flatMap { try schedules.runs(scheduleID: $0.id) }
        try require(runs.count == 2 && runs.allSatisfy { $0.startedAt != nil && $0.finishedAt != nil && $0.conversationID == conversationID },
                    "scheduled: the kept store holds the scheduled run and the Run now, each with its start and finish")
        let references = try reopened.taskReferences(conversationID: conversationID)
        let steps = references.compactMap { $0.snapshot?.checkpoint.steps }.first { !$0.isEmpty } ?? []
        try require(steps.count == 2 && steps.allSatisfy { $0.service == S.service && $0.line == "Count stock" && $0.tool == NativeToolEvalService.toolID },
                    "scheduled: the run kept both of its reads as steps of its service: \(steps)")
        try require(ScheduledRunSteps.grouped(steps).map(ScheduledRunSteps.line) == ["Count stock \"seed-trays\"", "Count stock \"plant-labels\""]
                    && ScheduledRunSteps.summary(steps) == "Used \(S.service) integration",
                    "scheduled: two different reads stay two lines, each with what it read, under the service's summary: \(ScheduledRunSteps.grouped(steps).map(ScheduledRunSteps.line))")
    }
}
