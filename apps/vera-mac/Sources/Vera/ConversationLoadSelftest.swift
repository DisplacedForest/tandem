import Foundation

final class ConversationLoadFlakyRepository: ChatRepository, @unchecked Sendable {
    private let base: LocalChatRepository
    private let lock = NSLock()
    private var failures: Int

    init(_ base: LocalChatRepository, failures: Int) {
        self.base = base
        self.failures = failures
    }

    func listConversations() throws -> [Conversation] { try base.listConversations() }
    func messages(conversationID: String) throws -> [Message] {
        let failing = lock.withLock { () -> Bool in
            guard failures > 0 else { return false }
            failures -= 1
            return true
        }
        if failing { throw NativeToolError.failed("Synthetic load failure") }
        return try base.messages(conversationID: conversationID)
    }
    func recentMessages(conversationID: String, limit: Int) throws -> [Message] { try base.recentMessages(conversationID: conversationID, limit: limit) }
    func saveConversation(_ conversation: Conversation) throws { try base.saveConversation(conversation) }
    func saveMessage(_ message: Message, conversationID: String, ordinal: Int) throws { try base.saveMessage(message, conversationID: conversationID, ordinal: ordinal) }
    func deleteConversation(_ id: String) throws { try base.deleteConversation(id) }
    func conversation(originType: String, originID: String) throws -> Conversation? { try base.conversation(originType: originType, originID: originID) }
    func createOriginConversation(_ conversation: Conversation, seed: Message) throws { try base.createOriginConversation(conversation, seed: seed) }
    func referencedAttachmentFileNames() throws -> Set<String> { try base.referencedAttachmentFileNames() }
}

@MainActor
enum ConversationLoadSelftest {
    static let require = NativeTaskFixture.require

    static func run() async throws {
        try await deliveryIntoEmptySelection()
        try await revealFromUnloaded()
        try await failedLoadShowsNextTime()
        try await returnSendsAfterTheKeyPress()
        print("  conversation load OK (a delivery into a selected empty conversation loads every stored message, the finished entry reveals its result, a failed load shows next time, Return sends after the key press)")
    }

    static func store(_ repository: any ChatRepository) async -> ChatStore {
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: NativePreferenceStubTransport(classifierReply: "{}"),
                              repository: repository, nativeTaskClient: .live, nativeSearchAvailable: { false }, artifactPersistenceEnabled: false)
        await store.connect()
        store.stopNativeTaskRecovery()
        return store
    }

    static func deliveryIntoEmptySelection() async throws {
        let repository = try NativeTaskDeliverySelftest.memoryRepository()
        let work = try NativeTaskDeliverySelftest.work(repository)
        _ = try NativeTaskDeliverySelftest.save(repository, work, try NativeTaskDeliverySelftest.research(work))
        let store = await store(repository)
        let id = work.conversationID
        func shown() -> [Message] { store.conversations.first { $0.id == id }?.messages ?? [] }
        try require(shown().isEmpty, "The conversation starts unloaded")
        store.selectedID = id
        _ = try repository.deliverTaskMessages(id: work.reference.id)
        _ = store.reconcileDeliveredMessages()
        let stored = try repository.messages(conversationID: id)
        try require(stored.count >= 2 && shown().map(\.id) == stored.map(\.id),
                    "A delivery into a selected conversation with an empty list shows every stored message: \(shown().count) of \(stored.count)")
        store.select(id)
        try require(shown().map(\.id) == stored.map(\.id), "Selecting it again keeps every stored message")
    }

    static func revealFromUnloaded() async throws {
        let repository = try NativeTaskDeliverySelftest.memoryRepository()
        let work = try NativeTaskDeliverySelftest.work(repository)
        _ = try NativeTaskDeliverySelftest.save(repository, work, try NativeTaskDeliverySelftest.research(work))
        _ = try repository.deliverTaskMessages(id: work.reference.id)
        let store = await store(repository)
        let id = work.conversationID
        func shown() -> [Message] { store.conversations.first { $0.id == id }?.messages ?? [] }
        store.selectedID = nil
        store.refreshNativeTaskDeliveries()
        try require(shown().isEmpty, "The conversation with the finished result starts unloaded")
        guard let delivered = store.deliveredMessageID(for: work.reference.id) else { throw NativeTaskFixture.Failure.assertion("The result was delivered") }
        store.revealOngoingWork(work.reference)
        let stored = try repository.messages(conversationID: id)
        try require(store.selectedID == id && store.pendingHighlightMessageID == delivered && shown().contains { $0.id == delivered }
                    && shown().map(\.id) == stored.map(\.id),
                    "Clicking the finished entry loads the whole transcript and points at its result: \(shown().count) of \(stored.count)")
    }

    static func failedLoadShowsNextTime() async throws {
        let base = try NativeTaskDeliverySelftest.memoryRepository()
        let work = try NativeTaskDeliverySelftest.work(base)
        _ = try NativeTaskDeliverySelftest.save(base, work, try NativeTaskDeliverySelftest.research(work))
        let repository = ConversationLoadFlakyRepository(base, failures: 1)
        let store = await store(repository)
        let id = work.conversationID
        func shown() -> Int { store.conversations.first { $0.id == id }?.messages.count ?? -1 }
        store.select(id)
        try require(shown() == 0, "The first load fails and leaves the list empty")
        store.showUnloadedConversation("not-this-one")
        try require(shown() == 0, "Showing another conversation leaves this one alone")
        store.showUnloadedConversation(id)
        try require(shown() == (try base.messages(conversationID: id).count) && shown() > 0, "The empty view that's showing loads its messages again")
    }

    static func returnSendsAfterTheKeyPress() async throws {
        var sent = 0
        ComposerReturn.send { sent += 1 }
        try require(sent == 0, "Return sends nothing during the key press itself")
        for _ in 0..<50 where sent == 0 { await Task.yield(); try await Task.sleep(for: .milliseconds(5)) }
        try require(sent == 1, "Return sends once, right after the key press")
        var selected: String? = "first"
        var held = 0
        ComposerReturn.send(to: "first", current: { selected }) { held += 1 }
        selected = "second"
        for _ in 0..<20 { await Task.yield(); try await Task.sleep(for: .milliseconds(5)) }
        try require(held == 0, "A send for a conversation that's no longer selected doesn't go into another one")
        ComposerReturn.send(to: "second", current: { selected }) { held += 1 }
        for _ in 0..<50 where held == 0 { await Task.yield(); try await Task.sleep(for: .milliseconds(5)) }
        try require(held == 1, "A send for the selected conversation goes through")
    }
}
