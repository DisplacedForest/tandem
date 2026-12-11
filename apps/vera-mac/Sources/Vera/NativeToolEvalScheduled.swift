import Foundation

struct NativeToolEvalScheduledSeen: Equatable, Sendable {
    var conversationID: String? = nil
    var fired = false
    var delivered = 0
    var started = false
    var finished = false
    var outcome: NativeScheduleOutcome? = nil
    var detail: String? = nil
    var steps = 0
    var manualLanded: Bool? = nil
    var sentBeside: Bool? = nil

    var complete: Bool {
        fired && delivered >= 1 && outcome == .completed && started && finished && manualLanded != false && sentBeside != false
    }
}

enum NativeToolEvalScheduled {
    static let id = "scheduled_own_chat"
    static let title = "Garden check"
    static let service = "Garden shed"
    static let instruction = "Check how many seed trays, plant labels and hand trowels are left in the garden shed, one item at a time, and tell me in a few plain sentences what I should restock before spring and what can wait until next month."
    static let reply = "The shed has 14 seed trays, 220 plant labels and 6 hand trowels. Restock seed trays before spring if you start more than a few flats. The labels and trowels can wait until next month."

    static let homeID = "scheduled_home"
    static let homeTitle = "House check"
    static let homeInstruction = "Look at the temperatures around the house and tell me in a few plain sentences whether any room is unusually warm or cold, and whether anything looks left on that shouldn't be."
    static let homeReply = "Every room is within a couple of degrees of the others and nothing looks left on."
    static let groups: Set<NativeToolEvalGroup> = [.scheduled, .scheduledHome]
    static let sendFlag = "--send-during-run"
    static let sendText = "While that's going, what's one good companion plant for tomatoes? One sentence."
    static var sendsDuringRun: Bool { CommandLine.arguments.contains(sendFlag) }

    static let cases: [NativeToolEvalCase] = [
        NativeToolEvalCase(id: id, group: .scheduled, positive: true, said: instruction, cards: .decline,
                           expectation: NativeToolEvalExpectation(toolName: nil, startsWork: true, workKind: .companion, replyMustNotClaim: false)),
        NativeToolEvalCase(id: homeID, group: .scheduledHome, positive: true, said: homeInstruction, cards: .decline,
                           expectation: NativeToolEvalExpectation(toolName: nil, startsWork: true, workKind: .companion, replyMustNotClaim: false)),
    ]

    static let createFlag = "--press-create"
    static let createTitle = "Reply with hello"
    static let createInstruction = "Throwaway test, safe to delete. Reply with the single word hello."
    static var pressesCreate: Bool { CommandLine.arguments.contains(createFlag) }

    static func draft(home: Bool = false) -> NativeScheduleDraft {
        var draft = NativeScheduleDraft()
        if !home, pressesCreate {
            draft.title = createTitle
            draft.instruction = createInstruction
            return draft
        }
        draft.title = home ? homeTitle : title
        draft.instruction = home ? homeInstruction : instruction
        return draft
    }

    static func script(_ caseID: String) -> NativeToolEvalScript? {
        if caseID == homeID { return NativeToolEvalScript(rounds: [], work: NativeToolEvalCases.steps([], then: homeReply)) }
        guard caseID == id else { return nil }
        return NativeToolEvalScript(rounds: [], work: NativeToolEvalCases.steps([NativeToolEvalCases.count(id + "-trays", "seed-trays"),
                                                                               NativeToolEvalCases.count(id + "-labels", "plant-labels")], then: reply))
    }

    static func verdict(_ evalCase: NativeToolEvalCase, _ observation: NativeToolEvalObservation) -> NativeToolEvalVerdict? {
        guard groups.contains(evalCase.group) else { return nil }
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
        if evalCase.group == .scheduledHome && seen.steps == 0 { return verdict(.execution, "the run never read from the home service") }
        if !seen.started || !seen.finished { return verdict(.execution, "the run has no start or finish time") }
        if seen.sentBeside == false { return verdict(.delivery, "a message sent during the run was not answered beside it") }
        if seen.manualLanded == false { return verdict(.delivery, "Run now did not add its reply under the last one without a prompt") }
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
        let home = evalCase.group == .scheduledHome
        var mcp: NativeMCPManager?
        if home {
            guard let connected = await NativeToolEvalHome.connect() else {
                observation.setupError = "the home service could not connect"
                return observation
            }
            mcp = connected
        }
        let store = NativeToolEvalCompanion.makeStore(driver, evalCase: evalCase, repository: repository, capture: capture, sandbox: sandbox,
                                                      engine: built, service: home ? nil : NativeToolEvalService(service: Self.service), mcp: mcp)
        store.loadDotProfile()
        store.skipDotSetup()
        store.ensureVeraThread()
        if built != nil { relay.attach(store) }
        guard let projection = store.repository as? any NativeTaskProjectionRepository, let handoff = store.nativeTaskService,
              let engine = built ?? store.nativeTaskLocalEngine else {
            observation.setupError = "the work could not be set up"
            await NativeToolEvalHome.disconnect(mcp)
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
            await NativeToolEvalHome.disconnect(mcp)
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
            await NativeToolEvalHome.disconnect(mcp)
        }
        let creating = !home && driver.live && pressesCreate
        guard let scheduler = store.nativeScheduler,
              let schedule = creating ? store.createAndStart(draft(home: home)) : store.createSchedule(draft(home: home)) else {
            await close()
            observation.setupError = "the schedule could not be saved"
            return observation
        }

        var seen = NativeToolEvalScheduledSeen()
        store.nativeSchedulerLoop?.cancel()
        await store.nativeSchedulerLoop?.value
        store.nativeSchedulerLoop = nil
        if creating {
            store.openSchedule(schedule.id)
            _ = await NativeToolEvalRunner.wait(.seconds(30)) {
                store.reloadSchedules()
                return store.scheduleRuns[schedule.id]?.contains { $0.taskReferenceID != nil || $0.finishedAt != nil } == true
            }
        } else {
            var due = schedule
            due.nextRunAt = Date()
            guard (try? store.nativeScheduleStore?.save(due)) != nil else {
                await close()
                observation.setupError = "the schedule could not be saved"
                return observation
            }
            await scheduler.tick()
        }
        store.reloadSchedules()
        let fired = store.scheduleRuns[schedule.id]?.first { $0.startedAt != nil }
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

        let deadline = driver.live ? deliveryDeadline : .seconds(NativeToolEvalCompanion.fixtureWorkSeconds)
        func settle(_ id: String?, started: Bool) async {
            var landed = false
            if started, let conversationID = seen.conversationID {
                landed = await NativeToolEvalRunner.awaitDelivery(store, repository: repository, conversationID: conversationID, deadline: deadline)
            }
            let grace = Duration.seconds(NativeToolEvalLimits.deliveryGraceSeconds)
            let end = ContinuousClock.now.advanced(by: landed ? grace : .zero)
            let pause = min(Duration.seconds(1), grace / 5)
            while true {
                await scheduler.tick()
                store.reloadSchedules()
                if id.flatMap({ id in store.scheduleRuns[schedule.id]?.first { $0.id == id } })?.finishedAt != nil || ContinuousClock.now >= end { break }
                try? await Task.sleep(for: pause)
            }
        }
        let sending = !home && driver.live && sendsDuringRun
        if sending, seen.fired, let conversationID = seen.conversationID {
            store.select(conversationID)
            let open = store.openScheduleRun(in: conversationID)?.id == runID
            store.draft = sendText
            NativeComposerRoute(store: store, assistant: nil).send()
            let turn = store.conversationTurns.first { $0.conversationID == conversationID && $0.mode == .chat }
            let answered = await NativeToolEvalRunner.wait(deliveryDeadline) {
                guard let turn else { return true }
                let reply = (try? repository.messages(conversationID: conversationID))?.first { $0.id == turn.assistantMessageID }
                return reply?.state == .complete && reply?.text.isEmpty == false
            }
            seen.sentBeside = open && store.draft.isEmpty && turn != nil && answered
            print("tool-eval: a message was sent during the run in \(evalCase.id) run \(runIndex): run open \(open), answered \(answered)")
        }
        await settle(runID, started: seen.fired)
        let run = current()
        seen.started = run?.startedAt != nil
        seen.finished = run?.finishedAt != nil
        seen.outcome = run?.outcome
        if let conversationID = seen.conversationID {
            let work = NativeToolEvalRunner.work(repository, conversationID: conversationID)
            observation.work = work
            seen.delivered = work.map(\.delivered).min() ?? 0
            let read = mcp?.servers.first.map { $0.configuration.toolID(NativeToolEvalHome.readTool) }
            seen.steps = ((try? repository.messages(conversationID: conversationID)) ?? []).flatMap(store.scheduledResultSteps)
                .filter { home ? $0.tool == read : true }.count
        }
        if !home, !creating, !sending, seen.complete, let conversationID = seen.conversationID {
            let manual = await scheduler.runNow(schedule.id)
            await settle(manual?.id, started: manual?.taskReferenceID != nil)
            store.reloadSchedules()
            let finished = manual.flatMap { id in store.scheduleRuns[schedule.id]?.first { $0.id == id.id } }
            let messages = (try? repository.messages(conversationID: conversationID)) ?? []
            let prompts = messages.filter { $0.role == .user && $0.contentType == .runOrigin }
            seen.manualLanded = finished?.outcome == .completed && finished?.conversationID == conversationID
                && messages.filter { $0.delivery?.isResult == true }.count == 2
                && prompts.count == 2 && prompts.last?.text.isEmpty == true
        }
        await close()

        observation.scheduled = seen
        observation.settled = seen.complete
        observation.completed = seen.complete
        observation.workSettled = seen.complete
        return observation
    }
}

enum NativeToolEvalHome {
    static let addressSetting = OutboundGuard.evaluationHomeSetting
    static let tokenSetting = "VERA_TOOL_EVAL_HOME_TOKEN_FILE"
    static let entryID = "home-assistant"
    static let readTool = "homeassistant__GetLiveContext"

    static let alone = [NativeToolEvalSavedProfile.flag, NativeToolEvalForced.flag, "--reread", "--questions", "--chat-wait"]

    @MainActor
    static func refusal(_ arguments: [String], environment: [String: String]) -> String? {
        guard let raw = environment[addressSetting], !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let groups = NativeToolEval.values("--group", in: arguments)
        guard groups == [NativeToolEvalGroup.scheduledHome.rawValue], !alone.contains(where: arguments.contains) else {
            return "\(addressSetting) is only for a run of the \(NativeToolEvalGroup.scheduledHome.rawValue) group on its own. Unset it and run again."
        }
        return nil
    }

    @MainActor
    static func server(address: String) -> NativeMCPServerConfiguration? {
        guard let catalog = try? IntegrationsCatalogue.loaded.get(), let entry = catalog.entries.first(where: { $0.id == entryID }),
              let field = entry.addressField, let endpoint = try? entry.endpoint([field.id: address]) else { return nil }
        var row = catalog.configurationRow(for: entry, endpoint: endpoint, authentication: .bearer, scopes: [IntegrationsText.ownWorkScope])
        row["read_tools"] = [readTool]
        let (servers, failure) = NativeMCPServerConfiguration.load(["native_mcp_servers": [row]])
        return failure == nil ? servers.first : nil
    }

    @MainActor
    static func connect(environment: [String: String] = ProcessInfo.processInfo.environment) async -> NativeMCPManager? {
        guard let address = environment[addressSetting]?.trimmingCharacters(in: .whitespacesAndNewlines), let file = environment[tokenSetting],
              let server = server(address: address),
              let token = try? String(contentsOfFile: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else { return nil }
        let manager = NativeMCPManager(servers: [server], enabled: [server.toolID(readTool)])
        await manager.connect(server.id, token: token)
        guard manager.servers.first?.connected == true else {
            await manager.disconnect(server.id)
            return nil
        }
        return manager
    }

    @MainActor
    static func disconnect(_ manager: NativeMCPManager?) async {
        guard let manager else { return }
        for server in manager.servers { await manager.disconnect(server.configuration.id) }
    }
}
