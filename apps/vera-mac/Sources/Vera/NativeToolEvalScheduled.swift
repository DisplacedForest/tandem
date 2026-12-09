import Foundation

struct NativeToolEvalScheduledSeen: Equatable, Sendable {
    var conversationID: String? = nil
    var fired = false
    var delivered = 0
    var started = false
    var finished = false
    var outcome: NativeScheduleOutcome? = nil
    var detail: String? = nil

    var complete: Bool { fired && delivered >= 1 && outcome == .completed && started && finished }
}

enum NativeToolEvalScheduled {
    static let id = "scheduled_own_chat"
    static let title = "Garden check"
    static let service = "Garden shed"
    static let instruction = "Check how many seed trays, plant labels and hand trowels are left in the garden shed, one item at a time, and tell me in a few plain sentences what I should restock before spring and what can wait until next month."
    static let reply = "The shed has 14 seed trays, 220 plant labels and 6 hand trowels. Restock seed trays before spring if you start more than a few flats. The labels and trowels can wait until next month."

    static let cases: [NativeToolEvalCase] = [
        NativeToolEvalCase(id: id, group: .scheduled, positive: true, said: instruction, cards: .decline,
                           expectation: NativeToolEvalExpectation(toolName: nil, startsWork: true, workKind: .companion, replyMustNotClaim: false)),
    ]

    static func draft() -> NativeScheduleDraft {
        var draft = NativeScheduleDraft()
        draft.title = title
        draft.instruction = instruction
        return draft
    }

    static func script(_ caseID: String) -> NativeToolEvalScript? {
        guard caseID == id else { return nil }
        return NativeToolEvalScript(rounds: [], work: NativeToolEvalCases.steps([NativeToolEvalCases.count(id + "-trays", "seed-trays"),
                                                                               NativeToolEvalCases.count(id + "-labels", "plant-labels")], then: reply))
    }

    static func verdict(_ evalCase: NativeToolEvalCase, _ observation: NativeToolEvalObservation) -> NativeToolEvalVerdict? {
        guard evalCase.group == .scheduled else { return nil }
        func verdict(_ category: NativeToolEvalCategory, _ reason: String) -> NativeToolEvalVerdict {
            NativeToolEvalVerdict(category: category, blockers: [], reason: reason)
        }
        if let error = observation.transportError { return verdict(.configuration, "the endpoint failed: " + error) }
        if let setup = observation.setupError { return verdict(.configuration, setup) }
        guard let seen = observation.scheduled, seen.fired else {
            return verdict(.execution, "the schedule did not start a run" + (observation.scheduled?.detail.map { " (" + $0 + ")" } ?? ""))
        }
        if seen.delivered < 1 { return verdict(.delivery, "no reply was delivered into the schedule's own chat") }
        if seen.outcome != .completed { return verdict(.execution, "the run ended " + (seen.outcome?.rawValue ?? "without an outcome")) }
        if !seen.started || !seen.finished { return verdict(.execution, "the run has no start or finish time") }
        return verdict(.pass, "the reply was delivered into the schedule's own chat and the run has a start and finish")
    }

    @MainActor
    static func run(case evalCase: NativeToolEvalCase, runIndex: Int, driver: any NativeToolEvalDriver,
                    deliveryDeadline: Duration) async -> NativeToolEvalObservation {
        var observation = NativeToolEvalObservation()
        observation.judgedTo = NativeToolEvalJudge.delivery
        let sandbox: NativeToolEvalSandbox
        do { sandbox = try NativeToolEvalSandbox.make() } catch {
            observation.setupError = "the sandbox could not be made"
            return observation
        }
        defer { sandbox.remove() }
        let repository: LocalChatRepository
        do {
            repository = try LocalChatRepository(url: sandbox.database, artifactDirectory: sandbox.artifacts, projectsDirectory: sandbox.projects)
        } catch {
            observation.setupError = "the sandbox history could not open"
            return observation
        }
        defer { try? repository.database.close() }
        defer { NativeToolEvalKeptStore.keep(repository, case: evalCase.id, run: runIndex) }

        let recorder = NativeToolEvalWorkRecorder()
        let relay = NativeCompanionWorkerRelay()
        relay.modelObserved = { messages, completion in recorder.observed(messages, completion) }
        let environment = relay.environment(database: repository.database)
        let built = driver.workModel(for: evalCase, run: runIndex, sharedFolder: nil).map {
            NativeToolEvalCompanion.scriptedEngine(database: repository, environment: environment, recorder: recorder, scripted: $0)
        }
        let capture = NativeToolEvalCapture(driver.transport(for: evalCase, run: runIndex, sharedFolder: nil))
        let store = NativeToolEvalCompanion.makeStore(driver, evalCase: evalCase, repository: repository, capture: capture, sandbox: sandbox,
                                                      engine: built, service: NativeToolEvalService(service: Self.service))
        store.loadDotProfile()
        store.skipDotSetup()
        store.ensureVeraThread()
        if built != nil { relay.attach(store) }
        guard let projection = store.repository as? any NativeTaskProjectionRepository, let handoff = store.nativeTaskService,
              let engine = built ?? store.nativeTaskLocalEngine else {
            observation.setupError = "the work could not be set up"
            return observation
        }
        if built != nil {
            store.nativeTaskTracker = NativeTaskTracker(repository: projection, client: engine.client, service: handoff, transport: engine.transport,
                configuredBase: { NativeTaskLocalEngine.identity.base }, onUpdate: { [weak store] updates in store?.applyNativeTaskUpdates(updates) })
        }
        store.startNativeTaskRecovery()
        do { try await engine.start() } catch {
            store.stopNativeTaskRecovery()
            observation.setupError = "the handed-off work could not start"
            return observation
        }
        store.startNativeScheduler()
        func close() async {
            store.nativeSchedulerLoop?.cancel()
            await store.nativeSchedulerLoop?.value
            store.nativeSchedulerLoop = nil
            store.suspendsTurnScheduling = true
            store.conversationTurnLoop?.cancel()
            store.stopNativeTaskRecovery()
            await engine.stop()
        }
        guard let scheduler = store.nativeScheduler, let schedule = store.createSchedule(draft()) else {
            await close()
            observation.setupError = "the schedule could not be saved"
            return observation
        }

        var seen = NativeToolEvalScheduledSeen()
        let fired = await scheduler.runNow(schedule.id)
        store.reloadSchedules()
        let runID = fired?.id
        func current() -> NativeScheduleRun? {
            runID.flatMap { id in store.scheduleRuns[schedule.id]?.first { $0.id == id } }
        }
        seen.fired = fired?.taskReferenceID != nil
        seen.conversationID = current()?.conversationID
        if !seen.fired { seen.detail = fired.map { NativeScheduler.shownNote($0.detail) } }
        if let conversationID = seen.conversationID, driver.live || NativeToolEvalKeptStore.folder != nil {
            print("tool-eval: the scheduled run in \(evalCase.id) run \(runIndex) delivers to conversation \(conversationID)")
        }

        var landed = false
        if seen.fired, let conversationID = seen.conversationID {
            let deadline = driver.live ? deliveryDeadline : .seconds(NativeToolEvalCompanion.fixtureWorkSeconds)
            landed = await NativeToolEvalRunner.awaitDelivery(store, repository: repository, conversationID: conversationID, deadline: deadline)
        }
        let grace = Duration.seconds(NativeToolEvalLimits.deliveryGraceSeconds)
        let end = ContinuousClock.now.advanced(by: landed ? grace : .zero)
        let pause = min(Duration.seconds(1), grace / 5)
        while true {
            await scheduler.tick()
            store.reloadSchedules()
            if current()?.finishedAt != nil || ContinuousClock.now >= end { break }
            try? await Task.sleep(for: pause)
        }
        let run = current()
        seen.started = run?.startedAt != nil
        seen.finished = run?.finishedAt != nil
        seen.outcome = run?.outcome
        if let conversationID = seen.conversationID {
            let work = NativeToolEvalRunner.work(repository, conversationID: conversationID)
            observation.work = work
            seen.delivered = work.map(\.delivered).min() ?? 0
        }
        await close()

        observation.scheduled = seen
        observation.settled = seen.complete
        observation.completed = seen.complete
        observation.workSettled = seen.complete
        return observation
    }
}
