import Foundation

@MainActor
enum WorkDocumentShot {
    static let views: Set<String> = ["document-beside-chat", "document-beside-chat-finished", "document-beside-chat-narrow",
                                     "document-beside-companion", "document-beside-chat-stopped", "document-beside-chat-failed"]
    static let title = "Raised bed planting plan"
    static let request = "Write me a planting plan for the three raised beds, with what goes where and when to sow."
    static let reply = "I'll write the planting plan for your three raised beds."

    static let outline: [[String: Any]] = [
        ["heading": "What goes in each bed", "instructions": ""],
        ["heading": "Sowing calendar", "instructions": ""],
        ["heading": "Watering and feeding", "instructions": ""],
        ["heading": "What to do in the first week", "instructions": ""],
    ]

    static let sections = [
        "**Bed one, nearest the house,** gets the salad crops you pick most often: two rows of lettuce, a row of radishes and a short row of spring onions along the front edge.\n\n**Bed two** takes the climbers. Peas go on the north side so they don't shade anything, with carrots and beetroot in front of them.\n\n**Bed three** is for the hungry plants: four tomato plants down the middle, basil between them, and a border of marigolds.",
        "| Crop | Sow | Where |\n|---|---|---|\n| Radishes | Early March | Bed one, direct |\n| Lettuce | Mid March, then every three weeks | Bed one, direct |\n| Peas | Late March | Bed two, direct |\n| Carrots and beetroot | April | Bed two, direct |\n| Tomatoes | Start indoors in March, plant out late May | Bed three |\n\nSow the lettuce in short rows a few weeks apart so it doesn't all come ready at once.",
        "Water in the morning and aim at the soil, not the leaves. The salad bed dries out fastest and wants a soak every other day in warm weather.\n\nThe tomatoes need feeding once the first fruits set. Nothing else needs more than the compost you dig in at the start.",
        "1. Clear the beds and fork in a bucket of compost per square metre.\n2. Rake level and mark the rows with string.\n3. Sow the radishes and the first lettuce row.\n4. Put the pea supports up now, before anything is in the way.",
    ]

    static func store(finished: Bool, companion: Bool = false, stopped: Bool = false, failed: Bool = false) -> ChatStore {
        let store = ChatStore()
        let conversationID = "document-beside-chat-shot"
        store.nativeTaskEngine.set(OngoingWorkFixture.engineBase)
        let report = "# \(title)\n\n" + zip(outline, sections).map { "## \($0["heading"] as? String ?? "")\n\n\($1)" }.joined(separator: "\n\n") + "\n"
        let reference = try? OngoingWorkFixture.reference(
            conversationID: conversationID, title: title, workerType: "document",
            state: finished ? "completed" : stopped ? "canceled" : failed ? "failed" : "running",
            result: finished ? ["kind": "document_report", "query": title, "title": title, "report": report, "sources": []] : nil,
            cancelRequested: stopped,
            checkpoint: finished ? [:] : ["phase": "draft", "outline": outline, "drafts": Array(sections.prefix(2)), "revisions": []])
        let start = Date(timeIntervalSince1970: 1_762_950_000)
        var messages = [Message(role: .user, text: request, createdAt: start)]
        var answer = Message(role: .assistant, text: reply, createdAt: start.addingTimeInterval(4))
        if let reference, let shown = try? NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot) {
            if finished, let snapshot = reference.snapshot {
                messages.append(answer)
                if let delivered = NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: false,
                                                                    now: start.addingTimeInterval(240)) {
                    messages.append(delivered)
                }
            } else if failed, let snapshot = reference.snapshot,
                      let delivered = NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: false,
                                                                       now: start.addingTimeInterval(240)) {
                messages.append(answer)
                messages.append(delivered)
            } else {
                answer.displayBlocks = [.taskCard(shown.card)]
                messages.append(answer)
            }
            store.nativeTaskReferences = [reference]
            if companion {
                store.conversations.insert(Conversation(id: conversationID, title: "Ada", messages: messages, updatedAt: start,
                                                        originType: ChatStore.veraThreadOriginType, originID: ChatStore.veraThreadOriginID), at: 0)
                store.ensureVeraThread()
            } else {
                store.conversations.insert(Conversation(id: conversationID, title: "Raised beds", messages: messages, updatedAt: start), at: 0)
            }
            store.selectedID = conversationID
            store.openWorkDocument = OpenWorkDocument(referenceID: reference.id, artifact: nil, conversationID: conversationID)
        }
        return store
    }
}
