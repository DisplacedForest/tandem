import Foundation

final class ScheduledRunSendTransport: NativeChatTransport, @unchecked Sendable {
    static let answer = "Luma looks blue from here, and the check is still going."
    private let lock = NSLock()
    private var captured: [[NativeChatMessage]] = []
    private var holding = false

    var requests: [[NativeChatMessage]] { lock.withLock { captured } }
    var holds: Bool {
        get { lock.withLock { holding } }
        set { lock.withLock { holding = newValue } }
    }

    func discoverModels() async throws -> [String] { ["local-model"] }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if NativeRequestAuthorizer.asksClaim(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.plainClaim(messages)) }
        if NativeRequestAuthorizer.asksRestrictions(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.noRestrictions) }
        lock.withLock { captured.append(messages) }
        return AsyncThrowingStream { continuation in
            continuation.yield(NativeChatStreamSnapshot(content: "Luma looks", toolCalls: [], finishReason: nil))
            Task {
                while self.holds { try? await Task.sleep(for: .milliseconds(10)) }
                continuation.yield(NativeChatStreamSnapshot(content: Self.answer, toolCalls: [], finishReason: "stop"))
                continuation.finish()
            }
        }
    }
}

@MainActor
enum ScheduledRunSendSelftest {
    static let instruction = "What color is the fictional moon Luma?"
    nonisolated static let findings = "Luma is blue [1].\n\nSources\n[1] Fictional moon guide"

    struct Scene {
        let directory: URL
        let repository: LocalChatRepository
        let scheduleStore: NativeScheduleStore
        let schedule: NativeSchedule
        let store: ChatStore
        let transport: ScheduledRunSendTransport
        let harness: NativeTaskEngineHarness
        let gate: NativeTaskEngineCounter
        let conversationID: String
        let runPrompt: Message
        let runReply: Message
        let reference: NativeTaskReference
        let run: NativeScheduleRun
    }

    struct Sent {
        let person: Message
        let replyID: UUID
    }

    static func run() async throws {
        try await whileWorking()
        try await whileQueued()
        try await stoppedBeside()
        try await afterCreateWithProgress()
        print("  scheduled run send OK (accepted while working, accepted while queued, ordinary reply, run carries on, one result, no second run, saved order, clean request, stop belongs to the run, stop belongs to a writing reply, a created schedule's opening message and the run's progress stay out of the request and out of a summary)")
    }

    static func check(_ condition: Bool, _ name: String, _ detail: @autoclosure () -> String = "") throws {
        guard condition else {
            let extra = detail()
            throw NativeTaskFixture.Failure.assertion(extra.isEmpty ? name : "\(name): \(extra)")
        }
    }

    static func scene(starts: Bool, open: Bool, opened: Bool = false) async throws -> Scene {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("scheduled-run-send-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let artifacts = directory.appendingPathComponent("artifacts", isDirectory: true)
        let repository = try LocalChatRepository(url: directory.appendingPathComponent("chat.sqlite"), artifactDirectory: artifacts,
                                                 projectsDirectory: directory.appendingPathComponent("projects", isDirectory: true))
        let scheduleStore = NativeScheduleStore(database: repository.database)
        var schedule = try NativeSchedule(owner: .conversation, workerType: "research", title: "Moon check",
                                          instruction: instruction, cadence: .everyHours(6), timeZone: TimeZone(identifier: "America/Chicago")!)
        schedule.advance(after: Date(), from: nil)
        let conversation = Conversation(id: UUID().uuidString, title: schedule.title, messages: [], updatedAt: Date(),
                                        originType: ChatStore.scheduleOriginType, originID: schedule.id, titleSource: .user)
        schedule.conversationID = conversation.id
        try scheduleStore.save(schedule)
        try repository.saveConversation(conversation)
        var prompt = Message(role: .user, text: instruction)
        prompt.contentType = .runOrigin
        var reply = Message(role: .assistant, text: "", state: .complete, modelID: NativeSessionFixture.config.model)
        reply.contentType = .runOrigin
        let first = opened ? 1 : 0
        if opened {
            try repository.saveMessage(Message(role: .user, text: ChatStore.openingText(schedule)), conversationID: conversation.id, ordinal: 0)
        }
        try repository.saveMessage(prompt, conversationID: conversation.id, ordinal: first)
        try repository.saveMessage(reply, conversationID: conversation.id, ordinal: first + 1)

        let transport = ScheduledRunSendTransport()
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository,
                              nativeAssistantName: "Sol", attachmentStore: NativeAttachmentStore(directory: artifacts),
                              artifactPersistenceEnabled: false)
        let gate = NativeTaskEngineCounter()
        if open { await gate.bump("open") }
        let harness = try NativeTaskEngineHarness.make(repository: repository, counter: NativeTaskEngineCounter(),
                                                       onUpdate: { updates in store.applyNativeTaskUpdates(updates) }) { job in
            while await gate.count("open") == 0 {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(20))
            }
            return job.phase == "plan" ? "{\"subquestions\": [\"What is Luma?\"]}" : findings
        }
        if starts { try await harness.start() }
        let origin = NativeTaskOrigin(conversationID: conversation.id, userMessageID: prompt.id, assistantMessageID: reply.id)
        let reference = try await harness.service.submit(origin: origin, request: try schedule.taskRequest(), profile: harness.profile)
        let run = NativeScheduleRun(scheduleID: schedule.id, scheduledFor: Date(), startedAt: Date(), outcome: .running,
                                    conversationID: conversation.id, messageID: reply.id.uuidString, taskReferenceID: reference.id.uuidString)
        try scheduleStore.saveRun(run)

        store.nativeScheduleStore = scheduleStore
        store.nativeTaskTracker = harness.tracker
        store.reloadSchedules()
        store.reloadNativeTaskReferences()
        if !store.conversations.contains(where: { $0.id == conversation.id }) {
            store.conversations.insert(try repository.listConversations().first { $0.id == conversation.id } ?? conversation, at: 0)
        }
        store.select(conversation.id)
        return Scene(directory: directory, repository: repository, scheduleStore: scheduleStore, schedule: schedule, store: store,
                     transport: transport, harness: harness, gate: gate, conversationID: conversation.id, runPrompt: prompt,
                     runReply: reply, reference: reference, run: run)
    }

    static func snapshotState(_ scene: Scene) throws -> NativeTaskState? {
        try scene.repository.taskProjection(id: scene.reference.id)?.snapshot?.state
    }

    static func stateNote(_ scene: Scene) -> String {
        "state is \(String(describing: (try? snapshotState(scene)) ?? nil))"
    }

    static func cancelAsked(_ scene: Scene) throws -> Bool {
        let reference = try scene.repository.taskReference(id: scene.reference.id)
        let snapshot = try scene.repository.taskProjection(id: scene.reference.id)?.snapshot ?? reference?.snapshot
        return reference?.cancelRequested == true || snapshot?.cancelRequested == true
    }

    static func send(_ text: String, in scene: Scene, label: String) throws -> Sent {
        let store = scene.store
        try check(store.openScheduleRun(in: scene.conversationID)?.id == scene.run.id,
                  "\(label): the run is open in its own chat before sending")
        let before = try scene.scheduleStore.runs(scheduleID: scene.schedule.id)
        store.select(scene.conversationID)
        store.draft = text
        NativeComposerRoute(store: store, assistant: nil).send()
        try check(store.draft.isEmpty, "\(label): the message box is cleared once the message is accepted", "draft is \"\(store.draft)\"")
        let saved = try scene.repository.messages(conversationID: scene.conversationID)
        guard let person = saved.first(where: { $0.role == .user && $0.text == text && $0.contentType != .runOrigin }) else {
            throw NativeTaskFixture.Failure.assertion("\(label): the person's message is saved in the schedule's chat")
        }
        guard let turn = store.conversationTurns.first(where: { $0.userMessageID == person.id && $0.conversationID == scene.conversationID }) else {
            throw NativeTaskFixture.Failure.assertion("\(label): the message starts an ordinary reply in the same chat")
        }
        try check(turn.mode == .chat, "\(label): the reply is an ordinary chat reply", "mode is \(turn.mode)")
        let after = try scene.scheduleStore.runs(scheduleID: scene.schedule.id)
        try check(after.count == before.count && after.map(\.id) == before.map(\.id),
                  "\(label): sending makes no second run", "runs went from \(before.count) to \(after.count)")
        try check(store.openScheduleRun(in: scene.conversationID)?.id == scene.run.id,
                  "\(label): the same run stays open right after sending")
        return Sent(person: person, replyID: turn.assistantMessageID)
    }

    static func replyFinishes(_ sent: Sent, in scene: Scene, label: String) async throws {
        let repository = scene.repository
        let id = scene.conversationID
        try check(try await scene.harness.wait(seconds: 60) {
            let reply = try repository.messages(conversationID: id).first { $0.id == sent.replyID }
            return reply?.state == .complete && reply?.text == ScheduledRunSendTransport.answer
        }, "\(label): the person's message gets the scripted reply in full")
        try check(try await scene.harness.wait(seconds: 60) {
            scene.store.conversationTurns.allSatisfy { $0.state != .pending && $0.state != .running }
        }, "\(label): the reply's turn settles")
    }

    static func runCarriesOn(_ scene: Scene, label: String) throws {
        try check(scene.store.openScheduleRun(in: scene.conversationID)?.id == scene.run.id,
                  "\(label): the same run is still open after the reply")
        try check(!(try cancelAsked(scene)), "\(label): nothing asked the run's work to stop")
        let runs = try scene.scheduleStore.runs(scheduleID: scene.schedule.id)
        try check(runs.count == 1 && runs.first?.id == scene.run.id, "\(label): the schedule still has exactly one run", "\(runs.count) runs")
    }

    static func requestIsClean(_ sent: Sent, in scene: Scene, label: String) throws {
        guard let request = scene.transport.requests.first(where: { $0.last(where: { $0.role == "user" })?.content == sent.person.text }) else {
            throw NativeTaskFixture.Failure.assertion("\(label): the person's message reaches the scripted model")
        }
        try check(request.contains { $0.role == "user" && $0.content.contains(sent.person.text) },
                  "\(label): the request carries the person's text")
        let carried = request.filter { $0.content.contains(instruction) }.map { $0.role + ": " + String($0.content.prefix(160)) }
        try check(carried.isEmpty, "\(label): the request leaves out the run's prompt", "found in \(carried)")
        let blank = request.filter { $0.role == "assistant" && $0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        try check(blank.isEmpty, "\(label): the request carries no empty reply from the run", "\(blank.count) empty replies")
        let partial = request.filter { $0.role == "assistant" && ScheduledRunSendTransport.answer.hasPrefix($0.content) }
        try check(partial.isEmpty, "\(label): the request carries no half written reply", "\(partial.count) partial replies")
    }

    static func resultArrivesOnce(_ sent: Sent, in scene: Scene, label: String) async throws {
        let repository = scene.repository
        let id = scene.conversationID
        let referenceID = scene.reference.id.uuidString
        func results() throws -> [Message] {
            try repository.messages(conversationID: id).filter {
                $0.contentType == .deliveredResult && $0.delivery?.referenceID.lowercased() == referenceID.lowercased()
            }
        }
        try check(try await scene.harness.wait(seconds: 90) { try results().count >= 1 }, "\(label): the run's result is delivered")
        try await Task.sleep(for: .milliseconds(400))
        let delivered = try results()
        try check(delivered.count == 1, "\(label): the run's result is delivered exactly once", "\(delivered.count) results")
        let saved = try repository.messages(conversationID: id)
        let expected = [scene.runPrompt.id, scene.runReply.id, sent.person.id, sent.replyID, delivered[0].id]
        let describe = saved.map { "\($0.role.rawValue)/\($0.contentType.rawValue):\($0.text.prefix(24))" }.joined(separator: " | ")
        try check(saved.map(\.id) == expected, "\(label): the chat is saved as run prompt, run reply, message, reply, result", describe)
        try check(saved[0].contentType == .runOrigin && saved[0].role == .user && saved[0].text == instruction,
                  "\(label): the run's prompt is saved first as the run's own prompt")
        try check(saved[1].contentType == .runOrigin && saved[1].role == .assistant,
                  "\(label): the run's own empty reply is saved second")
        try check(saved[2].role == .user && saved[2].contentType != .runOrigin && saved[2].text == sent.person.text,
                  "\(label): the person's message is saved third")
        try check(saved[3].role == .assistant && saved[3].state == .complete && saved[3].text == ScheduledRunSendTransport.answer,
                  "\(label): the reply is saved fourth and complete")
        try check(saved[4].contentType == .deliveredResult, "\(label): the run's result is saved last")
    }

    static func finish(_ scene: Scene) async {
        await scene.gate.bump("open")
        await scene.harness.stop()
        try? FileManager.default.removeItem(at: scene.directory)
    }

    static func whileWorking() async throws {
        let label = "while working"
        let scene = try await scene(starts: true, open: false)
        do {
            try check(try await scene.harness.wait(seconds: 60) { try snapshotState(scene) == .running },
                      "\(label): the run's work begins", stateNote(scene))
            try check(scene.store.openScheduleRun(in: scene.conversationID)?.id == scene.run.id,
                      "\(label): the composer sees the open run")
            scene.transport.holds = true
            let sent = try send("Is the moon check still going?", in: scene, label: label)
            try check(scene.store.stoppableAnswer(in: scene.conversationID) == sent.replyID,
                      "\(label): a reply waiting to be written is what Stop ends")
            try check(try await scene.harness.wait(seconds: 60) {
                scene.store.conversationTurns.contains { $0.assistantMessageID == sent.replyID && $0.state == .running }
            }, "\(label): the reply starts being written")
            try check(scene.store.stoppableAnswer(in: scene.conversationID) == sent.replyID,
                      "\(label): a reply being written is what Stop ends")
            scene.transport.holds = false
            try await replyFinishes(sent, in: scene, label: label)
            try check(try snapshotState(scene) == .running, "\(label): the run's work is still going after the reply",
                      stateNote(scene))
            try runCarriesOn(scene, label: label)
            try requestIsClean(sent, in: scene, label: label)
            await scene.gate.bump("open")
            try check(try await scene.harness.wait(seconds: 90) { try snapshotState(scene) == .completed }, "\(label): the run's work finishes")
            try await resultArrivesOnce(sent, in: scene, label: label)
        } catch {
            await finish(scene)
            throw error
        }
        await finish(scene)
    }

    static func whileQueued() async throws {
        let label = "while queued"
        let scene = try await scene(starts: false, open: true)
        do {
            let state = try snapshotState(scene)
            try check(state == nil || state == .queued, "\(label): the run's work has not begun", "state is \(String(describing: state))")
            let sent = try send("Has the moon check started yet?", in: scene, label: label)
            try await replyFinishes(sent, in: scene, label: label)
            let held = try snapshotState(scene)
            try check(held == nil || held == .queued, "\(label): the run's work is still waiting after the reply", "state is \(String(describing: held))")
            try runCarriesOn(scene, label: label)
            try requestIsClean(sent, in: scene, label: label)
            try await scene.harness.start()
            try check(try await scene.harness.wait(seconds: 90) { try snapshotState(scene) == .completed }, "\(label): the run's work finishes")
            try await resultArrivesOnce(sent, in: scene, label: label)
        } catch {
            await finish(scene)
            throw error
        }
        await finish(scene)
    }

    static func afterCreateWithProgress() async throws {
        let label = "after create with progress"
        let progress = "Counting the craters on Luma now."
        let scene = try await scene(starts: true, open: false, opened: true)
        do {
            try check(try await scene.harness.wait(seconds: 60) { try snapshotState(scene) == .running }, "\(label): the run's work begins")
            let line = NativeTaskDelivery.lineMessage(referenceID: scene.reference.id, text: progress, now: Date())
            let ordinal = try scene.repository.messages(conversationID: scene.conversationID).count
            try scene.repository.saveMessage(line, conversationID: scene.conversationID, ordinal: ordinal)
            guard let index = scene.store.conversations.firstIndex(where: { $0.id == scene.conversationID }) else {
                throw NativeTaskFixture.Failure.assertion("\(label): the schedule's chat is loaded")
            }
            scene.store.conversations[index].messages = try scene.repository.messages(conversationID: scene.conversationID)
            let loaded = scene.store.conversations[index].messages
            try check(loaded.first?.role == .user && loaded.first?.contentType != .runOrigin && loaded.first?.text.contains(instruction) == true,
                      "\(label): the chat opens with the message Create saved")
            try check(loaded.last?.contentType == .deliveredLine, "\(label): the run has said how it is getting on")
            let sent = try send("Is the moon check still going?", in: scene, label: label)
            try await replyFinishes(sent, in: scene, label: label)
            try runCarriesOn(scene, label: label)
            try requestIsClean(sent, in: scene, label: label)
            guard let request = scene.transport.requests.first(where: { $0.last(where: { $0.role == "user" })?.content == sent.person.text }) else {
                throw NativeTaskFixture.Failure.assertion("\(label): the person's message reaches the scripted model")
            }
            try check(!request.contains { $0.content.contains(progress) }, "\(label): the request leaves out the open run's progress")
            guard let chat = scene.store.conversations.first(where: { $0.id == scene.conversationID }) else {
                throw NativeTaskFixture.Failure.assertion("\(label): the schedule's chat is still loaded")
            }
            let summarized = scene.store.settledMessages(chat)
            try check(summarized.contains { $0.id == sent.person.id } && summarized.contains { $0.id == sent.replyID },
                      "\(label): a summary of the chat covers the message and its reply", "\(summarized.count) messages")
            try check(!summarized.contains { $0.text.contains(instruction) || $0.text.contains(progress) },
                      "\(label): a summary made during the run leaves out the open run's instructions and progress")
        } catch {
            await finish(scene)
            throw error
        }
        await finish(scene)
    }

    static func stoppedBeside() async throws {
        let label = "stopping the run"
        let scene = try await scene(starts: true, open: false)
        do {
            try check(try await scene.harness.wait(seconds: 60) { try snapshotState(scene) == .running }, "\(label): the run's work begins")
            let sent = try send("Keep going, I will check back.", in: scene, label: label)
            try await replyFinishes(sent, in: scene, label: label)
            try check(scene.store.stoppableAnswer(in: scene.conversationID) == nil, "\(label): with no reply being written there is no reply to stop")
            guard let open = scene.store.openScheduleRun(in: scene.conversationID) else {
                throw NativeTaskFixture.Failure.assertion("\(label): the open run is what Stop ends")
            }
            try check(open.id == scene.run.id, "\(label): the open run is this run")
            let before = try scene.repository.messages(conversationID: scene.conversationID)
            scene.store.stopScheduleRun(open)
            try check(scene.store.openScheduleRun(in: scene.conversationID) == nil, "\(label): the run no longer shows as open once stopped")
            try check(try cancelAsked(scene), "\(label): the run's work is asked to stop")
            try check(try await scene.harness.wait(seconds: 60) { try snapshotState(scene) == .canceled }, "\(label): the run's work stops",
                      stateNote(scene))
            let after = try scene.repository.messages(conversationID: scene.conversationID)
            let person = after.first { $0.id == sent.person.id }
            let reply = after.first { $0.id == sent.replyID }
            let reference = before.first { $0.id == sent.replyID }
            try check(person?.text == sent.person.text && person?.role == .user, "\(label): the person's message is untouched")
            try check(reply?.state == .complete && reply?.text == ScheduledRunSendTransport.answer && reply?.text == reference?.text,
                      "\(label): the earlier reply stays complete and unchanged")
            try check(scene.store.conversationTurns.first { $0.assistantMessageID == sent.replyID }?.state == .complete,
                      "\(label): the earlier reply's turn stays complete")
        } catch {
            await finish(scene)
            throw error
        }
        await finish(scene)
    }
}
