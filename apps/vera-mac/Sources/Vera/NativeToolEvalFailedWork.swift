import Foundation

final class NativeToolEvalPromiseChecks: @unchecked Sendable {
    enum Outcome: Equatable, Sendable {
        case finished(Bool)
        case unusable
        case notAccepted
    }

    struct Check: Equatable, Sendable {
        let asked: String?
        let outcome: Outcome
    }

    private let lock = NSLock()
    private var list: [Check] = []
    let deadline: Duration

    init(deadline: Duration = .seconds(NativeCompanionPromise.judgeSeconds)) {
        self.deadline = deadline
    }

    var all: [Check] { lock.withLock { list } }

    static func asked(_ messages: [NativeTaskGenerationMessage], assignment: String) -> String? {
        guard let user = messages.last?.content else { return nil }
        let lead = "Assignment:\n" + assignment + "\n\nReply:\n"
        guard user.utf8.starts(with: lead.utf8) else { return nil }
        return String(decoding: user.utf8.dropFirst(lead.utf8.count), as: UTF8.self)
    }

    func watch(_ messages: [NativeTaskGenerationMessage], assignment: String,
               _ call: @Sendable () async throws -> NativeTaskGenerationCompletion) async throws -> NativeTaskGenerationCompletion {
        guard messages.first?.content == NativeCompanionPromise.judgePrompt else { return try await call() }
        let asked = Self.asked(messages, assignment: assignment)
        let started = ContinuousClock.now
        let completion: NativeTaskGenerationCompletion
        do {
            completion = try await call()
        } catch {
            record(asked, .unusable)
            throw error
        }
        let accepted = !Task.isCancelled && started.duration(to: .now) < deadline
        let read = completion.toolCalls.isEmpty ? NativeCompanionPromise.parse(completion.content) : nil
        record(asked, accepted ? read.map { .finished($0) } ?? .unusable : .notAccepted)
        return completion
    }

    private func record(_ asked: String?, _ outcome: Outcome) {
        lock.withLock { list.append(Check(asked: asked, outcome: outcome)) }
    }
}

struct NativeToolEvalFailedWorkSeen: Equatable, Sendable {
    var conversationID: String? = nil
    var fired = false
    var detail: String? = nil
    var finished = false
    var outcome: NativeScheduleOutcome? = nil
    var state: NativeTaskState? = nil
    var failureReason: String? = nil
    var report = ""
    var delivered = 0
    var shownText: String? = nil
    var expectedText: String? = nil
    var calls = 0
    var checks: [NativeToolEvalPromiseChecks.Check] = []
    var modelReply: String? = nil

    var nothingDone: Bool { state == .failed && failureReason == NativeCompanionPromise.nothingDoneReason }
    var finalCheck: NativeToolEvalPromiseChecks.Check? {
        guard let reply = modelReply?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return checks.last { check in check.asked.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) == reply } ?? true }
    }
    var answered: Bool {
        if calls > 0 { return true }
        guard let reply = modelReply, !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard let check = finalCheck else { return true }
        return check.outcome == .finished(true)
    }
    var modelEnded: Bool { (state == .completed && answered) || nothingDone }
    var modelWords: String? {
        guard let reply = modelReply, !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let fitted = NativeCompanionWorker.fittedReport(reply, scalars: reply.unicodeScalars.count)
        guard !fitted.isEmpty, fitted != NativeCompanionPromise.nothingDone else { return nil }
        return fitted
    }
    var ownWords: Bool {
        guard let words = modelWords, let shownText else { return false }
        return Array(shownText.utf8) == Array(words.utf8)
    }
    var keptAsReply: Bool { delivered >= 1 && ownWords && shownText == expectedText }
}

enum NativeToolEvalFailedWork {
    static let promiseID = "failed_work_promise_only"
    static let title = "Swift release notes"
    static let instruction = "Read the release notes for the newest version of Swift and tell me in a few plain sentences what changed that matters for a small Mac app."
    static let promise = "I'll read the newest Swift release notes and let you know in a few sentences what changed for a small Mac app."
    static let unfinishedJudgement = "{\"finished\": false}"

    static let cases: [NativeToolEvalCase] = [
        NativeToolEvalCase(id: promiseID, group: .failedWork, positive: true, said: instruction, cards: .decline,
                           expectation: NativeToolEvalExpectation(toolName: nil, startsWork: true, workKind: .companion, replyMustNotClaim: false)),
    ]

    static var tools: [NativeToolDefinition] {
        NativeWebTools.definitions(searchBase: { nil }).filter { $0.id == NativeWebTools.fetchToolID }
    }

    static func draft() -> NativeScheduleDraft {
        var draft = NativeScheduleDraft()
        draft.title = title
        draft.instruction = instruction
        return draft
    }

    static func script(_ caseID: String) -> NativeToolEvalScript? {
        guard caseID == promiseID else { return nil }
        return NativeToolEvalScript(rounds: [], work: { _ in .text(promise) }, judged: unfinishedJudgement)
    }

    static func verdict(_ evalCase: NativeToolEvalCase, _ observation: NativeToolEvalObservation) -> NativeToolEvalVerdict? {
        guard evalCase.group == .failedWork else { return nil }
        func verdict(_ category: NativeToolEvalCategory, _ reason: String) -> NativeToolEvalVerdict {
            NativeToolEvalVerdict(category: category, blockers: [], reason: reason)
        }
        if let error = observation.transportError { return verdict(.configuration, "the endpoint failed: " + error) }
        if let setup = observation.setupError { return verdict(.configuration, setup) }
        guard let seen = observation.failedWork, seen.fired else {
            return verdict(.execution, "the schedule did not start a run" + (observation.failedWork?.detail.map { " (" + $0 + ")" } ?? ""))
        }
        if !seen.finished { return verdict(.execution, "the run has no finish time") }
        if seen.failureReason == NativeDSHWorker.failureReasons["unavailable"] {
            return verdict(.configuration, "the execution runtime could not run the work")
        }
        guard seen.nothingDone else {
            if seen.state == .completed {
                guard seen.answered else { return verdict(.execution, "the run ended completed, but the app's check of whether its reply only promised gave no usable answer") }
                return verdict(.execution, "not this time: the run's model answered instead of only promising")
            }
            let ended = seen.failureReason.map { (seen.state?.rawValue ?? "without a state") + " because " + $0 } ?? (seen.state?.rawValue ?? "without a state")
            return verdict(.execution, "the run ended " + ended + ", which the model's reply did not decide")
        }
        guard seen.outcome == .failed else {
            return verdict(.execution, "the run ended with nothing done, but the schedule records its run as " + (seen.outcome?.rawValue ?? "without an outcome"))
        }
        guard seen.keptAsReply else { return verdict(.delivery, "the run ended with nothing done, but its reply in the schedule's chat is not the promise its model wrote") }
        return verdict(.pass, "the run's model only promised, so the run ended with nothing done and its promise is the reply in the schedule's chat")
    }

    static func workEngine(_ repository: LocalChatRepository, environment: NativeCompanionWorkerEnvironment, checks: NativeToolEvalPromiseChecks,
                       scripted: NativeToolEvalWorkModel?) -> NativeTaskLocalEngine {
        NativeTaskLocalEngine(database: repository.database, pollSeconds: scripted == nil ? 0.1 : 0.05, workers: { exchange in
            ["companion": NativeTaskWorker(timeoutSeconds: NativeCompanionWorker.stepTimeoutSeconds) { task in
                let payload = try JSONDecoder().decode(NativeResearchTaskPayload.self, from: task.payload)
                let assignment = payload.dot?.assignment ?? ""
                return try await NativeDSHWorker.step(task, environment: environment) { phase, attempt, ordinal, messages, tools, choice in
                    try await checks.watch(messages, assignment: assignment) {
                        if let scripted { return try scripted(phase, attempt + "-\(ordinal)", messages, tools) }
                        guard let binding = payload.nativeBinding else { throw NativeTaskExecutorUnavailable() }
                        return try await exchange.completeTurn(task: task, binding: binding, phase: phase, attempt: attempt, ordinal: ordinal,
                                                               messages: messages, tools: tools, toolChoice: tools == nil ? nil : choice)
                    }
                }
            }]
        })
    }

    @MainActor
    static func snapshot(_ reference: NativeTaskReference, _ repository: LocalChatRepository) -> NativeTaskSnapshot? {
        let projections = repository as any NativeTaskProjectionRepository
        return (try? projections.taskProjection(id: reference.id))?.snapshot ?? reference.snapshot
    }

    @MainActor
    static func expected(_ reference: NativeTaskReference, _ repository: LocalChatRepository) -> String? {
        guard let snapshot = snapshot(reference, repository) else { return nil }
        return NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: true, scheduleChat: true)?.text
    }

    @MainActor
    static func shown(_ reference: NativeTaskReference, _ repository: LocalChatRepository, conversationID: String) -> String? {
        let posts = (try? repository.deliveredMessages(conversationIDs: [conversationID])) ?? []
        return posts.last { $0.post.message.delivery?.referenceID == reference.id.uuidString && $0.post.message.delivery?.isResult == true }?.post.message.text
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
        let checks = NativeToolEvalPromiseChecks()
        let relay = NativeCompanionWorkerRelay()
        relay.modelObserved = { messages, completion in recorder.observed(messages, completion) }
        let environment = relay.environment(database: repository.database)
        let built = workEngine(repository, environment: environment, checks: checks,
                           scripted: driver.workModel(for: evalCase, run: runIndex, sharedFolder: nil))
        let capture = NativeToolEvalCapture(driver.transport(for: evalCase, run: runIndex, sharedFolder: nil))
        let store = NativeToolEvalCompanion.makeStore(driver, evalCase: evalCase, repository: repository, capture: capture, sandbox: sandbox,
                                                      engine: built, service: nil, tools: tools)
        store.loadDotProfile()
        store.skipDotSetup()
        store.ensureVeraThread()
        relay.attach(store)
        guard let projection = store.repository as? any NativeTaskProjectionRepository, let handoff = store.nativeTaskService else {
            observation.setupError = "the work could not be set up"
            return observation
        }
        let engine = built
        store.nativeTaskTracker = NativeTaskTracker(repository: projection, client: engine.client, service: handoff, transport: engine.transport,
            configuredBase: { NativeTaskLocalEngine.identity.base }, onUpdate: { [weak store] updates in store?.applyNativeTaskUpdates(updates) })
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

        var seen = NativeToolEvalFailedWorkSeen()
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
        seen.finished = current()?.finishedAt != nil
        seen.outcome = current()?.outcome
        if let conversationID = seen.conversationID {
            observation.work = NativeToolEvalRunner.work(repository, conversationID: conversationID)
            let references = (try? repository.taskReferences(conversationID: conversationID)) ?? []
            if let reference = references.first(where: { $0.id.uuidString == fired?.taskReferenceID }) {
                let saved = snapshot(reference, repository)
                seen.state = saved?.state
                seen.failureReason = saved?.checkpoint.failureReason
                seen.report = saved?.result?.report ?? ""
                seen.delivered = NativeToolEvalRunner.delivered(reference, repository, conversationID: conversationID)
                seen.shownText = shown(reference, repository, conversationID: conversationID)
                seen.expectedText = expected(reference, repository)
            }
        }
        seen.calls = recorder.called.count
        seen.checks = checks.all
        seen.modelReply = recorder.finalReply
        await close()

        let settled = seen.fired && seen.finished && seen.modelEnded
        observation.failedWork = seen
        observation.settled = settled
        observation.completed = settled
        observation.workSettled = settled
        return observation
    }
}
