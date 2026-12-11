import Foundation
import GRDB

final class NativeWorkStopGate: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Bool] = [:]
    private var pause: Double = 0

    subscript(_ key: String) -> Bool {
        get { lock.withLock { values[key] ?? false } }
        set { lock.withLock { values[key] = newValue } }
    }

    var pauseSeconds: Double {
        get { lock.withLock { pause } }
        set { lock.withLock { pause = newValue } }
    }
}

@MainActor
enum NativeWorkStopSelftest {
    typealias Delivery = NativeTaskDeliverySelftest
    static let require = NativeTaskFixture.require
    nonisolated static let down = "down"
    nonisolated static let otherEngine = "elsewhere"
    nonisolated static let release = "release"

    @MainActor
    final class Rig {
        let repository: LocalChatRepository
        let harness: NativeTaskEngineHarness
        let counter = NativeTaskEngineCounter()
        let gate = NativeWorkStopGate()
        let service: NativeTaskHandoffService
        let tracker: NativeTaskTracker
        let store: ChatStore
        let box = Delivery.StoreBox()
        let origins: [NativeTaskOrigin]
        let conversationID: String
        private var loops: [Task<Void, Never>] = []
        private var tracking: Task<Void, Never>?

        init(origins count: Int = 1, saved url: URL? = nil, reopening earlier: Rig? = nil) throws {
            let repository = try url.map { try LocalChatRepository(url: $0, artifactDirectory: Delivery.scratch) } ?? Delivery.memoryRepository()
            self.repository = repository
            conversationID = earlier?.conversationID ?? UUID().uuidString
            let gate = self.gate
            harness = try NativeTaskEngineHarness.make(repository: repository, counter: counter) { job in
                if job.phase == "outline" {
                    return "{\"sections\":[{\"heading\":\"Week one\",\"instructions\":\"List the books\"},{\"heading\":\"Week two\",\"instructions\":\"List the books\"}]}"
                }
                if job.phase.hasPrefix("draft") || job.phase.hasPrefix("revise") {
                    try await Task.sleep(for: .seconds(3600))
                    return ""
                }
                while !gate[NativeWorkStopSelftest.release] { try await Task.sleep(for: .milliseconds(20)) }
                return job.phase == "plan" ? "{\"subquestions\": [\"Q\"]}" : "Blue [1].\n\nSources\n[1] guide"
            }
            var made: [NativeTaskOrigin] = earlier?.origins ?? []
            if earlier == nil {
                for _ in 0..<count { made.append(try Delivery.origin(repository, conversationID: conversationID)) }
            }
            origins = made
            let inner = harness.engine.client
            let client = NativeTaskClient { method, url, body, timeout in
                if gate[NativeWorkStopSelftest.down] { throw NativeTaskHTTPError.unavailable }
                if url.path.hasSuffix("/pause"), gate.pauseSeconds > 0 { try await Task.sleep(for: .seconds(gate.pauseSeconds)) }
                return try await inner.request(method, url, body, timeout)
            }
            let base: @Sendable () -> URL? = {
                gate[NativeWorkStopSelftest.otherEngine] ? URL(string: "http://localhost/elsewhere") : NativeTaskLocalEngine.identity.base
            }
            service = NativeTaskHandoffService(repository: repository, client: client, configuredBase: base)
            let box = self.box
            tracker = NativeTaskTracker(repository: repository, client: client, service: service, transport: harness.engine.transport,
                                        configuredBase: base, onUpdate: { updates in box.store?.applyNativeTaskUpdates(updates) })
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository,
                              attachmentStore: NativeAttachmentStore(directory: directory),
                              nativeTaskClient: client, artifactPersistenceEnabled: false)
            store.conversations = (try? repository.listConversations()) ?? []
            store.nativeTaskTracker = tracker
            store.nativeTaskStopPresses = harness.presses
            box.store = store
            store.select(conversationID)
        }

        func start() async throws {
            try await harness.engine.start()
            let broker = harness.broker
            let service = self.service
            loops = [
                Task { while !Task.isCancelled { await broker.poll(); try? await Task.sleep(for: .milliseconds(40)) } },
                Task { while !Task.isCancelled { await service.recoverPending(); try? await Task.sleep(for: .milliseconds(100)) } },
            ]
            track()
        }

        func track() {
            let tracker = self.tracker
            store.nativeTaskTracker = tracker
            tracking = Task { while !Task.isCancelled { await tracker.tick(); try? await Task.sleep(for: .milliseconds(40)) } }
        }

        func dropTracker() async {
            tracking?.cancel()
            tracking = nil
            store.nativeTaskTracker = nil
            await tracker.stop()
        }

        func quit() async {
            loops.forEach { $0.cancel() }
            loops = []
            await dropTracker()
        }

        func stop() async {
            await quit()
            await harness.engine.stop()
        }

        func document(_ index: Int = 0) async throws -> NativeTaskReference {
            let request = try NativeResearchTaskRequest(objective: "Winter reading notes \(index)", deliverables: ["One page"],
                                                        workerType: "document", title: "Winter reading plan")
            return try await service.submit(origin: origins[index], request: request, profile: harness.profile)
        }

        func runningDocument(_ index: Int = 0) async throws -> NativeTaskReference {
            let reference = try await document(index)
            let started = try await harness.wait(seconds: 20) { self.card(index)?.status == .working }
            try NativeWorkStopSelftest.require(started, "The document is being written before Stop is pressed: \(String(describing: card(index)?.status))")
            return reference
        }

        func card(_ index: Int = 0) -> NativeTaskCardPresentation? {
            Delivery.card(Delivery.shownReply(store, origins[index]))
        }

        func saved(_ reference: NativeTaskReference) throws -> NativeTaskReference? {
            try repository.taskReference(id: reference.id)
        }

        func engineStates() throws -> [String] {
            try repository.database.read { db in try String.fetchAll(db, sql: "SELECT state FROM native_engine_tasks ORDER BY created_at") }
        }

        func engineState(_ reference: NativeTaskReference) throws -> String? {
            try repository.database.read { db in
                try String.fetchOne(db, sql: "SELECT state FROM native_engine_tasks WHERE creation_key = ?", arguments: [reference.id.uuidString])
            }
        }

        func eventKinds(_ reference: NativeTaskReference) throws -> [String] {
            try repository.database.read { db in
                try String.fetchAll(db, sql: """
                    SELECT e.kind FROM native_engine_task_events e JOIN native_engine_tasks t ON t.id = e.task_id
                    WHERE t.creation_key = ? ORDER BY e.id
                    """, arguments: [reference.id.uuidString])
            }
        }
    }

    static func savedFile() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tandem-work-stop-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("saved.sqlite")
    }

    static func run() async throws {
        try await engineUnreachable()
        try await differentEngine()
        try await anotherActionAndTwice()
        try await noTracker()
        try await saveFails()
        try await quitBeforeTheAnswer()
        try await finishedFirst()
        try await neverCreated()
        try await everyStop()
        try await deleteFails()
        print("NATIVE WORK STOP SELFTEST OK")
    }

    static func engineUnreachable() async throws {
        let rig = try Rig()
        try await rig.start()
        let reference = try await rig.runningDocument()
        rig.gate[down] = true
        rig.store.cancelNativeTask(reference.id.uuidString)
        try require(try rig.saved(reference)?.cancelRequested == true, "The stop request is saved at the press")
        let stopping = try await rig.harness.wait(seconds: 5) { rig.card()?.status == .stopping }
        try require(stopping, "With nothing answering, the work shows as stopping: \(String(describing: rig.card()?.status))")
        try await Task.sleep(for: .milliseconds(600))
        let held = rig.card()
        try require(held?.status == .stopping && (try rig.engineState(reference)) == "running",
                    "It never reads stopped before the stop is confirmed: \(String(describing: held?.status))")
        if let held {
            for connected in [true, false] {
                var noted = held
                if connected { noted.connectionNote = NativeTaskHTTPError.unavailable.localizedDescription }
                let shown = NativeDisplayBlocksView.displayed(noted, connected: connected).card
                try require(shown.connectionNote == NativeTaskCardPresentation.stoppingBlockedLine,
                            "A stopping card never says the work carries on: \(shown.connectionNote ?? "none")")
            }
        }
        rig.gate[down] = false
        let ended = try await rig.harness.wait(seconds: 10) { try rig.engineState(reference) == "canceled" && rig.card()?.status == .stopped }
        try require(ended, "When it answers again the work ends stopped with no further press: \(String(describing: rig.card()?.status))")
        await rig.stop()
    }

    static func differentEngine() async throws {
        let rig = try Rig()
        try await rig.start()
        let reference = try await rig.runningDocument()
        rig.gate[otherEngine] = true
        rig.store.cancelNativeTask(reference.id.uuidString)
        try require(try rig.saved(reference)?.cancelRequested == true, "Set up to run work somewhere else, the stop request is still saved")
        let stopping = try await rig.harness.wait(seconds: 5) { rig.card()?.status == .stopping }
        try require(stopping, "Set up to run work somewhere else, the work shows as stopping: \(String(describing: rig.card()?.status))")
        try await Task.sleep(for: .milliseconds(600))
        let held = rig.card()
        try require(held?.status == .stopping && (try rig.engineState(reference)) == "running",
                    "It does not go back to looking like it is running: \(String(describing: held?.status))")
        if let held {
            let shown = NativeDisplayBlocksView.displayed(held, connected: false).card
            try require(shown.status == .stopping && shown.connectionNote == NativeTaskCardPresentation.stoppingBlockedLine,
                        "It reads as unable to confirm: \(shown.connectionNote ?? "none")")
        }
        await rig.stop()
    }

    static func anotherActionAndTwice() async throws {
        let rig = try Rig()
        try await rig.start()
        let reference = try await rig.runningDocument()
        rig.gate.pauseSeconds = 0.5
        let tracker = rig.tracker
        let holding = Task { _ = await tracker.hold(reference.id, resume: false) }
        try await Task.sleep(for: .milliseconds(100))
        rig.store.cancelNativeTask(reference.id.uuidString)
        rig.store.cancelNativeTask(reference.id.uuidString)
        try require(try rig.saved(reference)?.cancelRequested == true, "A press while another action is in progress is saved")
        await holding.value
        let ended = try await rig.harness.wait(seconds: 10) { try rig.engineState(reference) == "canceled" }
        try require(ended, "The work still stops: \(String(describing: try rig.engineState(reference)))")
        let canceled = try rig.eventKinds(reference).filter { $0 == "canceled" }.count
        try require(canceled == 1, "Pressing twice stops it once: \(canceled)")
        await rig.stop()
    }

    static func noTracker() async throws {
        let rig = try Rig()
        try await rig.start()
        let reference = try await rig.runningDocument()
        await rig.dropTracker()
        rig.store.cancelNativeTask(reference.id.uuidString)
        try require(try rig.saved(reference)?.cancelRequested == true && rig.store.chatConfigurationError == nil,
                    "With no tracker running the stop is still saved")
        try require(rig.card()?.status == .stopping, "And the work shows as stopping at once: \(String(describing: rig.card()?.status))")
        let delivered = try await rig.harness.wait(seconds: 10) { try rig.engineState(reference) == "canceled" }
        try require(delivered, "The saved stop is delivered without a tracker")
        rig.track()
        let ended = try await rig.harness.wait(seconds: 10) { rig.card()?.status == .stopped }
        try require(ended, "Once tracking resumes the work reads as stopped: \(String(describing: rig.card()?.status))")
        await rig.stop()
    }

    static func saveFails() async throws {
        let rig = try Rig()
        try await rig.start()
        let reference = try await rig.runningDocument()
        try await rig.repository.database.write { db in
            try db.execute(sql: "CREATE TRIGGER work_stop_refused BEFORE UPDATE ON native_task_outbox BEGIN SELECT RAISE(ABORT, 'refused'); END")
        }
        rig.store.cancelNativeTask(reference.id.uuidString)
        let told = rig.store.chatConfigurationError
        try await rig.repository.database.write { db in try db.execute(sql: "DROP TRIGGER work_stop_refused") }
        let failed = rig.store.nativeTaskStopFailures
        rig.store.reloadNativeTaskReferences()
        let row = OngoingWork.items(rig.store.nativeTaskReferences, conversationID: rig.conversationID).first { $0.id == reference.id.uuidString }
        let listed = row.map { ChatStore.workLine($0.state, id: $0.id, failed: failed) }
        let activity = try rig.saved(reference).map { saved -> String in
            let card = try NativeTaskProjection.display(reference: saved, snapshot: saved.snapshot).card
            let item = CompanionOverviewModel.taskItem(card: card, reference: saved, decision: nil, hasArtifact: false, date: Date())
            return ChatStore.workLine(item.line, id: item.id, failed: failed)
        }
        try require(told == nil && failed.contains(reference.id.uuidString)
                    && listed == ChatStore.workStopFailed && activity == ChatStore.workStopFailed,
                    "A stop that can't be saved says so once, on the card, the list row and the activity row: \(listed ?? "none") \(activity ?? "none")")
        try await Task.sleep(for: .milliseconds(400))
        try require(try rig.saved(reference)?.cancelRequested == false && rig.card()?.status == .working
                    && (try rig.engineState(reference)) == "running" && !rig.harness.presses.contains(reference.id),
                    "And the work still shows as running: \(String(describing: rig.card()?.status))")
        rig.store.cancelNativeTask(reference.id.uuidString)
        try require(rig.store.nativeTaskStopFailures.isEmpty && rig.store.chatConfigurationError == nil
                    && ChatStore.workLine("Writing", id: reference.id.uuidString, failed: rig.store.nativeTaskStopFailures) == "Writing",
                    "A press that is saved clears the line on the work and in the chat")
        let ended = try await rig.harness.wait(seconds: 10) { try rig.engineState(reference) == "canceled" }
        try require(ended, "Pressing again stops it")
        await rig.stop()
    }

    static func quitBeforeTheAnswer() async throws {
        let file = try savedFile()
        let first = try Rig(saved: file)
        try await first.start()
        let reference = try await first.runningDocument()
        first.gate[down] = true
        first.store.cancelNativeTask(reference.id.uuidString)
        try require(try first.saved(reference)?.cancelRequested == true && (try first.engineState(reference)) == "running",
                    "The stop is saved before the app quits")
        await first.stop()
        let reopened = try Rig(saved: file, reopening: first)
        try require(try reopened.saved(reference)?.cancelRequested == true, "The saved stop is still there after reopening")
        try await reopened.start()
        let ended = try await reopened.harness.wait(seconds: 15) {
            try reopened.engineState(reference) == "canceled" && reopened.card()?.status == .stopped
        }
        try require(ended, "After reopening the work ends stopped with no further press: \(String(describing: reopened.card()?.status))")
        await reopened.stop()
    }

    static func finishedFirst() async throws {
        let file = try savedFile()
        let first = try Rig(saved: file)
        try await first.start()
        let request = try NativeResearchTaskRequest(objective: "Quiet reading rooms", deliverables: ["A cited answer"])
        let reference = try await first.service.submit(origin: first.origins[0], request: request, profile: first.harness.profile)
        let started = try await first.harness.wait(seconds: 20) { try first.engineState(reference) == "running" }
        try require(started, "The research is running before Stop is pressed")
        first.gate[down] = true
        first.gate[release] = true
        let finished = try await first.harness.wait(seconds: 20) { try first.engineState(reference) == "completed" }
        try require(finished, "The work finishes while its card can't be refreshed: \(String(describing: try first.engineState(reference)))")
        first.store.cancelNativeTask(reference.id.uuidString)
        try require(try first.saved(reference)?.cancelRequested == true, "A stop pressed after that is still saved")
        await first.stop()
        let reopened = try Rig(saved: file, reopening: first)
        reopened.gate[release] = true
        try await reopened.start()
        let settled = try await reopened.harness.wait(seconds: 15) { try reopened.saved(reference)?.snapshot?.state == .completed }
        try await Task.sleep(for: .milliseconds(600))
        let results = try reopened.repository.messages(conversationID: reopened.conversationID).filter { $0.contentType == .deliveredResult }
        try require(settled && (try reopened.engineState(reference)) == "completed" && results.count == 1
                    && reopened.card()?.status != .stopped,
                    "Work that finished before the stop reached it shows as finished after reopening, with its result once: \(results.count)")
        await reopened.stop()
    }

    static func neverCreated() async throws {
        let rig = try Rig()
        try await rig.start()
        rig.gate[down] = true
        let reference = try await rig.document()
        try require(reference.remoteTaskID == nil && (try rig.engineStates()).isEmpty, "The start is saved and not yet created where work runs")
        rig.store.cancelNativeTask(reference.id.uuidString)
        try require(try rig.saved(reference)?.cancelRequested == true, "Its stop is saved")
        rig.gate[down] = false
        let ended = try await rig.harness.wait(seconds: 10) { try rig.saved(reference)?.snapshot?.state == .canceled }
        try require(ended, "It ends stopped: \(String(describing: try rig.saved(reference)?.snapshot?.state))")
        try await Task.sleep(for: .milliseconds(600))
        let kinds = try rig.eventKinds(reference)
        let ran = await rig.counter.count(prefix: "generate:")
        try require(try rig.engineStates() == ["canceled"] && kinds == ["created", "canceled"] && ran == 0,
                    "Nothing ever runs for it: \(kinds) \(ran)")
        let shown = try await rig.harness.wait(seconds: 5) { rig.card()?.status == .stopped }
        try require(shown, "And it reads as stopped: \(String(describing: rig.card()?.status))")
        await rig.stop()
    }

    static func everyStop() async throws {
        let rig = try Rig(origins: 3)
        try await rig.start()
        var references: [NativeTaskReference] = []
        for index in 0..<3 { references.append(try await rig.document(index)) }
        let shown = try await rig.harness.wait(seconds: 20) { (0..<3).allSatisfy { rig.card($0)?.canCancel == true } }
        try require(shown, "Three pieces of work are under way")
        rig.gate[down] = true
        rig.store.reloadNativeTaskReferences()
        let row = OngoingWork.items(rig.store.nativeTaskReferences, conversationID: rig.conversationID).first { $0.id == references[0].id.uuidString }
        try require(row?.stopTitle != nil, "The work list offers Stop")
        if let row { rig.store.stopOngoingWork(row) }
        if let second = try rig.saved(references[1]) {
            let card = try NativeTaskProjection.display(reference: second, snapshot: second.snapshot).card
            let item = CompanionOverviewModel.taskItem(card: card, reference: second, decision: nil, hasArtifact: false, date: Date())
            try require(item.canStop, "Recent activity offers Stop for it")
            rig.store.stopCompanionWork(item)
        }
        rig.store.stopScheduleRun(NativeScheduleRun(scheduleID: "fixture", scheduledFor: Date(), outcome: .running,
                                                    taskReferenceID: references[2].id.uuidString))
        for (index, reference) in references.enumerated() {
            try require(try rig.saved(reference)?.cancelRequested == true,
                        "Stop from \(["the work list", "Recent activity", "a schedule's run"][index]) is saved at the press")
        }
        rig.gate[down] = false
        let ended = try await rig.harness.wait(seconds: 15) { try references.allSatisfy { try rig.engineState($0) == "canceled" } }
        try require(ended, "Each of them ends stopped: \(try references.map { try rig.engineState($0) ?? "none" })")
        await rig.stop()
    }

    static func deleteFails() async throws {
        let rig = try Rig()
        try await rig.repository.database.write { db in
            try db.execute(sql: "CREATE TRIGGER chat_delete_refused BEFORE DELETE ON conversations BEGIN SELECT RAISE(ABORT, 'refused'); END")
        }
        rig.store.deleteConversation(rig.conversationID)
        let told = rig.store.chatConfigurationError
        let shown = rig.store.selectedID == rig.conversationID && rig.store.selected?.messages.isEmpty == false
            ? rig.store.focusedChatConfigurationError : nil
        try require(rig.store.conversations.contains { $0.id == rig.conversationID } && told?.hasPrefix("The conversation couldn't be deleted") == true
                    && shown == told,
                    "A chat whose delete fails stays in the list and open, with the message shown in it: \(told ?? "nothing")")
        try await rig.repository.database.write { db in try db.execute(sql: "DROP TRIGGER chat_delete_refused") }
        rig.store.deleteConversation(rig.conversationID)
        try require(!rig.store.conversations.contains { $0.id == rig.conversationID }
                    && (try rig.repository.listConversations()).contains { $0.id == rig.conversationID } == false,
                    "Once the delete succeeds the chat leaves the list")
    }
}
