import Foundation

actor NativeTaskTracker {
    let repository: any NativeTaskProjectionRepository
    let client: NativeTaskClient
    let service: NativeTaskHandoffService
    let transport: NativeTaskEventTransport
    let configuredBase: @Sendable () -> URL?
    let onUpdate: @MainActor @Sendable ([NativeTaskMessageUpdate]) async -> Void
    private let instanceID = UUID()
    private var lease: NativeTaskStreamLease?
    private var progress = NativeTaskStreamProgress()
    private var batch: NativeTaskStreamBatch?
    private var stream: Task<Void, Never>?
    private var states: [String: NativeTaskReconciliation] = [:]
    private var references: [String: UUID] = [:]
    private var busy = false
    private var actions: Set<UUID> = []
    private var retryActive: Set<UUID> = []
    private var answerReceipts: [UUID: AnswerReceipt] = [:]
    private var ticks = 0
    private var nextStream: ContinuousClock.Instant?
    private var refreshAfter: [String: ContinuousClock.Instant] = [:]
    private var carriedOn: Set<String> = []
    private var settled: [Int64]?
    private var quietPasses = 0
    private var resting = false
    private var knownReferences: [NativeTaskReference]?
    private var knownProjections: [UUID: NativeTaskSavedProjection?] = [:]
    private(set) var fullPasses = 0
    var isResting: Bool { resting }
    static let quietLimit = 20

    init(repository: any NativeTaskProjectionRepository, client: NativeTaskClient,
         service: NativeTaskHandoffService, transport: NativeTaskEventTransport = .live,
         configuredBase: @escaping @Sendable () -> URL?,
         onUpdate: @escaping @MainActor @Sendable ([NativeTaskMessageUpdate]) async -> Void = { _ in }) {
        self.repository = repository
        self.client = client
        self.service = service
        self.transport = transport
        self.configuredBase = configuredBase
        self.onUpdate = onUpdate
    }

    func stop() {
        stream?.cancel()
        stream = nil
        if let lease { try? repository.releaseTaskStream(lease) }
        lease = nil
        batch = nil
        progress = NativeTaskStreamProgress()
        states = [:]
        references = [:]
        nextStream = nil
        refreshAfter = [:]
        settled = nil
        resting = false
        forgetSaved()
    }

    private func forgetSaved() {
        knownReferences = nil
        knownProjections = [:]
    }

    private func saved(_ id: UUID) throws -> NativeTaskSavedProjection? {
        if let known = knownProjections[id] { return known }
        let value = try repository.taskProjection(id: id)
        knownProjections[id] = .some(value)
        return value
    }

    private func configuredEngine() -> NativeTaskEngineIdentity? {
        configuredBase().flatMap { try? NativeTaskEngineIdentity($0) }
    }

    private func current(_ value: NativeTaskStreamLease) -> Bool {
        !Task.isCancelled && lease == value && configuredEngine() == value.engine
    }

    func tick() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            if let lease, try !repository.taskStreamIsCurrent(lease) { stop() }
            let token = try repository.taskChangeToken()
            let full = token == nil || token != settled || quietPasses >= Self.quietLimit
            if full { forgetSaved() }
            let all = try knownReferences ?? repository.taskReferences(conversationID: nil)
            knownReferences = all
            if full {
                quietPasses = 0
                fullPasses += 1
                var updates: [NativeTaskMessageUpdate] = []
                for reference in all {
                    let update = try? repository.projectTask(id: reference.id, snapshot: nil, cursor: 0,
                        connectionNote: try repository.taskProjection(id: reference.id)?.connectionNote,
                        lease: nil, generation: nil)
                    if let update { updates.append(update) }
                }
                if !updates.isEmpty { await onUpdate(updates) }
                if try repository.taskChangeToken() != token { forgetSaved() }
            } else {
                quietPasses += 1
                if resting, lease != nil, lease?.engine == configuredEngine() { return }
            }
            resting = false
            defer {
                let after = (try? repository.taskChangeToken()) ?? nil
                if after != token { forgetSaved() }
                settled = after == token ? after : nil
            }
            guard let engine = configuredEngine() else { stop(); return }
            if lease?.engine != engine {
                stop()
                lease = try repository.claimTaskStream(engine: engine, instanceID: instanceID)
                progress = NativeTaskStreamProgress(cursor: lease?.cursor ?? 0)
            }
            guard let lease else { return }
            let enrolled = all.filter {
                $0.engine == engine && $0.remoteTaskID != nil && (try? saved($0.id)) != nil
            }
            references = Dictionary(uniqueKeysWithValues: enrolled.map { ($0.remoteTaskID!, $0.id) })
            states = states.filter { references[$0.key] != nil }
            for reference in enrolled {
                let id = reference.remoteTaskID!
                let cached = try saved(reference.id)
                if states[id] == nil || cached?.snapshot?.state.isTerminal == true {
                    states[id] = NativeTaskReconciliation(taskID: id, cursor: cached?.cursor ?? 0,
                        terminal: cached?.snapshot?.state.isTerminal == true)
                }
            }
            if stream == nil && (nextStream == nil || ContinuousClock.now >= nextStream!) && enrolled.contains(where: { states[$0.remoteTaskID!]?.terminal != true }) {
                startStream(lease)
            }
            ticks += 1
            if ticks.isMultiple(of: 60) {
                for id in states.keys where states[id]?.terminal != true { states[id]?.invalidate() }
            }
            if batch == nil { batch = progress.beginBatch() }
            if let batch {
                for id in progress.remaining(in: batch).keys where references[id] == nil {
                    let deleted = all.first { $0.engine == engine && $0.remoteTaskID == id }
                    if let deleted, try repository.taskProjection(id: deleted.id) != nil { continue }
                    progress.acknowledge(taskID: id, in: batch)
                }
            }
            for reference in enrolled {
                guard current(lease) else { return }
                guard !actions.contains(reference.id), !retryActive.contains(reference.id), let id = reference.remoteTaskID else { continue }
                if states[id]?.terminal != true, refreshAfter[id].map({ ContinuousClock.now >= $0 }) ?? true,
                   let ticket = states[id]?.beginFetch() {
                    await refresh(reference, ticket: ticket, lease: lease)
                }
                await carryOn(reference)
                if let batch, let target = progress.remaining(in: batch)[id] {
                    if let saved = try repository.taskProjection(id: reference.id),
                       saved.snapshot?.state.isTerminal == true, saved.cursor < target {
                        _ = try repository.projectTask(id: reference.id, snapshot: nil, cursor: target,
                            connectionNote: saved.connectionNote, lease: lease, generation: nil)
                    }
                    if let saved = try repository.taskProjection(id: reference.id), saved.cursor >= target {
                        progress.acknowledge(taskID: id, in: batch)
                    }
                }
            }
            if let batch, progress.canCommit(batch), current(lease) {
                try repository.saveTaskCursor(batch.cursor, lease: lease, reset: false)
                if progress.committed(batch) { self.batch = nil }
            }
            if !states.isEmpty && states.values.allSatisfy(\.terminal), stream != nil {
                stream?.cancel()
                stream = nil
                _ = progress.replaceConnection()
                batch = nil
            }
            let retries = try repository.pendingTaskRetries()
            for intent in retries {
                guard current(lease) else { return }
                await deliverRetry(intent, lease: lease)
            }
            resting = retries.isEmpty && stream == nil && batch == nil && actions.isEmpty && retryActive.isEmpty
                && states.values.allSatisfy(\.terminal)
        } catch is CancellationError {
            stop()
        } catch {
            if let lease, !current(lease) { stop() }
        }
    }

    private func startStream(_ lease: NativeTaskStreamLease) {
        let connection = progress.replaceConnection()
        batch = nil
        for id in states.keys { states[id]?.invalidate() }
        stream = Task {
            do {
                for try await event in transport.events(lease.engine, progress.appliedCursor) {
                    guard current(lease), progress.connectionEpoch == connection else { return }
                    progress.receive(event, enrolled: references[event.taskID] != nil, connection: connection)
                    try states[event.taskID]?.receive(event)
                }
                streamEnded(lease, connection: connection, reset: false)
            } catch let error as NativeTaskHTTPError {
                streamEnded(lease, connection: connection, reset: error == .status(409))
            } catch {
                streamEnded(lease, connection: connection, reset: false)
            }
        }
    }

    private func streamEnded(_ lease: NativeTaskStreamLease, connection: UInt64, reset: Bool) {
        guard current(lease), progress.connectionEpoch == connection else { return }
        stream = nil
        nextStream = ContinuousClock.now.advanced(by: .seconds(2))
        if reset {
            try? repository.saveTaskCursor(0, lease: lease, reset: true)
            stop()
        }
    }

    private func refresh(_ reference: NativeTaskReference, ticket: NativeTaskSnapshotTicket,
                         lease: NativeTaskStreamLease) async {
        guard let id = reference.remoteTaskID else { return }
        var reservedGeneration: Int64?
        do {
            let generation = try repository.beginTaskRefresh(id: reference.id, lease: lease)
            reservedGeneration = generation
            guard current(lease) else { return }
            let snapshot = try await client.fetch(reference)
            guard current(lease), states[id]?.canApply(ticket, terminal: snapshot.state.isTerminal) == true else { return }
            if let update = try repository.projectTask(id: reference.id, snapshot: snapshot, cursor: ticket.cursor,
                connectionNote: nil, lease: lease, generation: generation) {
                _ = states[id]?.committed(ticket, terminal: snapshot.state.isTerminal)
                refreshAfter[id] = nil
                await onUpdate([update])
            } else {
                _ = states[id]?.committed(ticket, terminal: snapshot.state.isTerminal)
            }
        } catch is CancellationError {
            states[id]?.failed(ticket)
            if (try? repository.taskStreamIsCurrent(lease)) != true { stop() }
        } catch {
            guard current(lease) else { return }
            states[id]?.failed(ticket)
            refreshAfter[id] = ContinuousClock.now.advanced(by: .seconds(2))
            let note = (error as? NativeTaskHTTPError)?.localizedDescription ?? NativeTaskProjection.refreshFailedNote
            if let generation = reservedGeneration,
               let update = try? repository.projectTask(id: reference.id, snapshot: nil, cursor: 0,
                connectionNote: note, lease: lease, generation: generation) {
                await onUpdate([update])
            }
        }
    }

    private func actionSession(for reference: NativeTaskReference) throws -> NativeTaskStreamLease {
        guard !Task.isCancelled, let engine = configuredEngine(), engine == reference.engine else {
            throw NativeTaskError.engineChanged
        }
        if let lease, lease.engine == engine, try repository.taskStreamIsCurrent(lease) { return lease }
        stop()
        let session = try repository.claimTaskStream(engine: engine, instanceID: instanceID)
        lease = session
        progress = NativeTaskStreamProgress(cursor: session.cursor)
        return session
    }

    private func carryOn(_ reference: NativeTaskReference) async {
        guard reference.createRequest.workerType == "companion", !reference.cancelRequested,
              let saved = try? repository.taskProjection(id: reference.id)?.snapshot,
              NativeTaskProjection.carriesOn(saved), let decision = saved.decision,
              !carriedOn.contains(decision.id) else { return }
        if await decide(reference.id, choice: "continue") { carriedOn.insert(decision.id) }
    }

    private func stopBeforeStart(_ reference: NativeTaskReference) async {
        guard configuredEngine() != reference.engine, reference.remoteTaskID == nil, reference.snapshot == nil,
              reference.deliveryState == .pending, !reference.cancelRequested else { return }
        actions.insert(reference.id)
        defer { actions.remove(reference.id) }
        guard (try? await service.requestCancellation(reference.id)) != nil else { return }
        if let update = try? repository.projectTask(id: reference.id, snapshot: nil, cursor: 0,
            connectionNote: nil, lease: nil, generation: nil) { await onUpdate([update]) }
    }

    func cancel(_ id: UUID) async {
        guard !actions.contains(id), let reference = try? repository.taskReference(id: id) else { return }
        guard let lease = try? actionSession(for: reference) else {
            await stopBeforeStart(reference)
            return
        }
        actions.insert(id)
        defer { actions.remove(id) }
        if let remote = reference.remoteTaskID { states[remote]?.invalidate() }
        do {
            if ((try? repository.taskProjection(id: id)) ?? nil) == nil {
                _ = try? repository.projectTask(id: id, snapshot: nil, cursor: 0, connectionNote: nil, lease: nil, generation: nil)
            }
            do { _ = try repository.beginTaskRefresh(id: id, lease: lease) } catch NativeTaskError.persistenceUnavailable {}
            _ = try repository.requestTaskCancellation(id: id)
            if let update = try repository.projectTask(id: id, snapshot: nil, cursor: 0,
                connectionNote: nil, lease: lease, generation: nil) { await onUpdate([update]) }
            guard current(lease) else { return }
            _ = try await service.requestCancellation(id)
        } catch {}
        if let remote = reference.remoteTaskID { states[remote]?.invalidate() }
    }

    func fresh(_ id: UUID) async -> NativeTaskSnapshot? {
        guard let reference = try? repository.taskReference(id: id), let lease = try? actionSession(for: reference) else { return nil }
        guard let generation = try? repository.beginTaskRefresh(id: id, lease: lease), current(lease),
              let snapshot = try? await client.fetch(reference) else { return nil }
        if let update = try? repository.projectTask(id: id, snapshot: snapshot, cursor: 0,
            connectionNote: nil, lease: lease, generation: generation) { await onUpdate([update]) }
        return snapshot
    }

    func hold(_ id: UUID, resume: Bool) async -> NativeTaskSnapshot? {
        guard !actions.contains(id), let reference = try? repository.taskReference(id: id), !reference.cancelRequested,
              let lease = try? actionSession(for: reference) else { return nil }
        actions.insert(id)
        defer { actions.remove(id) }
        if let remote = reference.remoteTaskID { states[remote]?.invalidate() }
        defer { if let remote = reference.remoteTaskID { states[remote]?.invalidate() } }
        do {
            let generation = try repository.beginTaskRefresh(id: id, lease: lease)
            guard current(lease) else { return nil }
            let snapshot = resume ? try await client.resume(reference) : try await client.pause(reference)
            if let update = try? repository.projectTask(id: id, snapshot: snapshot, cursor: 0,
                connectionNote: nil, lease: lease, generation: generation) { await onUpdate([update]) }
            return snapshot
        } catch { return nil }
    }

    func retry(_ id: UUID) async {
        await decide(id, choice: "retry")
    }

    enum AnswerDelivery: Equatable, Sendable {
        case sent
        case waiting
        case dropped
    }

    private struct AnswerReceipt {
        var readers = 0
        var delivery: AnswerDelivery?
    }

    @discardableResult
    func decide(_ id: UUID, choice: String, expecting decisionID: String? = nil) async -> Bool {
        await answer(id, choice: choice, expecting: decisionID) != nil
    }

    func answer(_ id: UUID, choice: String, expecting decisionID: String? = nil) async -> AnswerDelivery? {
        guard !actions.contains(id), !retryActive.contains(id),
              let reference = try? repository.taskReference(id: id),
              let lease = try? actionSession(for: reference),
              let snapshot = try? repository.taskProjection(id: id)?.snapshot,
              snapshot.state == .needsDecision, let decision = snapshot.decision,
              decisionID == nil || decision.id == decisionID,
              decision.accepts(choice), !reference.cancelRequested else { return nil }
        do {
            if let remote = reference.remoteTaskID { states[remote]?.invalidate() }
            let intent = try repository.prepareTaskDecision(id: id, decisionID: decision.id, choice: choice)
            answerReceipts[intent.key, default: AnswerReceipt()].readers += 1
            defer {
                answerReceipts[intent.key]?.readers -= 1
                if answerReceipts[intent.key]?.readers == 0 { answerReceipts[intent.key] = nil }
            }
            if let update = try repository.projectTask(id: id, snapshot: nil, cursor: 0,
                connectionNote: nil, lease: lease, generation: nil) { await onUpdate([update]) }
            if let delivery = answerReceipts[intent.key]?.delivery { return delivery }
            return await deliverRetry(intent, lease: lease)
        } catch { return nil }
    }

    @discardableResult
    private func deliverRetry(_ intent: NativeTaskDecisionIntent, lease: NativeTaskStreamLease) async -> AnswerDelivery {
        let id = intent.referenceID
        guard let reference = try? repository.taskReference(id: id) else { return .waiting }
        guard !reference.cancelRequested else { try? repository.resolveTaskRetry(intent); return .dropped }
        if let delivery = answerReceipts[intent.key]?.delivery { return delivery }
        let idle = !retryActive.contains(id) && !actions.contains(id)
        guard idle, current(lease), reference.engine == lease.engine else { return .waiting }
        guard let saved = try? repository.taskProjection(id: id)?.snapshot else { return .waiting }
        guard saved.state == .needsDecision, let decision = saved.decision, decision.id == intent.decisionID,
              decision.accepts(intent.choice) else {
            try? repository.resolveTaskRetry(intent)
            return .dropped
        }
        retryActive.insert(id)
        defer { retryActive.remove(id) }
        if let remote = reference.remoteTaskID { states[remote]?.invalidate() }
        var delivery = AnswerDelivery.waiting
        do {
            let generation = try repository.beginTaskRefresh(id: id, lease: lease)
            guard current(lease) else { return .waiting }
            let snapshot = try await client.decide(reference, intent: intent, digest: decision.digest)
            delivery = .sent
            answerReceipts[intent.key]?.delivery = delivery
            guard current(lease) else { return delivery }
            if let update = try repository.projectTask(id: id, snapshot: snapshot, cursor: 0,
                connectionNote: nil, lease: lease, generation: generation) { await onUpdate([update]) }
            try repository.resolveTaskRetry(intent)
        } catch {}
        if let remote = reference.remoteTaskID { states[remote]?.invalidate() }
        return delivery
    }
}
