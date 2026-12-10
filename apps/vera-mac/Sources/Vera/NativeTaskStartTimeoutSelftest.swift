import Foundation
import GRDB

final class NativeTaskHeldOutbox: NativeTaskRepository, @unchecked Sendable {
    let base: LocalChatRepository
    private let lock = NSLock()
    private var hold: TimeInterval = 0
    private var failing = false

    func failReads(_ on: Bool) { lock.withLock { failing = on } }

    init(_ base: LocalChatRepository) { self.base = base }

    func holdNextWrite(_ seconds: TimeInterval) { lock.withLock { hold = seconds } }

    func prepareTaskReference(origin: NativeTaskOrigin, engine: NativeTaskEngineIdentity, request: NativeResearchTaskRequest,
                              profile: NativeTaskProfileBinding?, options: NativeTaskResearchOptions) throws -> NativeTaskReference {
        let wait = lock.withLock { () -> TimeInterval in
            defer { hold = 0 }
            return hold
        }
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        return try base.prepareTaskReference(origin: origin, engine: engine, request: request, profile: profile, options: options)
    }
    func taskReferences(conversationID: String?) throws -> [NativeTaskReference] {
        if lock.withLock({ failing }) { throw NativeTaskError.persistenceUnavailable }
        return try base.taskReferences(conversationID: conversationID)
    }
    func taskReference(id: UUID) throws -> NativeTaskReference? { try base.taskReference(id: id) }
    func acknowledgeTaskReference(id: UUID, snapshot: NativeTaskSnapshot) throws -> NativeTaskReference { try base.acknowledgeTaskReference(id: id, snapshot: snapshot) }
    func failTaskDelivery(id: UUID, permanent: Bool, message: String) throws -> NativeTaskReference {
        try base.failTaskDelivery(id: id, permanent: permanent, message: message)
    }
    func requestTaskCancellation(id: UUID) throws -> NativeTaskReference { try base.requestTaskCancellation(id: id) }
    func acknowledgeTaskCancellation(id: UUID, snapshot: NativeTaskSnapshot) throws -> NativeTaskReference {
        try base.acknowledgeTaskCancellation(id: id, snapshot: snapshot)
    }
    func prepareTaskChange(id: UUID, change: NativeTaskPendingChange, engine: NativeTaskEngineIdentity, request: NativeResearchTaskRequest,
                           profile: NativeTaskProfileBinding?, options: NativeTaskResearchOptions) throws -> NativeTaskReference? {
        try base.prepareTaskChange(id: id, change: change, engine: engine, request: request, profile: profile, options: options)
    }
    func saveTaskChange(id: UUID, change: NativeTaskPendingChange) throws -> NativeTaskReference { try base.saveTaskChange(id: id, change: change) }
    func withdrawTaskChange(id: UUID) throws -> Bool { try base.withdrawTaskChange(id: id) }
}

final class NativeTaskStartPacing: @unchecked Sendable {
    private let lock = NSLock()
    private var handOff: TimeInterval = 0
    private var saving: TimeInterval = 0
    private var failures = 0
    private var refusal: String?

    func refuseLate(_ message: String?) { lock.withLock { refusal = message } }

    var lateRefusal: String? { lock.withLock { refusal } }

    func set(handOff: TimeInterval = 0, saving: TimeInterval = 0, failures: Int = 0) {
        lock.withLock {
            self.handOff = handOff
            self.saving = saving
            self.failures = failures
        }
    }

    var handOffDelay: TimeInterval { lock.withLock { handOff } }
    func takeSavingDelay() -> TimeInterval {
        lock.withLock {
            defer { saving = 0 }
            return saving
        }
    }

    func failOnce() -> Bool {
        lock.withLock {
            guard failures > 0 else { return false }
            failures -= 1
            return true
        }
    }
}

@MainActor
enum NativeTaskStartTimeoutSelftest {
    static let require = NativeTaskFixture.require
    static let budget = Duration.milliseconds(200)

    struct Harness {
        let repository: LocalChatRepository
        let held: NativeTaskHeldOutbox
        let service: NativeTaskHandoffService
        let tool: NativeToolDefinition
        let origin: NativeTaskOrigin
        let pacing: NativeTaskStartPacing
    }

    static func harness(_ repository: LocalChatRepository, origin given: NativeTaskOrigin? = nil) throws -> Harness {
        let engine = NativeTaskLocalEngine(database: repository.database, pollSeconds: 60, workers: { _ in
            ["document": NativeTaskWorker(timeoutSeconds: 60) { task in NativeTaskStepResult(checkpoint: task.checkpoint) }]
        })
        let pacing = NativeTaskStartPacing()
        let inner = engine.client
        let client = NativeTaskClient { method, url, body, timeout in
            if pacing.failOnce() { throw NativeTaskHTTPError.unavailable }
            return try await inner.request(method, url, body, timeout)
        }
        let held = NativeTaskHeldOutbox(repository)
        let service = NativeTaskHandoffService(repository: held, client: client, configuredBase: { NativeTaskLocalEngine.identity.base })
        let origin = try given ?? NativeTaskFixture.origin(repository)
        let tool = NativeTaskTools.definition(service: service, origin: origin, profile: nil,
            allowedWorkerTypes: { ["general"] },
            general: { assignment in
                let wait = pacing.handOffDelay
                if let refusal = pacing.lateRefusal {
                    await Task.detached { try? await Task.sleep(for: .seconds(wait)) }.value
                    throw NativeToolError.failed(refusal)
                }
                if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
                return try NativeResearchTaskRequest(objective: assignment, deliverables: [], workerType: "document", title: "Seed list")
            },
            didSave: { _ in
                let wait = pacing.takeSavingDelay()
                if wait > 0 { await Task.detached { try? await Task.sleep(for: .seconds(wait)) }.value }
            })
        return Harness(repository: repository, held: held, service: service, tool: tool, origin: origin, pacing: pacing)
    }

    static func call(_ harness: Harness, _ objective: String, position: Int, title: String? = nil,
                     repeats: NativeToolRepeatSink = NativeToolRepeatSink()) async throws -> NativeJSONValue {
        var given: [String: NativeJSONValue] = ["worker_type": .string("general"), "objective": .string(objective),
                                                NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)]
        if let title { given["title"] = .string(title) }
        let arguments = given
        return try await NativeToolCallContext.$repeats.withValue(repeats) { try await NativeToolCallContext.$activityID.withValue("call-\(position)") { try await NativeToolCallContext.$otherToolRan.withValue(false) {
            try await NativeToolCallContext.$sameToolOrdinal.withValue(position) {
                try await NativeToolLoop.timed(harness.tool, arguments: arguments, timeout: budget) {
                    try await harness.tool.execute(arguments)
                }
            }
        } } }
    }

    static func counts(_ harness: Harness) async throws -> (rows: Int, tasks: Int, keyed: Bool) {
        try await harness.repository.database.read { db in
            let rows = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM native_task_outbox") ?? 0
            let tasks = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM native_engine_tasks") ?? 0
            let unkeyed = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM native_engine_tasks WHERE creation_key NOT IN (SELECT id FROM native_task_outbox)
                """) ?? 0
            return (rows, tasks, unkeyed == 0)
        }
    }

    static func message(_ value: NativeJSONValue) -> (text: String?, started: Bool?) {
        guard case .object(let object) = value else { return (nil, nil) }
        var text: String?
        if case .string(let given)? = object["message"] { text = given }
        var started: Bool?
        if case .bool(let given)? = object["started"] { started = given }
        return (text, started)
    }

    static func failure(_ work: () async throws -> NativeJSONValue) async -> Error? {
        do { _ = try await work(); return nil } catch { return error }
    }

    static func run() async throws {
        try await savedJustBeforeTheTimeout()
        try await savedAfterTheSettleBound()
        try await timedOutBeforeAnythingWasSaved()
        try await savedWhileUnresolved()
        try await repeatsAndDifferentWork()
        try await transientFailureAndRelaunch()
        try await repeatsThatDifferOnlyInForm()
        try await unreadableRecordsNeverResubmit()
        try await aRealRefusalKeepsItsReason()
        try await ordinaryToolsKeepTheirTimeout()
    }

    static func savedJustBeforeTheTimeout() async throws {
        let h = try harness(LocalChatRepository(inMemory: true))
        h.pacing.set(saving: 0.3)
        let value = try await call(h, "List the seeds to buy for spring.", position: 0)
        let seen = message(value)
        let after = try await counts(h)
        try require(seen.text == NativeTaskTools.startTheRest && seen.started == true,
                    "Work saved just before the budget ran out is reported as saved, not as a timeout: \(value)")
        try require(after.rows == 1 && after.tasks == 1 && after.keyed, "It leaves one saved row and one piece of work under that row's key: \(after)")
        let again = try await call(h, "List the seeds to buy for spring.", position: 1)
        let later = try await counts(h)
        try require(message(again).started == true && later.rows == 1 && later.tasks == 1,
                    "Repeating the same start in the same reply reuses it, so there's still one piece of work: \(later)")
    }

    static func savedAfterTheSettleBound() async throws {
        let h = try harness(LocalChatRepository(inMemory: true))
        h.pacing.set(saving: 1.0)
        let started = ContinuousClock.now
        let value = try await call(h, "Plan the spring beds.", position: 0)
        let waited = started.duration(to: .now)
        let after = try await counts(h)
        try require(message(value).text == NativeTaskTools.startTheRest && after.rows == 1 && after.tasks == 1,
                    "When the work outlasts the wait, the saved row is found and reported as saved: \(value)")
        try require(waited < budget * 4, "The wait after the budget is bounded by the tool's own budget: \(waited)")
    }

    static func timedOutBeforeAnythingWasSaved() async throws {
        let h = try harness(LocalChatRepository(inMemory: true))
        h.pacing.set(handOff: 1.0)
        let value = try await call(h, "Sort the seed packets.", position: 0)
        let seen = message(value)
        let after = try await counts(h)
        try require(seen.text == NativeTaskTools.notStartedInTime && seen.started == false,
                    "A start stopped before anything was saved tells the model it did not start: \(value)")
        try require(after.rows == 0 && after.tasks == 0, "Nothing is saved and nothing runs: \(after)")
    }

    static func savedWhileUnresolved() async throws {
        let h = try harness(LocalChatRepository(inMemory: true))
        h.held.holdNextWrite(1.0)
        let first = await failure { try await call(h, "Water the seedlings.", position: 0) }
        try require(first is NativeTaskUnconfirmed && NativeChatEffects.timedOut(first!),
                    "When nothing can be confirmed in time, the result is unconfirmed, not a failure: \(String(describing: first))")
        let retry = await failure { try await call(h, "Water the seedlings.", position: 1) }
        let during = try await counts(h)
        try require(retry is NativeTaskUnconfirmed && during.rows == 0 && during.tasks == 0,
                    "Asking for the same start again while it's unresolved doesn't submit it again: \(during)")
        try await Task.sleep(for: .seconds(1.2))
        let confirming = NativeToolRepeatSink()
        let settled = try await call(h, "Water the seedlings.", position: 2, repeats: confirming)
        try require(confirming.reused && confirming.confirmed == ["call-0"],
                    "When a repeat finds the start that was unconfirmed, that earlier start is the one recorded as made: \(confirming.confirmed)")
        let after = try await counts(h)
        try require(message(settled).text == NativeTaskTools.startTheRest && after.rows == 1 && after.tasks == 1 && after.keyed,
                    "Once the held start lands, the same start is reported as saved and there's one piece of work: \(after)")
        let outcome = NativeChatEffects.settlement(for: first!, boundary: NativeEffectBoundary(), marks: false)
        try require(outcome == .uncertain("timeout"), "An unconfirmed start keeps its uncertain record: \(outcome)")
    }

    static func repeatsAndDifferentWork() async throws {
        let h = try harness(LocalChatRepository(inMemory: true))
        _ = try await call(h, "Order more seed trays.", position: 0)
        _ = try await call(h, "Book a soil test.", position: 1)
        let after = try await counts(h)
        try require(after.rows == 2 && after.tasks == 2, "Two different pieces of work in one reply both start: \(after)")
        _ = try await call(h, "Order more seed trays.", position: 2)
        let repeated = try await counts(h)
        try require(repeated.rows == 2 && repeated.tasks == 2, "A repeat of the first one, at a new position, starts nothing new: \(repeated)")
    }

    static func transientFailureAndRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("start-timeout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("chat.sqlite")
        let first = try NativeTaskFixture.repository(file)
        let h = try harness(first)
        h.pacing.set(saving: 0.3, failures: 1)
        let value = try await call(h, "Repot the tomatoes.", position: 0)
        let seen = message(value)
        let before = try await counts(h)
        try require(seen.text == NativeTaskTools.startTheRest && seen.started == false,
                    "A start that couldn't be handed over yet is reported as saved, not as failed or not started: \(value)")
        try require(before.rows == 1 && before.tasks == 0 && (try first.taskReferences().first?.deliveryState) == .pending,
                    "The row stays pending: \(before)")
        try first.database.close()
        let reopened = try NativeTaskFixture.repository(file)
        let relaunched = try harness(reopened, origin: h.origin)
        await relaunched.service.recoverPending()
        await relaunched.service.recoverPending()
        let after = try await counts(relaunched)
        try require(after.rows == 1 && after.tasks == 1 && after.keyed && (try reopened.taskReferences().first?.deliveryState) == .accepted,
                    "After a relaunch, recovery starts exactly one piece of work under the row's key: \(after)")
        try reopened.database.close()
    }

    static func repeatsThatDifferOnlyInForm() async throws {
        let h = try harness(LocalChatRepository(inMemory: true))
        let firstRepeats = NativeToolRepeatSink()
        _ = try await call(h, "Order more seed trays.", position: 0, repeats: firstRepeats)
        let repeats = NativeToolRepeatSink()
        let again = try await call(h, "  Order more seed trays.\n", position: 1, title: "Seed trays", repeats: repeats)
        let after = try await counts(h)
        guard case .object(let fields) = again else { throw NativeTaskFixture.Failure.assertion("A repeat answers with an object") }
        try require(after.rows == 1 && after.tasks == 1 && repeats.reused && repeats.confirmed.isEmpty && !firstRepeats.reused,
                    "A repeat that differs only in spacing or an added title reuses the first start and isn't a second change: \(after)")
        try require(Set(fields.keys) == ["message", "started"], "Nothing internal is added to what the model and the action row see: \(again)")
    }

    static func unreadableRecordsNeverResubmit() async throws {
        let h = try harness(LocalChatRepository(inMemory: true))
        _ = try await call(h, "Book a soil test.", position: 0)
        h.held.failReads(true)
        let repeated = await failure { try await call(h, "Book a soil test.", position: 1) }
        h.held.failReads(false)
        let after = try await counts(h)
        try require(repeated is NativeTaskUnconfirmed && after.rows == 1 && after.tasks == 1,
                    "When the saved record can't be read, a repeat is unconfirmed and starts nothing new: \(after)")
    }

    static func aRealRefusalKeepsItsReason() async throws {
        let h = try harness(LocalChatRepository(inMemory: true))
        let reason = "Nothing was started, because the brief couldn't be prepared."
        h.pacing.set(handOff: 0.3)
        h.pacing.refuseLate(reason)
        let refused = await failure { try await call(h, "Plant the garlic.", position: 0) }
        let after = try await counts(h)
        guard case .failed(let detail)? = refused as? NativeToolError else {
            throw NativeTaskFixture.Failure.assertion("A late refusal is reported as itself: \(String(describing: refused))")
        }
        try require(detail == reason && after.rows == 0, "A refusal that lands after the deadline keeps its own reason: \(detail)")
    }

    static func ordinaryToolsKeepTheirTimeout() async throws {
        let plain = NativeToolDefinition(id: "slow", name: "slow", title: "Slow", description: "", parameters: .object([:]),
                                         confirmation: .none, isAvailable: { true }, execute: { _ in .null })
        let error = await failure {
            try await NativeToolLoop.timed(plain, arguments: [:], timeout: budget) {
                try await Task.sleep(for: .seconds(1))
                return .null
            }
        }
        try require(NativeChatEffects.timedOut(error ?? CancellationError()), "Other tools still report a plain timeout: \(String(describing: error))")
    }
}
