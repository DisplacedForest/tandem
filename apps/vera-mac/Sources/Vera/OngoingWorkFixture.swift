import Foundation

@MainActor
enum OngoingWorkFixture {
    static let engineBase = URL(string: "https://engine.test/api")!

    static func reference(conversationID: String, title: String, workerType: String = "research",
                          state: String?, result: [String: Any]? = nil, decision: [String: Any]? = nil,
                          cancelRequested: Bool = false, updatedAt: Double = 1.0,
                          checkpoint: [String: Any] = [:],
                          request custom: NativeResearchTaskRequest? = nil) throws -> NativeTaskReference {
        let request = try custom ?? NativeResearchTaskRequest(objective: title, deliverables: ["A short summary"],
                                                              workerType: workerType, title: title)
        let create = NativeTaskCreateRequest(request: request, idempotencyKey: UUID())
        let body = try create.encoded()
        let remote = UUID().uuidString
        let engine = try NativeTaskEngineIdentity(engineBase)
        var reference = NativeTaskReference(
            id: UUID(),
            origin: NativeTaskOrigin(conversationID: conversationID, userMessageID: UUID(), assistantMessageID: UUID()),
            engine: engine, request: request, createRequest: create, body: body, profile: nil,
            remoteTaskID: remote, deliveryState: .accepted, cancelRequested: cancelRequested,
            cancelDelivered: false, lastDeliveryError: nil, snapshot: nil)
        guard let state else { return reference }
        let envelope = try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:]
        var object: [String: Any] = [
            "id": remote, "worker_type": workerType, "payload": envelope["payload"] ?? [:],
            "state": state, "checkpoint": checkpoint, "cancel_requested": false,
            "generation": 1, "updated_at": updatedAt,
        ]
        object["result"] = result
        object["decision"] = decision
        reference.snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: NativeTaskClient.canonical(object))
        return reference
    }

    static func unfinishedReferences() -> [NativeTaskReference] {
        let work: [(String, Bool, String?)] = [
            ("Plan the spring beds", false, nil),
            ("Get the seed swap ready", true, nil),
            ("Order the fruit trees", true, NativeTaskStop.left)
        ]
        return work.compactMap { title, undone, stop in
            var result: [String: Any] = ["kind": "companion_report", "query": title, "report": title, "sources": [],
                                         "shape": NativeCompanionShape.answer]
            if undone { result["leftUndone"] = true }
            if let stop { result["stop"] = ["reason": stop, "step": "Place the order"] }
            return try? reference(conversationID: "garden-work", title: title, workerType: "companion", state: "completed", result: result)
        }
    }

    static let refusedTitle = "Ask the nursery when the plum trees arrive"
    static let refusedReply = "I can't reach the nursery's ordering service, so I couldn't find out when the plum trees arrive."
    static let writtenTitle = "Write a watering plan for the garden"
    static let writtenReply = "# Watering plan\n\nWater the north bed on Mondays and Thursdays, early in the morning.\n\n## South bed\n\nOnce a week is enough, because it stays shaded."

    static func noToolReferences(conversationID: String) throws -> [NativeTaskReference] {
        let checkpoint = NativeCompanionCheckpoint()
        let refused = try NativeCompanionPromise.undone(try NativeCompanionWorker.report(checkpoint, assignment: refusedTitle,
            text: NativeCompanionPromise.nothingHappened + "\n\n" + refusedReply, keep: false), message: NativeCompanionPromise.nothingHappened)
        let written = try NativeCompanionWorker.report(checkpoint, assignment: writtenTitle, text: writtenReply, keep: true)
        return try [(refusedTitle, refused), (writtenTitle, written)].map { title, step in
            try reference(conversationID: conversationID, title: title, workerType: "companion", state: step.state.rawValue,
                          result: try NativeTaskStore.object(step.result ?? Data()), checkpoint: try NativeTaskStore.object(step.checkpoint))
        }
    }

    static func documentResult(_ title: String) -> [String: Any] {
        ["kind": "document_report", "query": title, "report": "# \(title)\n\nThe plan is ready to read.", "sources": []]
    }

    static let decision: [String: Any] = [
        "id": "choice", "prompt": "The report didn't cite its sources correctly. Retry this step?", "choices": ["retry"],
    ]

    static func store() -> ChatStore {
        let store = ChatStore()
        let conversation = Conversation(id: "ongoing-work-shot", title: "Workshop plans", messages: [], updatedAt: Date())
        store.conversations.insert(conversation, at: 0)
        store.selectedID = conversation.id
        store.nativeTaskEngine.set(engineBase)
        let references = [
            try? reference(conversationID: conversation.id, title: "Compare insulation options",
                           state: "needs_decision", decision: decision),
            try? reference(conversationID: conversation.id, title: "Lumber prices this month", state: "running"),
            try? reference(conversationID: conversation.id, title: "Workshop plan", workerType: "document",
                           state: "completed", result: documentResult("Workshop plan")),
        ]
        store.nativeTaskReferences = references.compactMap { $0 }
        return store
    }

    static func snapshot(_ reference: NativeTaskReference, state: String, result: [String: Any]? = nil) throws -> NativeTaskSnapshot {
        let envelope = try JSONSerialization.jsonObject(with: reference.body) as? [String: Any] ?? [:]
        var object: [String: Any] = [
            "id": reference.remoteTaskID ?? "", "worker_type": reference.createRequest.workerType, "payload": envelope["payload"] ?? [:],
            "state": state, "checkpoint": [String: Any](), "cancel_requested": false, "generation": 1, "updated_at": 1.0,
        ]
        object["result"] = result
        return try JSONDecoder().decode(NativeTaskSnapshot.self, from: NativeTaskClient.canonical(object))
    }

    static func deliveredDocumentStore() throws -> (store: ChatStore, item: CompanionActivityItem) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tandem-delivered-document-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: directory)
        let conversation = Conversation(id: "delivered-document-shot", title: "Workshop plans", messages: [], updatedAt: Date())
        try repository.saveConversation(conversation)
        let user = Message(role: .user, text: "Write up the workshop plan.", createdAt: Date())
        let answer = Message(role: .assistant, text: "I'll write up the workshop plan.", createdAt: Date(), state: .complete)
        try repository.saveMessage(user, conversationID: conversation.id, ordinal: 0)
        try repository.saveMessage(answer, conversationID: conversation.id, ordinal: 1)
        let request = try NativeResearchTaskRequest(objective: "Workshop plan", deliverables: ["A short plan"],
                                                    workerType: "document", title: "Workshop plan")
        let engine = try NativeTaskEngineIdentity(engineBase)
        let prepared = try repository.prepareTaskReference(
            origin: NativeTaskOrigin(conversationID: conversation.id, userMessageID: user.id, assistantMessageID: answer.id),
            engine: engine, request: request, profile: nil)
        var reference = prepared
        reference.remoteTaskID = UUID().uuidString
        let queued = try snapshot(reference, state: "queued")
        _ = try repository.acknowledgeTaskReference(id: reference.id, snapshot: queued)
        _ = try repository.projectTask(id: reference.id, snapshot: queued)
        let finished = try snapshot(reference, state: "completed", result: documentResult("Workshop plan"))
        _ = try repository.acknowledgeTaskReference(id: reference.id, snapshot: finished)
        _ = try repository.projectTask(id: reference.id, snapshot: finished)
        _ = try repository.deliverTaskMessages(id: reference.id)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository,
                              attachmentStore: NativeAttachmentStore(directory: directory), artifactPersistenceEnabled: false)
        store.conversations = try repository.listConversations()
        store.selectedID = conversation.id
        store.reloadNativeTaskReferences()
        store.reloadArtifacts()
        guard let saved = store.nativeTaskReferences.first(where: { $0.id == reference.id }) else {
            throw NativeTaskHTTPError.invalidResponse
        }
        let shown = try repository.taskProjection(id: saved.id)?.snapshot ?? saved.snapshot
        let display = try NativeTaskProjection.display(reference: saved, snapshot: shown)
        let item = CompanionOverviewModel.taskItem(card: display.card, reference: saved, decision: nil,
                                                   hasArtifact: display.artifact != nil && store.settledBeforeDelivery(saved.id), date: Date())
        return (store, item)
    }

    static let changedAssignment = "Compare quiet reading spaces at two public libraries using their official websites."
    static let changedBefore = "Compare quiet reading spaces at three public libraries using their official websites."

    static func asideStore() -> ChatStore {
        let store = ChatStore()
        let conversation = Conversation(id: "aside-work-shot", title: "Companion", messages: [], updatedAt: Date())
        store.conversations.insert(conversation, at: 0)
        store.selectedID = conversation.id
        let changed = try? ChatStore.companionRequest(changedAssignment, carried: NativeCompanionCarried(request: changedBefore))
        let references = [
            try? reference(conversationID: conversation.id, title: "Quiet reading spaces", workerType: "companion", state: "running"),
            try? reference(conversationID: conversation.id, title: "New Fernhollow restaurants", workerType: "companion", state: "paused"),
            try? reference(conversationID: conversation.id, title: "Library hours", workerType: "companion", state: "running",
                           request: changed),
            try? reference(conversationID: conversation.id, title: "Garden notes", workerType: "companion", state: "archived_later"),
        ]
        store.nativeTaskReferences = references.compactMap { $0 }
        return store
    }

    static func asideItems(_ store: ChatStore) -> [CompanionActivityItem] {
        store.nativeTaskReferences.enumerated().compactMap { index, reference in
            guard let display = try? NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot) else { return nil }
            return CompanionOverviewModel.taskItem(card: display.card, reference: reference, decision: nil, hasArtifact: false,
                                                   date: Date().addingTimeInterval(-Double(index + 1) * 120))
        }
    }
}
