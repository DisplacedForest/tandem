import AppKit
import SwiftUI

@MainActor
enum WorkDocumentSelftest {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func check(_ value: Bool, _ message: String) throws {
        if !value { throw Failure(description: "Document pane: " + message) }
    }

    static func checkpoint(_ object: [String: Any]) throws -> NativeTaskCheckpoint {
        try JSONDecoder().decode(NativeTaskCheckpoint.self, from: NativeTaskClient.canonical(object))
    }

    static func snapshot(_ reference: NativeTaskReference, state: String, checkpoint: [String: Any],
                         decision: [String: Any]? = nil) throws -> NativeTaskSnapshot {
        let envelope = try JSONSerialization.jsonObject(with: reference.body) as? [String: Any] ?? [:]
        var object: [String: Any] = [
            "id": reference.remoteTaskID ?? "", "worker_type": reference.createRequest.workerType, "payload": envelope["payload"] ?? [:],
            "state": state, "checkpoint": checkpoint, "cancel_requested": state == "canceled", "generation": 1, "updated_at": 2.0,
        ]
        if let decision { object["decision"] = decision }
        return try JSONDecoder().decode(NativeTaskSnapshot.self, from: NativeTaskClient.canonical(object))
    }

    static func run() async throws {
        try text()
        try documents()
        try store()
        try await reopened()
        try late()
        try stopping()
        try await stopsOnlyWriting()
        try await unfinished()
        try await library()
        try widths()
        try covered()
        try await controls()
        print("  document pane OK (only written sections show, in order, a revision replaces its draft, the pane keeps its document from writing to finished, one pane per chat, closing stops nothing, the card opens it, a document started in the chat you're looking at opens by itself, a stopped document keeps what was written and says so, one that couldn't finish after writing sections keeps its card, its card opens it only when something was written, the same document opens after the app is opened again)")
    }

    static let outline: [[String: Any]] = [
        ["heading": "Beds", "instructions": ""], ["heading": "Calendar", "instructions": ""], ["heading": "Watering", "instructions": ""],
    ]

    static func text() throws {
        let title = "Planting plan"
        try check(WorkDocument.written(title: title, checkpoint: try checkpoint(["phase": "outline"])).isEmpty,
                  "nothing shows before anything is written")
        try check(WorkDocument.written(title: title, checkpoint: try checkpoint(["phase": "draft", "outline": outline])).isEmpty,
                  "a saved outline alone shows nothing, so no headings appear for sections that aren't written")
        let drafting = WorkDocument.written(title: title, checkpoint: try checkpoint(
            ["phase": "draft", "outline": outline, "drafts": ["Bed one has lettuce.", "Sow in March."]]))
        try check(drafting == "# Planting plan\n\n## Beds\n\nBed one has lettuce.\n\n## Calendar\n\nSow in March.\n",
                  "two drafted sections show in order under their headings: \(drafting)")
        try check(!drafting.contains("Watering"), "the section that isn't written yet isn't named")
        let revising = WorkDocument.written(title: title, checkpoint: try checkpoint(
            ["phase": "revise", "outline": outline, "drafts": ["", "Sow in March.", "Water in the morning."],
             "revisions": ["Bed one has lettuce and radishes."]]))
        try check(revising.contains("Bed one has lettuce and radishes.") && revising.contains("Sow in March.")
                  && revising.contains("## Watering\n\nWater in the morning."),
                  "a revision replaces its draft and later drafts still show: \(revising)")
        let kept = WorkDocument.written(title: title, checkpoint: try checkpoint(
            ["phase": "revise", "outline": outline, "drafts": ["Bed one has lettuce.", "Sow in March."], "revisions": ["  "]]))
        try check(kept.contains("Bed one has lettuce."), "an empty revision doesn't hide the draft it would replace")
        let list = WorkDocument.written(title: title, checkpoint: try checkpoint(
            ["phase": "revise", "outline": [["heading": title, "instructions": ""]], "drafts": [""], "revisions": ["- Lettuce\n- Radishes"]]))
        try check(list == "# Planting plan\n\n- Lettuce\n- Radishes\n", "a single section named for the document doesn't repeat the title: \(list)")
    }

    static func documents() throws {
        let running = try OngoingWorkFixture.reference(
            conversationID: "c", title: "Planting plan", workerType: "document", state: "running",
            checkpoint: ["phase": "draft", "outline": outline, "drafts": ["Bed one has lettuce."]])
        let open = OpenWorkDocument(referenceID: running.id, artifact: nil, conversationID: "c")
        guard let writing = WorkDocument.make(open, references: [running]) else { throw Failure(description: "Document pane: no running document") }
        try check(!writing.finished && writing.title == "Planting plan" && writing.text.contains("Bed one has lettuce.") && writing.status.isEmpty,
                  "a running document shows its title and saved text, with no status line once there's text")
        try check(writing.id == running.remoteTaskID, "the pane's document is identified by the work it belongs to")

        let planning = try OngoingWorkFixture.reference(conversationID: "c", title: "Planting plan", workerType: "document",
                                                        state: "running", checkpoint: ["phase": "outline"])
        let waiting = WorkDocument.make(OpenWorkDocument(referenceID: planning.id, artifact: nil, conversationID: "c"), references: [planning])
        try check(waiting?.text.isEmpty == true && waiting?.status.isEmpty == false,
                  "before anything is written the pane says what's happening and shows no text: \(waiting?.status ?? "")")

        let saved: [String: Any] = ["phase": "draft", "outline": outline, "drafts": ["Bed one has lettuce."]]
        var stopped = running
        stopped.snapshot = try snapshot(running, state: "canceled", checkpoint: saved)
        guard let halted = WorkDocument.make(open, references: [stopped]) else { throw Failure(description: "Document pane: no stopped document") }
        try check(!halted.finished && halted.id == writing.id && halted.text == writing.text && halted.status.hasPrefix("Stopped"),
                  "a stopped document keeps what was written and says it stopped: \(halted.status)")
        var failed = running
        failed.snapshot = try snapshot(running, state: "failed", checkpoint: saved)
        guard let broken = WorkDocument.make(open, references: [failed]) else { throw Failure(description: "Document pane: no failed document") }
        try check(!broken.finished && broken.text == writing.text && !broken.status.isEmpty && !broken.status.hasPrefix("Stopped"),
                  "a document that couldn't be finished keeps what was written and says so: \(broken.status)")
        var empty = running
        empty.snapshot = try snapshot(running, state: "canceled", checkpoint: ["phase": "outline"])
        let nothing = WorkDocument.make(open, references: [empty])
        try check(nothing?.text.isEmpty == true && nothing?.status.hasPrefix("Stopped") == true,
                  "a document stopped before anything was written shows only that it stopped: \(nothing?.status ?? "")")
        let internals = [running.id.uuidString, running.remoteTaskID ?? "-", "canceled", "failed", "draft", "outline", "phase"]
        for line in [halted.status, broken.status, nothing?.status ?? ""] {
            try check(!internals.contains { line.localizedCaseInsensitiveContains($0) }, "the line about a stopped document has nothing internal in it: \(line)")
        }

        var finished = running
        finished.snapshot = try OngoingWorkFixture.snapshot(running, state: "completed", result: OngoingWorkFixture.documentResult("Planting plan"))
        guard let done = WorkDocument.make(open, references: [finished]) else { throw Failure(description: "Document pane: no finished document") }
        try check(done.finished && done.id == writing.id && done.text.contains("The plan is ready to read."),
                  "the same pane shows the finished document when the work completes")

        let artifact = NativeResearchArtifact(id: "gone", title: "Old plan", report: "# Old plan\n\nText.", sources: [], kind: "document")
        let orphan = WorkDocument.make(OpenWorkDocument(referenceID: nil, artifact: artifact, conversationID: "c"), references: [])
        try check(orphan?.finished == true && orphan?.title == "Old plan", "a finished document opens from its result even when its work record is gone")
        try check(WorkDocument.make(OpenWorkDocument(referenceID: UUID(), artifact: nil, conversationID: "c"), references: []) == nil,
                  "work that no longer exists shows no pane")
    }

    static func store() throws {
        let store = ChatStore()
        store.conversations.insert(Conversation(id: "one", title: "One", messages: [], updatedAt: Date()), at: 0)
        store.conversations.insert(Conversation(id: "two", title: "Two", messages: [], updatedAt: Date()), at: 0)
        store.selectedID = "one"
        let first = try OngoingWorkFixture.reference(conversationID: "one", title: "First plan", workerType: "document", state: "running",
                                                     checkpoint: ["phase": "draft", "outline": outline, "drafts": ["A."]])
        let second = try OngoingWorkFixture.reference(conversationID: "one", title: "Second plan", workerType: "document", state: "running",
                                                      checkpoint: ["phase": "draft", "outline": outline, "drafts": ["B."]])
        store.nativeTaskReferences = [first, second]
        try check(store.shownWorkDocument == nil, "no pane is open until a document is opened")
        store.openWorkDocument(card: first.id.uuidString)
        try check(store.shownWorkDocument?.title == "First plan", "the card opens its document")
        let unwritten = try OngoingWorkFixture.reference(conversationID: "one", title: "Third plan", workerType: "document", state: "running",
                                                         checkpoint: ["phase": "outline"])
        store.nativeTaskReferences.append(unwritten)
        try check(store.hasWrittenDocument(card: first.id.uuidString) && !store.hasWrittenDocument(card: unwritten.id.uuidString)
                  && !store.hasWrittenDocument(card: UUID().uuidString),
                  "a card can open its document after the work ends only when something was written")
        store.nativeTaskReferences[0].snapshot = try snapshot(first, state: "canceled", checkpoint: ["phase": "draft", "outline": outline, "drafts": ["A."]])
        try check(store.shownWorkDocument?.title == "First plan" && store.shownWorkDocument?.text.contains("A.") == true
                  && store.shownWorkDocument?.status.hasPrefix("Stopped") == true,
                  "a document that's stopped while it's open stays open with what was written: \(store.shownWorkDocument?.status ?? "")")
        store.closeWorkDocument()
        store.openWorkDocument(card: first.id.uuidString)
        try check(store.shownWorkDocument?.status.hasPrefix("Stopped") == true, "a stopped document's card opens it again")
        store.nativeTaskReferences = [first, second]
        store.openWorkDocument(card: second.id.uuidString)
        try check(store.shownWorkDocument?.title == "Second plan", "opening another document replaces the pane, one at a time")
        store.selectedID = "two"
        try check(store.shownWorkDocument == nil, "the pane belongs to its chat and doesn't follow into another")
        store.selectedID = "one"
        try check(store.shownWorkDocument?.title == "Second plan", "coming back to the chat shows its document again")
        store.closeWorkDocument()
        try check(store.shownWorkDocument == nil && store.nativeTaskReferences == [first, second]
                  && !store.nativeTaskReferences.contains { $0.cancelRequested },
                  "closing the pane stops nothing")
        store.openWorkDocument(card: first.id.uuidString)
        try check(store.shownWorkDocument?.text.contains("A second section.") == false, "the pane starts with what's saved")
        var grown = first
        if let saved = first.snapshot {
            grown.snapshot = NativeTaskSnapshot(
                id: saved.id, workerType: saved.workerType, payload: saved.payload, state: saved.state,
                checkpoint: try checkpoint(["phase": "draft", "outline": outline, "drafts": ["A.", "A second section."]]),
                result: nil, decision: nil, cancelRequested: false, generation: saved.generation + 1, updatedAt: saved.updatedAt + 1)
        }
        store.nativeTaskReferences = [grown, second]
        try check(store.shownWorkDocument?.text.contains("A second section.") == true, "a newly saved section appears in the open pane")
        store.openArtifact(Artifact(id: "piece", title: "Sketch", type: .markdown, language: "", content: "Text"))
        try check(store.shownWorkDocument == nil && store.showCanvas, "opening something else beside the chat replaces the document")
        store.openWorkDocument(card: first.id.uuidString)
        try check(store.shownWorkDocument != nil && !store.showCanvas, "and opening the document replaces that in turn")
        store.closeWorkDocument()
        let here = UUID(), there = UUID()
        store.openWorkDocument(card: first.id.uuidString, in: here)
        try check(store.shownWorkDocument(in: here) != nil && store.shownWorkDocument(in: there) == nil,
                  "a document opened in one window shows in that window only")
        store.releaseWorkDocument(from: here)
        try check(store.openWorkDocument == nil, "when that window closes, its document closes with it and doesn't appear in the others")
        store.activeWindow = there
        store.openWorkDocument(card: first.id.uuidString, in: here)
        try check(store.shownWorkDocument(in: there) != nil && store.shownWorkDocument(in: UUID()) == nil,
                  "an open that lands after its window closed goes to the window in use, and only that one")
        store.closeWorkDocument()
        try check(store.windowInUse == there, "the window in use is the one last made active")
        store.releaseWorkDocument(from: there)
        try check(store.windowInUse == nil, "a closed window is never the window in use")
        store.closedWindows.remove(there)

        let known = Set([first.id])
        let scheduled = try OngoingWorkFixture.reference(
            conversationID: "one", title: "Weekly plan", workerType: "document", state: "running",
            request: NativeResearchTaskRequest(objective: "Weekly plan", deliverables: ["A plan"], workerType: "document",
                                               title: "Weekly plan", scheduleID: UUID().uuidString))
        let elsewhere = try OngoingWorkFixture.reference(conversationID: "two", title: "Other plan", workerType: "document", state: "running")
        let lookup = try OngoingWorkFixture.reference(conversationID: "one", title: "Prices", state: "running")
        let done = try OngoingWorkFixture.reference(conversationID: "one", title: "Done plan", workerType: "document", state: "completed",
                                                    result: OngoingWorkFixture.documentResult("Done plan"))
        try check(WorkDocument.started(known: known, references: [first, second], conversationID: "one")?.id == second.id,
                  "a document that just started in this chat is the one to open")
        try check(WorkDocument.started(known: known, references: [first, scheduled, elsewhere, lookup, done], conversationID: "one") == nil,
                  "nothing opens by itself for work already known, a scheduled run, another chat's document, a lookup or a finished document")
        var rejected = second
        rejected.deliveryState = .rejected
        rejected.snapshot = nil
        var replaced = second
        replaced.replacedBy = UUID()
        try check(WorkDocument.started(known: known, references: [first, rejected], conversationID: "one") == nil
                  && WorkDocument.started(known: known, references: [first, replaced], conversationID: "one") == nil,
                  "a request that was turned down or replaced opens nothing")
        store.section = .chat
        store.selectedID = "one"
        store.openWorkDocument(card: first.id.uuidString, in: there)
        store.openStartedDocument(known: known)
        try check(store.shownWorkDocument?.title == "First plan" && store.openWorkDocument?.pane == there,
                  "a new document doesn't take the pane from one you're reading")
        store.closeWorkDocument()
        store.activeWindow = nil
        store.openStartedDocument(known: known)
        try check(store.openWorkDocument == nil, "a document started with no window in use opens nothing")
        store.activeWindow = there
        store.openStartedDocument(known: known)
        try check(store.shownWorkDocument?.title == "Second plan", "a document started in the chat you're looking at opens beside it")
        try check(store.shownWorkDocument(in: there) != nil && store.shownWorkDocument(in: UUID()) == nil,
                  "it opens in the window you're using and in no other")
        store.closeWorkDocument()
        store.selectedID = "two"
        store.openStartedDocument(known: known)
        try check(store.openWorkDocument == nil, "a document started in a chat you're not looking at opens nothing")
        store.selectedID = "one"
        store.openWorkDocument(card: "not-an-id")
        try check(store.openWorkDocument == nil, "a card with no work behind it opens nothing")
    }

    static func reopened() async throws {
        let files = try NativeTaskDeliverySelftest.fileRepositories(1)
        defer { try? FileManager.default.removeItem(at: files.directory) }
        let url = files.directory.appendingPathComponent("chat.sqlite")
        let work = try NativeTaskDeliverySelftest.work(files.repositories[0], workerType: "document", title: "Planting plan")
        let saved: [String: Any] = ["phase": "draft", "outline": outline, "drafts": ["Bed one has lettuce."]]
        _ = try NativeTaskDeliverySelftest.save(files.repositories[0], work,
            try NativeTaskDeliverySelftest.snapshot(work.reference, remote: work.remote, state: "running", checkpoint: saved))
        func shown(_ repository: LocalChatRepository) async -> WorkDocument? {
            let store = await NativeTaskDeliverySelftest.store(repository)
            store.select(work.conversationID)
            store.reloadNativeTaskReferences()
            store.openWorkDocument(card: work.reference.id.uuidString)
            return store.shownWorkDocument
        }
        let partial = await shown(try LocalChatRepository(url: url, artifactDirectory: NativeTaskDeliverySelftest.scratch))
        try check(partial?.finished == false && partial?.text.contains("Bed one has lettuce.") == true && partial?.status.isEmpty == true,
                  "after the app is opened again, the card opens the same partly written document")
        _ = try NativeTaskDeliverySelftest.save(files.repositories[0], work,
            try NativeTaskDeliverySelftest.snapshot(work.reference, remote: work.remote, state: "canceled", checkpoint: saved, canceled: true))
        let halted = await shown(try LocalChatRepository(url: url, artifactDirectory: NativeTaskDeliverySelftest.scratch))
        try check(halted?.id == partial?.id && halted?.text == partial?.text && halted?.status.hasPrefix("Stopped") == true,
                  "after the app is opened again, a stopped document still opens with what was written: \(halted?.status ?? "")")
    }

    static func late() throws {
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: NativeTaskDeliverySelftest.scratch)
        let work = try NativeTaskDeliverySelftest.work(repository, workerType: "document", title: "Planting plan")
        func running(_ drafts: [String]) throws -> NativeTaskSnapshot {
            try NativeTaskDeliverySelftest.snapshot(work.reference, remote: work.remote, state: "running",
                                                    checkpoint: ["phase": "draft", "outline": outline, "drafts": drafts])
        }
        _ = try NativeTaskDeliverySelftest.save(repository, work, try running(["Bed one has lettuce."]))
        let first = try repository.claimTaskStream(engine: work.reference.engine, instanceID: UUID())
        let second = try repository.claimTaskStream(engine: work.reference.engine, instanceID: UUID())
        let old = try repository.beginTaskRefresh(id: work.reference.id, lease: first)
        let newer = try repository.beginTaskRefresh(id: work.reference.id, lease: second)
        _ = try repository.projectTask(id: work.reference.id, snapshot: try running(["Bed one has lettuce.", "Sow in March."]),
                                       cursor: 8, lease: second, generation: newer)
        do {
            _ = try repository.projectTask(id: work.reference.id, snapshot: try running(["Bed one has lettuce."]),
                                           cursor: 3, lease: first, generation: old)
            throw Failure(description: "Document pane: an older piece of progress that arrived late was saved over a newer one")
        } catch is CancellationError {}
        let projections = repository as any NativeTaskProjectionRepository
        let newest = try projections.taskProjection(id: work.reference.id)?.snapshot?.checkpoint
        try check(newest.map { WorkDocument.written(title: "Planting plan", checkpoint: $0).contains("Sow in March.") } == true,
                  "older progress that arrives late doesn't take a written section away")
        _ = try repository.projectTask(id: work.reference.id,
                                       snapshot: try NativeTaskDeliverySelftest.snapshot(work.reference, remote: work.remote, state: "canceled",
                                                                                         checkpoint: ["phase": "draft", "outline": outline,
                                                                                                      "drafts": ["Bed one has lettuce.", "Sow in March."]],
                                                                                         canceled: true),
                                       cursor: 9, lease: second, generation: newer)
        let stoppedAt = try NativeTaskDeliverySelftest.snapshot(work.reference, remote: work.remote, state: "canceled",
                                                                checkpoint: ["phase": "draft", "outline": outline,
                                                                             "drafts": ["Bed one has lettuce.", "Sow in March."]],
                                                                canceled: true)
        _ = try repository.acknowledgeTaskReference(id: work.reference.id, snapshot: stoppedAt)
        _ = try? repository.acknowledgeTaskReference(id: work.reference.id, snapshot: try running(["Bed one has lettuce."]))
        let between = try repository.taskReferences(conversationID: work.conversationID).first { $0.id == work.reference.id }?.snapshot
        try check(between?.state == .canceled
                  && between.map { WorkDocument.written(title: "Planting plan", checkpoint: $0.checkpoint).contains("Sow in March.") } == true,
                  "late progress doesn't change what the pane reads, even before anything else is saved")
        _ = try? repository.projectTask(id: work.reference.id, snapshot: try running(["Bed one has lettuce."]))
        let after = try projections.taskProjection(id: work.reference.id)?.snapshot
        let saved = try repository.taskReferences(conversationID: work.conversationID).first { $0.id == work.reference.id }?.snapshot
        let kept = [after, saved].allSatisfy { snapshot in
            snapshot?.state == .canceled
                && snapshot.map { WorkDocument.written(title: "Planting plan", checkpoint: $0.checkpoint).contains("Sow in March.") } == true
        }
        try check(kept,
                  "progress that arrives after a document stopped doesn't start it again or take text away")
    }

    static func unfinished() async throws {
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = NSApplication.shared.accessibilityAttributeValue(enhanced) ?? false
        NSApplication.shared.accessibilitySetValue(true, forAttribute: enhanced)
        defer { NSApplication.shared.accessibilitySetValue(previous, forAttribute: enhanced) }
        MenuAccessSelftest.settle()
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
        func ended(_ workerType: String, drafts: [String]) async throws -> (reply: Message?, told: [Message], store: ChatStore) {
            let repository = try LocalChatRepository(inMemory: true, artifactDirectory: NativeTaskDeliverySelftest.scratch)
            let work = try NativeTaskDeliverySelftest.work(repository, workerType: workerType, title: "Planting plan")
            let saved: [String: Any] = workerType == "document" ? ["phase": "draft", "outline": outline, "drafts": drafts] : [:]
            _ = try NativeTaskDeliverySelftest.save(repository, work, try NativeTaskDeliverySelftest.snapshot(
                work.reference, remote: work.remote, state: "running", checkpoint: saved))
            try check(NativeTaskDeliverySelftest.hasCard(try NativeTaskDeliverySelftest.replyMessage(repository, work)),
                      "work running in an ordinary chat shows its card")
            _ = try NativeTaskDeliverySelftest.save(repository, work, try NativeTaskDeliverySelftest.snapshot(
                work.reference, remote: work.remote, state: "failed", checkpoint: saved))
            _ = try repository.deliverTaskMessages(id: work.reference.id)
            _ = try repository.deliverTaskMessages(id: work.reference.id)
            let told = try NativeTaskDeliverySelftest.delivered(repository, work.conversationID)
            let store = await NativeTaskDeliverySelftest.store(repository)
            store.select(work.conversationID)
            store.reloadNativeTaskReferences()
            return (try NativeTaskDeliverySelftest.replyMessage(repository, work), told, store)
        }
        let written = try await ended("document", drafts: ["Bed one has lettuce.", "Sow in March."])
        try check(written.store.artifactRecords.map(\.title) == ["Planting plan"],
                  "a document that couldn't finish after writing sections is kept in the Library: \(written.store.artifactRecords.map(\.title))")
        let arrived = written.told.first
        let card = NativeTaskDeliverySelftest.card(arrived)
        try check(written.told.count == 1 && !NativeTaskDeliverySelftest.hasCard(written.reply),
                  "a document that couldn't finish is told once, and the card leaves the reply that started it: \(written.told.count)")
        try check(card?.status == .failed && card?.canCancel == false && arrived?.text.isEmpty == true,
                  "after writing sections, what arrives is its card and no separate sentence: \(arrived?.text ?? "none")")
        let heard = arrived.map { NativeTurnHistoryMessage($0).text } ?? ""
        try check(heard.hasPrefix(NativeTaskDelivery.modelLead) && heard.hasSuffix(NativeTaskDelivery.modelTail)
                  && heard.contains("couldn't finish") && heard.contains("2 of 3"),
                  "the companion is told in words that aren't shown: \(heard)")
        if let card, let arrived {
            try check(TranscriptVisibility.shows(arrived), "the card's message is drawn in the conversation")
            let view = NativeDisplayBlocksView(blocks: arrived.displayBlocks, onCancel: { _ in }, onRetry: { _ in }, onOpenDocument: { _ in },
                                               canOpenDocument: { written.store.hasWrittenDocument(card: $0) })
            let offered = MenuAccessSelftest.buttons(view, store: written.store, config: config)
            try check(offered == 1 && written.store.hasWrittenDocument(card: card.id),
                      "that card offers Open document and nothing else: \(offered)")
            let line = NativeTaskCardView.underHeading(card.milestone, card: card)
            try check(line.hasPrefix("Saved 2") && !line.contains("couldn't"), "its line says what was saved, once: \(line)")
            try check(NativeTaskDelivery.arrivesAsCard(arrived), "it draws as the same card in the companion's conversation")
            let small = CompanionPanelView.recent([arrived])
            try check(small.count == 1 && CompanionPanelView.shownText(arrived) == "I couldn't finish the planting plan. I'd written 2 of 3 sections.",
                      "the companion's small window says it couldn't finish, as before: \(CompanionPanelView.shownText(arrived))")
            written.store.openWorkDocument(card: card.id)
            let shown = written.store.shownWorkDocument
            try check(shown?.text.contains("Sow in March.") == true && shown?.status.isEmpty == false,
                      "it opens what was written, with the line above the text")
        }
        let reasonWork = try NativeTaskDeliverySelftest.work(
            try LocalChatRepository(inMemory: true, artifactDirectory: NativeTaskDeliverySelftest.scratch), workerType: "document", title: "Planting plan")
        let reasonSnapshot = try NativeTaskDeliverySelftest.snapshot(
            reasonWork.reference, remote: reasonWork.remote, state: "failed",
            checkpoint: ["phase": "draft", "outline": outline, "drafts": ["Bed one has lettuce.", "Sow in March."], "failure_reason": "progress_too_large"])
        let reasoned = NativeTaskDelivery.resultMessage(reference: reasonWork.reference, snapshot: reasonSnapshot, scheduled: false)
        let reasonCard = NativeTaskDeliverySelftest.card(reasoned)
        try check(reasonCard?.milestone.hasPrefix(NativeDocumentWorker.progressTooLargeMessage) == true
                  && reasonCard?.milestone.hasSuffix("Saved 2 sections of 3.") == true,
                  "a card that gives a reason still says how much was saved: \(reasonCard?.milestone ?? "none")")
        try check(reasoned?.delivery?.unseen == "I couldn't finish the planting plan. I'd written 2 of 3 sections. "
                  + NativeDocumentWorker.progressTooLargeMessage
                  && reasoned.map(CompanionPanelView.shownText) == reasoned?.delivery?.unseen,
                  "the reason on the card reaches the companion through the delivered record: \(reasoned?.delivery?.unseen ?? "none")")
        let gapped = try await ended("document", drafts: ["Bed one has lettuce.", " ", "Water at dusk."])
        let gappedHeard = gapped.told.first.map { NativeTurnHistoryMessage($0).text } ?? ""
        try check(gappedHeard.contains("2 of 3") && !gappedHeard.contains("3 of 3"),
                  "the companion is told the same count the card shows: \(gappedHeard)")
        for (name, other) in [("a document that couldn't finish before writing anything", try await ended("document", drafts: [])),
                              ("a document with only an empty section", try await ended("document", drafts: [" "])),
                              ("a lookup that couldn't finish", try await ended("research", drafts: []))] {
            let only = other.told.first
            try check(other.told.count == 1 && !NativeTaskDeliverySelftest.hasCard(other.reply) && !NativeTaskDeliverySelftest.hasCard(only)
                      && only?.text.isEmpty == false && only?.delivery?.unseen == nil,
                      "\(name) is told once in a sentence, with no card, as before: \(other.told.count)")
            try check(other.store.artifactRecords.isEmpty, "\(name) adds nothing to the Library")
        }
    }

    static func library() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("tandem-pane-library-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: directory)
        let work = try NativeTaskDeliverySelftest.work(repository, workerType: "document", title: "Planting plan")
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository,
                              attachmentStore: NativeAttachmentStore(directory: directory), artifactPersistenceEnabled: false)
        await store.connect()
        store.select(work.conversationID)
        let stopped = try NativeTaskDeliverySelftest.snapshot(work.reference, remote: work.remote, state: "canceled",
            checkpoint: ["phase": "draft", "outline": outline, "drafts": ["Bed one has lettuce.", "Sow in March."]], canceled: true)
        _ = try NativeTaskDeliverySelftest.save(repository, work, stopped)
        store.reloadNativeTaskReferences()
        store.openWorkDocument(card: work.reference.id.uuidString)
        let before = store.shownWorkDocument
        try check(before?.text.contains("Sow in March.") == true && store.artifactRecords.isEmpty,
                  "with no Library entry yet the pane shows the written sections")
        if let update = try repository.projectTask(id: work.reference.id, snapshot: nil) { store.applyNativeTaskUpdates([update]) }
        guard let record = store.artifactRecords.first, store.artifactRecords.count == 1 else {
            throw Failure(description: "the stopped document reaches the Library")
        }
        let saved = store.shownWorkDocument
        try check(saved?.text == store.artifactVersions(record.id).last.flatMap(store.artifactText) && saved?.title == "Planting plan"
                  && saved?.status == before?.status,
                  "once saved the pane shows the Library entry, with the same line above it")
        _ = store.recordArtifact(ArtifactDraft(
            kind: .document, title: "Planting plan, revised", conversationID: work.conversationID, originTitle: "Reading rooms",
            messageID: nil, sourceKey: "canvas:revise:0:plan", data: Data("# Planting plan\n\nBeds, revised.".utf8),
            mime: "text/markdown", fileExtension: "md"), revising: record.id)
        let revised = store.shownWorkDocument
        try check(revised?.text == "# Planting plan\n\nBeds, revised." && revised?.title == "Planting plan, revised",
                  "after a person revises it the pane shows the current version: \(revised?.text ?? "none")")
        try check(before?.status.isEmpty == false && revised?.status.isEmpty == true,
                  "the stopped line goes once the pane shows a version a person wrote, was: \(revised?.status ?? "none")")

        let finished = try NativeTaskDeliverySelftest.work(repository, workerType: "document", title: "Winter reading plan",
                                                           conversationID: work.conversationID)
        let done = try NativeTaskDeliverySelftest.snapshot(finished.reference, remote: finished.remote, state: "completed",
            result: ["kind": "document_report", "query": finished.reference.request.objective, "report": "# Winter reading plan\n\nWeek one.", "sources": []])
        if let update = try NativeTaskDeliverySelftest.save(repository, finished, done) { store.applyNativeTaskUpdates([update]) }
        store.reloadNativeTaskReferences()
        guard let delivered = try NativeTaskDeliverySelftest.delivered(repository, finished.conversationID).compactMap(NativeTaskDelivery.onlyDocument).last,
              let finishedID = store.taskPieceIDs[ChatStore.taskArtifactSourceKey(finished.remote)] else {
            throw Failure(description: "the finished document is delivered and saved")
        }
        store.openWorkDocument(delivered)
        try check(store.shownWorkDocument?.text == "# Winter reading plan\n\nWeek one.", "a finished document opens with its text")
        _ = store.recordArtifact(ArtifactDraft(
            kind: .document, title: "Winter reading plan", conversationID: work.conversationID, originTitle: "Reading rooms",
            messageID: nil, sourceKey: "canvas:revise:0:winter", data: Data("# Winter reading plan\n\nWeek one and two.".utf8),
            mime: "text/markdown", fileExtension: "md"), revising: finishedID)
        try check(store.shownWorkDocument?.text == "# Winter reading plan\n\nWeek one and two.",
                  "opened from its chat, a revised document shows the Library's current version")
    }

    static func stopsOnlyWriting() async throws {
        let soon = { ContinuousClock.now.advanced(by: .seconds(60)) }
        func quick<Value>(_ work: () async -> Value) async -> (result: Value, fast: Bool) {
            let began = ContinuousClock.now
            let result = await work()
            return (result, began.duration(to: .now) < .seconds(20))
        }
        let lookups = try LocalChatRepository(inMemory: true, artifactDirectory: NativeTaskDeliverySelftest.scratch)
        let lookup = try NativeTaskDeliverySelftest.work(lookups)
        let lookupStore = await NativeTaskDeliverySelftest.store(lookups)
        let none = await quick { await NativeToolEvalStopPartway.stop(lookupStore, repository: lookups, conversationID: lookup.conversationID,
                                                                        until: soon(), after: 1) }
        try check(none.result == nil && none.fast, "a run with nothing being written isn't held waiting for a section")
        let finished = try LocalChatRepository(inMemory: true, artifactDirectory: NativeTaskDeliverySelftest.scratch)
        let done = try NativeTaskDeliverySelftest.work(finished, workerType: "document", title: "Planting plan")
        _ = try NativeTaskDeliverySelftest.save(finished, done, try NativeTaskDeliverySelftest.snapshot(
            done.reference, remote: done.remote, state: "canceled",
            checkpoint: ["phase": "draft", "outline": outline, "drafts": ["Bed one has lettuce.", "Sow in March."]], canceled: true))
        let finishedStore = await NativeTaskDeliverySelftest.store(finished)
        let ended = await quick { await NativeToolEvalStopPartway.stop(finishedStore, repository: finished, conversationID: done.conversationID,
                                                                         until: soon(), after: 1) }
        try check(ended.result == nil && ended.fast, "a document that already ended isn't stopped again")
        let settled = await quick { await NativeToolEvalStopPartway.ended(finishedStore, repository: finished, conversationID: done.conversationID,
                                                                            until: soon()) }
        try check(settled.result && settled.fast, "a stopped document counts as ended at once")
        let writing = try LocalChatRepository(inMemory: true, artifactDirectory: NativeTaskDeliverySelftest.scratch)
        let live = try NativeTaskDeliverySelftest.work(writing, workerType: "document", title: "Planting plan")
        _ = try NativeTaskDeliverySelftest.save(writing, live, try NativeTaskDeliverySelftest.snapshot(
            live.reference, remote: live.remote, state: "running",
            checkpoint: ["phase": "draft", "outline": outline, "drafts": ["Bed one has lettuce.", "Sow in March."]]))
        let writingStore = await NativeTaskDeliverySelftest.store(writing)
        let early = await quick { await NativeToolEvalStopPartway.stop(writingStore, repository: writing, conversationID: live.conversationID,
                                                                         until: ContinuousClock.now.advanced(by: .milliseconds(600)), after: 3) }
        try check(early.result == nil, "a document with fewer written sections than asked for isn't stopped")
        let pressed = await quick { await NativeToolEvalStopPartway.stop(writingStore, repository: writing, conversationID: live.conversationID,
                                                                           until: soon(), after: 2) }
        try check(pressed.result == live.reference.id && pressed.fast, "a document with enough written sections is the one picked to stop")
    }

    static func stopping() throws {
        defer { NativeToolEvalStopPartway.choose([]) }
        try check(NativeToolEvalStopPartway.choose(["--tool-eval-live"]) == nil && NativeToolEvalStopPartway.sections == nil,
                  "a live run stops nothing unless asked")
        try check(NativeToolEvalStopPartway.choose([NativeToolEvalStopPartway.flag, "2"]) == nil && NativeToolEvalStopPartway.sections == 2,
                  "a live run can be asked to stop a document after two written sections")
        for wrong in [[NativeToolEvalStopPartway.flag], [NativeToolEvalStopPartway.flag, "0"], [NativeToolEvalStopPartway.flag, "soon"]] {
            try check(NativeToolEvalStopPartway.choose(wrong) != nil && NativeToolEvalStopPartway.sections == nil,
                      "a stop point that isn't a count of 1 or more is refused: \(wrong)")
        }
        let two = try checkpoint(["phase": "draft", "outline": outline, "drafts": ["Bed one has lettuce.", " ", "Water at dusk."]])
        try check(NativeToolEvalStopPartway.written(two) == 2 && NativeToolEvalStopPartway.written(nil) == 0,
                  "only sections with text count as written")
    }

    static func covered() throws {
        let rows = [UUID(), UUID()]
        let reply = UUID()
        var follow = TranscriptFollow()
        follow.scope("covered", sends: 0)
        follow.replies([rows[1]], rows: rows)
        follow.replies([rows[1], reply], rows: rows + [UUID(), reply], covered: true)
        try check(follow.unseenReplies([rows[1], reply]) == [reply], "a reply that arrives while the document covers the chat stays unread")
        var open = TranscriptFollow()
        open.scope("open", sends: 0)
        open.replies([rows[1]], rows: rows)
        open.replies([rows[1], reply], rows: rows + [UUID(), reply])
        try check(open.unseenReplies([rows[1], reply]).isEmpty, "the same reply in a chat you're watching is read as it arrives")
    }

    static func widths() throws {
        try check(WorkDocumentMetrics.paneWidth(available: 1400) == WorkDocumentMetrics.width, "a wide window gives the pane its full width")
        let tight = WorkDocumentMetrics.paneWidth(available: 900)
        try check(tight.map { $0 < WorkDocumentMetrics.width && 900 - $0 > WorkDocumentMetrics.minimumConversation } == true,
                  "a tighter window narrows the pane and keeps room for the chat: \(String(describing: tight))")
        try check(WorkDocumentMetrics.paneWidth(available: 700) == nil, "when both don't fit, the document takes the chat's place")
    }

    static func controls() async throws {
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = NSApplication.shared.accessibilityAttributeValue(enhanced) ?? false
        NSApplication.shared.accessibilitySetValue(true, forAttribute: enhanced)
        defer { NSApplication.shared.accessibilitySetValue(previous, forAttribute: enhanced) }
        MenuAccessSelftest.settle()
        let store = ChatStore()
        let disk = EndpointEditorFixtureDisk()
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { disk.contents },
                                 nativeMCP: NativeMCPManager(servers: []), writeConfiguration: { disk.contents = $0 })
        let document = WorkDocument(id: "d", title: "Planting plan", text: "# Planting plan\n\nText.", sources: [], finished: false, status: "")
        try check(MenuAccessSelftest.buttons(WorkDocumentPane(document: document, onClose: {}), store: store, config: config) == 2,
                  "the pane has Download and Close, and no Stop")
        try check(MenuAccessSelftest.buttons(WorkDocumentPane(document: document, fills: true, onClose: {}), store: store, config: config) == 2,
                  "the narrow pane has Back to chat and Download")

        let running = try OngoingWorkFixture.reference(conversationID: "c", title: "Planting plan", workerType: "document", state: "running",
                                                       checkpoint: ["phase": "draft", "outline": outline, "drafts": ["A."]])
        let research = try OngoingWorkFixture.reference(conversationID: "c", title: "Lumber prices", state: "running")
        func card(_ reference: NativeTaskReference) throws -> NativeDisplayBlock {
            .taskCard(try NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot).card)
        }
        let withOpen = NativeDisplayBlocksView(blocks: [try card(running)], onCancel: { _ in }, onOpenDocument: { _ in })
        try check(MenuAccessSelftest.buttons(withOpen, store: store, config: config) == 2, "a running document's card offers Open document and Stop")
        let other = NativeDisplayBlocksView(blocks: [try card(research)], onCancel: { _ in }, onOpenDocument: { _ in })
        try check(MenuAccessSelftest.buttons(other, store: store, config: config) == 1, "a running lookup's card offers only Stop")
        var stopped = running
        stopped.snapshot = try snapshot(running, state: "canceled", checkpoint: ["phase": "draft", "outline": outline, "drafts": ["A."]])
        let ended = NativeDisplayBlocksView(blocks: [try card(stopped)], onCancel: { _ in }, onOpenDocument: { _ in })
        try check(MenuAccessSelftest.buttons(ended, store: store, config: config) == 1,
                  "a stopped document's card with something written offers Open document and nothing else")
        let stoppedCard = try NativeTaskProjection.display(reference: stopped, snapshot: stopped.snapshot).card
        let under = NativeTaskCardView.underHeading(stoppedCard.milestone, card: stoppedCard)
        try check(stoppedCard.milestone.hasPrefix("Stopped. Saved") && under.hasPrefix("Saved") && !under.contains("Stopped"),
                  "a stopped document's card says stopped once, in its heading: \(under)")
        var asking = running
        asking.snapshot = try snapshot(running, state: "needs_decision", checkpoint: ["phase": "draft", "outline": outline, "drafts": ["A."]],
                                       decision: ["id": "again", "prompt": "The last step didn't finish.", "choices": ["retry"]])
        let retry = NativeDisplayBlocksView(blocks: [try card(asking)], onCancel: { _ in }, onRetry: { _ in }, onOpenDocument: { _ in })
        try check(MenuAccessSelftest.buttons(retry, store: store, config: config) == 2,
                  "a document waiting to be tried again keeps its two answers and nothing else")
        var halting = running
        halting.snapshot = try snapshot(running, state: "running", checkpoint: ["phase": "draft", "outline": outline, "drafts": ["A."]])
        halting.cancelRequested = true
        let stopping = NativeDisplayBlocksView(blocks: [try card(halting)], onCancel: { _ in }, onOpenDocument: { _ in })
        try check(MenuAccessSelftest.buttons(stopping, store: store, config: config) == 1,
                  "a document that is still stopping keeps Open document")
        var haltingAsked = asking
        haltingAsked.cancelRequested = true
        var askedCard = try NativeTaskProjection.display(reference: haltingAsked, snapshot: haltingAsked.snapshot).card
        askedCard.choices = ["retry"]
        let stoppingAsked = NativeDisplayBlocksView(blocks: [.taskCard(askedCard)], onCancel: { _ in }, onRetry: { _ in }, onOpenDocument: { _ in })
        try check(MenuAccessSelftest.buttons(stoppingAsked, store: store, config: config) == 2,
                  "a document stopped while it was waiting keeps its one answer and Open document")
        var blank = running
        blank.snapshot = try snapshot(running, state: "canceled", checkpoint: ["phase": "draft", "outline": outline, "drafts": [" "]])
        let blankCard = try NativeTaskProjection.display(reference: blank, snapshot: blank.snapshot).card
        try check(!blankCard.milestone.contains("Saved 1"), "an empty section isn't counted as saved: \(blankCard.milestone)")
        var unwritten = running
        unwritten.snapshot = try snapshot(running, state: "canceled", checkpoint: ["phase": "outline"])
        let unwrittenCard = try NativeTaskProjection.display(reference: unwritten, snapshot: unwritten.snapshot).card
        try check(NativeTaskCardView.underHeading(unwrittenCard.milestone, card: unwrittenCard) == unwrittenCard.milestone,
                  "a document stopped before anything was written keeps its whole sentence: \(unwrittenCard.milestone)")
        let bare = NativeDisplayBlocksView(blocks: [try card(stopped)], onCancel: { _ in }, onOpenDocument: { _ in }, canOpenDocument: { _ in false })
        try check(MenuAccessSelftest.buttons(bare, store: store, config: config) == 0,
                  "a document stopped before anything was written has nothing to open")
        let never = NativeDisplayBlocksView(blocks: [try card(running)], onCancel: { _ in }, onOpenDocument: { _ in }, canOpenDocument: { _ in false })
        try check(MenuAccessSelftest.buttons(never, store: store, config: config) == 2,
                  "a running document's card offers Open document before anything is written")
        var halted = research
        halted.snapshot = try snapshot(research, state: "canceled", checkpoint: [:])
        let lookup = NativeDisplayBlocksView(blocks: [try card(halted)], onCancel: { _ in }, onOpenDocument: { _ in })
        try check(MenuAccessSelftest.buttons(lookup, store: store, config: config) == 0, "a stopped lookup's card gains no Open document")
        let unwired = NativeDisplayBlocksView(blocks: [try card(running)], onCancel: { _ in })
        try check(MenuAccessSelftest.buttons(unwired, store: store, config: config) == 1,
                  "where the pane isn't offered, the document's card keeps only Stop")
    }
}
