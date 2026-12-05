import Foundation

final class MemoryStatesService: NativeMemoryServing, @unchecked Sendable {
    enum Address: Sendable {
        case answering
        case serverError
        case unreachable
    }

    private let lock = NSLock()
    private var embedding: Address
    private var suggesting: Address
    private var listing: Address
    private var reranking: Address = .answering
    private let rerankName: String
    private let suggestions: Bool
    private var offering = false

    init(address: Address, suggestions: Bool, rerank: String = "") {
        rerankName = rerank
        embedding = address
        suggesting = address
        listing = address == .unreachable ? .unreachable : .answering
        self.suggestions = suggestions
    }

    var address: Address {
        get { lock.withLock { embedding } }
        set { lock.withLock { embedding = newValue; suggesting = newValue; listing = newValue == .unreachable ? .unreachable : .answering } }
    }

    var embed: Address {
        get { lock.withLock { embedding } }
        set { lock.withLock { embedding = newValue } }
    }

    var suggest: Address {
        get { lock.withLock { suggesting } }
        set { lock.withLock { suggesting = newValue } }
    }

    var rerankAddress: Address {
        get { lock.withLock { reranking } }
        set { lock.withLock { reranking = newValue } }
    }

    var rerankModelName: String { rerankName }

    var offers: Bool {
        get { lock.withLock { offering } }
        set { lock.withLock { offering = newValue } }
    }

    private func offered(_ now: Date) -> [NativeMemoryProposal] {
        guard offers else { return [] }
        return [NativeMemoryProposal(id: UUID().uuidString, kind: .create, title: "Evening tea", summary: "Drinks tea in the evening",
                                     details: ["Drinks tea in the evening"], group: .profile, category: .preference, bank: "personal",
                                     durability: .durable, expiry: nil, targetIDs: [], sourceConversationID: nil, sourceMessageID: nil,
                                     createdAt: now, status: .pending)]
    }

    func rerank(query: String, documents: [String]) async throws -> [NativeMemoryRerankScore] {
        try answer(rerankAddress)
        return documents.indices.map { NativeMemoryRerankScore(index: $0, score: 0.5) }
    }

    var list: Address {
        get { lock.withLock { listing } }
        set { lock.withLock { listing = newValue } }
    }

    var supportsSemanticRecall: Bool { true }
    var embeddingsModelName: String { "embed-model" }
    var suggestionsConfigured: Bool { suggestions }

    private func answer(_ address: Address) throws {
        switch address {
        case .answering: return
        case .serverError: throw NativeMemoryServiceError.serverError(500)
        case .unreachable: throw NativeMemoryServiceError.unreachable("Could not connect to the server.")
        }
    }

    func embed(_ text: String) async throws -> [Double] {
        try answer(embed)
        return [1, 0]
    }

    func probe() async throws -> [String] {
        try answer(list)
        return ["embed-model"]
    }

    func proposals(
        user: String, assistant: String, sourceConversationID: String?, sourceMessageID: String?,
        existing: @escaping @Sendable () throws -> [NativeMemoryRecord], now: Date
    ) async throws -> [NativeMemoryProposal] {
        guard suggestions else { throw NativeMemoryServiceError.notConfigured }
        try answer(suggest)
        return offered(now)
    }

    func proposal(
        request: String, existing: @escaping @Sendable () throws -> [NativeMemoryRecord], now: Date
    ) async throws -> [NativeMemoryProposal] {
        guard suggestions else { throw NativeMemoryServiceError.notConfigured }
        try answer(suggest)
        return offered(now)
    }
}

@MainActor
enum MemoryStatesFixture {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(description: message) }
    }

    static let unreachableDetail = MemoryScreenCopy.unreachable + " " + MemoryScreenCopy.chatStillWorks

    static func settings() -> NativeMemorySettings {
        var settings = NativeMemorySettings.fresh
        settings.enabled = true
        settings.embeddingsModel = "embed-model"
        settings.generateFromChats = true
        return settings
    }

    static func store(_ service: MemoryStatesService, repository: LocalChatRepository? = nil) throws -> ChatStore {
        let chatConfig = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        return ChatStore(nativeConfig: chatConfig, nativeTransport: SelfTestNativeTransport(), repository: try repository ?? LocalChatRepository(inMemory: true),
                         nativeMemorySettings: settings(), nativeMemoryService: service)
    }

    static func pending() -> NativeMemoryProposal {
        NativeMemoryProposal(id: UUID().uuidString, kind: .create, title: "Morning tea", summary: "Drinks tea in the morning",
                             details: ["Drinks tea in the morning"], group: .profile, category: .preference, bank: "personal",
                             durability: .durable, expiry: nil, targetIDs: [], sourceConversationID: nil, sourceMessageID: nil,
                             createdAt: Date(), status: .pending)
    }

    static func turn(_ store: ChatStore, _ service: MemoryStatesService) async {
        _ = await store.selectApprovedMemory("what do I drink in the morning", settings: settings(), service: service)
        await store.learnFromCompletedTurn(
            user: "I drink tea in the morning", assistant: Message(role: .assistant, text: "Tea in the morning, noted."),
            source: nil, turnKey: UUID().uuidString, conversationExcluded: false)
    }

    static func chatAnswers(_ store: ChatStore, _ label: String) async throws {
        store.newConversation()
        guard let id = store.selectedID else { throw Failure(description: "A chat opens: \(label)") }
        let text = "What is 7 plus 8? \(label)"
        try require(store.sendText(text, conversationID: id), "The message is accepted: \(label)")
        try await NativeSessionFixture.eventually("Chat answers while memory is \(label)") {
            guard let conversation = store.conversations.first(where: { $0.id == id }),
                  let reply = conversation.messages.last, reply.role == .assistant else { return false }
            return reply.state == .complete && !reply.text.isEmpty
        }
    }

    static func run() async throws {
        let blank = MemoryStatesService(address: .answering, suggestions: false)
        let blankStore = try store(blank)
        await turn(blankStore, blank)
        try require(blankStore.memoryServiceState == .setupRequired && blankStore.memoryServiceState.label == "Set up memory suggestions"
                    && MemoryScreenCopy.detail(blankStore.memoryServiceState) == MemoryScreenCopy.setupDetail,
                    "No suggestions model with a working address shows the set-up state: \(blankStore.memoryServiceState)")
        blankStore.reloadNativeMemory()
        _ = await blankStore.probeMemoryEndpoint()
        try require(blankStore.memoryServiceState == .setupRequired, "The set-up state holds after a reload and a check of the address")
        try await chatAnswers(blankStore, "waiting for a suggestions model")
        let picked = MemoryStatesService(address: .answering, suggestions: true)
        blankStore.updateNativeMemory(settings: settings(), service: picked)
        await turn(blankStore, picked)
        try require(blankStore.memoryServiceState == .ready, "Picking a model returns to Ready without a restart: \(blankStore.memoryServiceState)")

        let failing = MemoryStatesService(address: .serverError, suggestions: true)
        let failingStore = try store(failing)
        _ = await failingStore.selectApprovedMemory("what do I drink in the morning", settings: settings(), service: failing)
        try require(failingStore.memoryServiceState == .unreachable(0) && failingStore.memoryServiceState.label == MemoryScreenCopy.unavailable
                    && MemoryScreenCopy.detail(failingStore.memoryServiceState) == unreachableDetail,
                    "A server error shows the unavailable state with no error text: \(failingStore.memoryServiceState) \(MemoryScreenCopy.detail(failingStore.memoryServiceState))")
        _ = await failingStore.probeMemoryEndpoint()
        failingStore.reloadNativeMemory()
        try require(failingStore.memoryServiceState == .unreachable(0),
                    "A working model list doesn't hide a server error: \(failingStore.memoryServiceState)")
        await turn(failingStore, failing)
        try require(failingStore.memoryServiceState == .unreachable(1)
                    && MemoryScreenCopy.detail(failingStore.memoryServiceState) == MemoryScreenCopy.waitingUntilBack(1),
                    "A suggestion that hit a server error waits, the same as when the address can't be reached: \(failingStore.memoryServiceState)")
        try await chatAnswers(failingStore, "getting server errors")
        failing.address = .answering
        await turn(failingStore, failing)
        _ = await failingStore.probeMemoryEndpoint()
        try require(failingStore.memoryServiceState == .ready && failingStore.queuedMemoryTurns.isEmpty,
                    "The server answering again returns to Ready and the waiting suggestion is sent: \(failingStore.memoryServiceState)")

        let down = MemoryStatesService(address: .unreachable, suggestions: true)
        let downStore = try store(down)
        _ = await downStore.selectApprovedMemory("tea", settings: settings(), service: down)
        try require(downStore.memoryServiceState == .unreachable(0) && MemoryScreenCopy.detail(downStore.memoryServiceState) == unreachableDetail,
                    "An unreachable address shows the unavailable state: \(downStore.memoryServiceState)")
        try await chatAnswers(downStore, "unreachable")
        down.address = .answering
        _ = await downStore.probeMemoryEndpoint()
        try require(downStore.memoryServiceState == .ready, "An address that comes back returns to Ready: \(downStore.memoryServiceState)")

        let both = MemoryStatesService(address: .serverError, suggestions: false)
        let bothStore = try store(both)
        await turn(bothStore, both)
        try require(bothStore.memoryServiceState == .unreachable(0), "With both wrong, the address problem shows first: \(bothStore.memoryServiceState)")
        try await chatAnswers(bothStore, "wrong in both ways")
        both.address = .answering
        await turn(bothStore, both)
        try require(bothStore.memoryServiceState == .setupRequired, "Once the address answers, the set-up state shows: \(bothStore.memoryServiceState)")

        let listFails = MemoryStatesService(address: .answering, suggestions: false)
        let listStore = try store(listFails)
        listStore.reloadNativeMemory()
        try require(listStore.memoryServiceState == .setupRequired, "The blank-model case starts at set-up")
        listFails.list = .serverError
        _ = await listStore.probeMemoryEndpoint()
        listStore.reloadNativeMemory()
        try require(listStore.memoryServiceState == .unreachable(0),
                    "A failed address check shows the address problem over set-up, and a reload keeps it: \(listStore.memoryServiceState)")
        listFails.list = .answering
        _ = await listStore.probeMemoryEndpoint()
        try require(listStore.memoryServiceState == .setupRequired, "A working address check returns to set-up: \(listStore.memoryServiceState)")

        let split = MemoryStatesService(address: .answering, suggestions: true)
        split.suggest = .serverError
        let splitStore = try store(split)
        await turn(splitStore, split)
        try require(splitStore.memoryServiceState == .unreachable(1), "Suggestions failing shows the address problem: \(splitStore.memoryServiceState)")
        _ = await splitStore.selectApprovedMemory("tea", settings: settings(), service: split)
        try require(splitStore.memoryServiceState == .unreachable(1),
                    "Working recall doesn't hide suggestions that still fail: \(splitStore.memoryServiceState)")
        split.suggest = .answering
        split.embed = .serverError
        _ = await splitStore.probeMemoryEndpoint()
        try require(splitStore.queuedMemoryTurns.isEmpty, "The waiting suggestion is sent once suggestions answer")
        _ = await splitStore.selectApprovedMemory("tea", settings: settings(), service: split)
        await splitStore.learnFromCompletedTurn(
            user: "I drink tea in the evening", assistant: Message(role: .assistant, text: "Noted."),
            source: nil, turnKey: UUID().uuidString, conversationExcluded: false)
        try require(splitStore.memoryServiceState == .unreachable(0),
                    "Working suggestions don't hide recall that still fails: \(splitStore.memoryServiceState)")
        var toggled = settings()
        toggled.generateFromChats = false
        splitStore.updateNativeMemory(settings: toggled, service: split)
        try require(splitStore.memoryServiceState == .unreachable(0),
                    "Changing an unrelated memory setting doesn't clear a known server error: \(splitStore.memoryServiceState)")
        split.embed = .answering
        _ = await splitStore.selectApprovedMemory("tea", settings: toggled, service: split)
        try require(splitStore.memoryServiceState == .ready, "Recall answering again returns to Ready: \(splitStore.memoryServiceState)")

        let manual = MemoryStatesService(address: .answering, suggestions: true)
        manual.suggest = .serverError
        let manualStore = try store(manual)
        manualStore.requestMemoryChange("Remember that I drink tea in the morning")
        try await NativeSessionFixture.eventually("A manual request hits the server error") { manualStore.memoryServiceState == .unreachable(0) }
        manual.suggest = .answering
        manualStore.requestMemoryChange("Remember that I drink tea in the morning")
        try await NativeSessionFixture.eventually("A manual request that works returns to Ready") { manualStore.memoryServiceState == .ready }

        let downBlank = MemoryStatesService(address: .unreachable, suggestions: false)
        let downBlankStore = try store(downBlank)
        await turn(downBlankStore, downBlank)
        try require(downBlankStore.memoryServiceState == .unreachable(0),
                    "An unreachable address shows first even when suggestions aren't set up: \(downBlankStore.memoryServiceState)")
        downBlank.address = .answering
        _ = await downBlankStore.probeMemoryEndpoint()
        try require(downBlankStore.memoryServiceState == .setupRequired,
                    "Once the address answers, set-up shows: \(downBlankStore.memoryServiceState)")

        let scanning = MemoryStatesService(address: .answering, suggestions: true)
        scanning.suggest = .serverError
        let scanStore = try store(scanning)
        var scanSettings = settings()
        scanSettings.searchPastChats = true
        scanStore.updateNativeMemory(settings: scanSettings, service: scanning)
        scanStore.conversations.append(Conversation(id: UUID().uuidString, title: "Tea", messages: [
            Message(role: .user, text: "I drink green tea every morning before work"),
            Message(role: .assistant, text: "Green tea before work, noted."),
        ], updatedAt: Date()))
        scanStore.searchPastChatsForMemory()
        try await NativeSessionFixture.eventually("A past-chat scan hits the server error") { scanStore.memoryServiceState == .unreachable(0) }
        scanning.suggest = .answering
        scanStore.searchPastChatsForMemory()
        try await NativeSessionFixture.eventually("A past-chat scan that works returns to Ready") { scanStore.memoryServiceState == .ready }

        let rerankRepository = try LocalChatRepository(inMemory: true)
        try rerankRepository.saveMemory(NativeMemoryRecord(id: UUID().uuidString, title: "Morning tea", summary: "Drinks tea in the morning",
                                                           details: ["Drinks tea in the morning"], group: .profile, category: .preference,
                                                           bank: "personal", durability: .durable, expiry: nil, status: .approved, embedding: nil,
                                                           sourceConversationID: nil, sourceMessageID: nil, createdAt: Date(), updatedAt: Date()),
                                        decision: .accepted, note: "Approved memory proposal")
        let reranking = MemoryStatesService(address: .answering, suggestions: true, rerank: "rerank-model")
        reranking.rerankAddress = .serverError
        let rerankStore = try store(reranking, repository: rerankRepository)
        rerankStore.reloadNativeMemory()
        _ = await rerankStore.selectApprovedMemory("what tea do I drink in the morning", settings: settings(), service: reranking)
        try require(rerankStore.memoryServiceState == .unreachable(0), "A server error from reranking shows the address problem: \(rerankStore.memoryServiceState)")
        reranking.rerankAddress = .unreachable
        _ = await rerankStore.selectApprovedMemory("what tea do I drink in the morning", settings: settings(), service: reranking)
        _ = await rerankStore.probeMemoryEndpoint()
        try require(rerankStore.memoryServiceState == .unreachable(0),
                    "A later connection failure and a working address check don't clear a server error still unresolved: \(rerankStore.memoryServiceState)")
        reranking.rerankAddress = .answering
        _ = await rerankStore.selectApprovedMemory("what tea do I drink in the morning", settings: settings(), service: reranking)
        try require(rerankStore.memoryServiceState == .ready, "Reranking answering again returns to Ready: \(rerankStore.memoryServiceState)")

        let wire = URLSessionConfiguration.ephemeral
        wire.protocolClasses = [MemoryEndpointWire.self]
        func real(rerank: String) -> NativeMemoryService {
            NativeMemoryService(configuration: NativeMemoryServiceConfiguration(
                baseURL: URL(string: "https://memory.example/v1")!, apiKey: nil, embeddingsModel: "embed-model",
                extractionModel: "extract-model", rerankModel: rerank), session: OutboundGuard.session(configuration: wire))
        }
        let chatConfig = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        let realStore = ChatStore(nativeConfig: chatConfig, nativeTransport: SelfTestNativeTransport(), repository: try LocalChatRepository(inMemory: true),
                                  nativeMemorySettings: settings(), nativeMemoryService: real(rerank: "rerank-model"))
        realStore.memoryAddressFailed(.serverError(500), .rerank)
        realStore.updateNativeMemory(settings: settings(), service: real(rerank: "rerank-model"))
        try require(realStore.memoryServiceState == .unreachable(0), "Saving the same memory settings keeps the rerank failure: \(realStore.memoryServiceState)")
        realStore.updateNativeMemory(settings: settings(), service: real(rerank: ""))
        try require(realStore.memoryServiceState == .ready, "Removing the failing rerank model clears its failure: \(realStore.memoryServiceState)")

        let checkRepository = try LocalChatRepository(inMemory: true)
        try checkRepository.saveMemory(NativeMemoryRecord(id: UUID().uuidString, title: "Morning tea", summary: "Drinks tea in the morning",
                                                          details: ["Drinks tea in the morning"], group: .profile, category: .preference,
                                                          bank: "personal", durability: .durable, expiry: nil, status: .approved, embedding: [1, 0],
                                                          sourceConversationID: nil, sourceMessageID: nil, createdAt: Date(), updatedAt: Date()),
                                       decision: .accepted, note: "Approved memory proposal")
        let checking = MemoryStatesService(address: .answering, suggestions: true)
        checking.offers = true
        checking.embed = .serverError
        let checkStore = try store(checking, repository: checkRepository)
        checkStore.requestMemoryChange("Remember that I drink tea in the evening")
        try await NativeSessionFixture.eventually("A new suggestion whose check hits a server error shows the address problem") {
            checkStore.memoryServiceState == .unreachable(0)
        }
        checking.embed = .answering
        checkStore.requestMemoryChange("Remember that I drink tea in the evening")
        try await NativeSessionFixture.eventually("A new suggestion whose check works shows it waiting for review") {
            if case .pendingReview = checkStore.memoryServiceState { return true }
            return false
        }

        let waitingRepository = try LocalChatRepository(inMemory: true)
        try waitingRepository.saveProposal(pending())
        let waiting = MemoryStatesService(address: .answering, suggestions: false)
        let waitingStore = try store(waiting, repository: waitingRepository)
        waitingStore.reloadNativeMemory()
        try require(!waitingStore.memoryProposals.isEmpty && waitingStore.memoryServiceState == .setupRequired,
                    "A blank model shows set-up even with a suggestion waiting for review: \(waitingStore.memoryServiceState)")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MemoryEndpointWire.self]
        let wired = NativeMemoryService(configuration: NativeMemoryServiceConfiguration(
            baseURL: URL(string: "https://memory.example/v1")!, apiKey: nil, embeddingsModel: "embed-model", extractionModel: ""),
            session: OutboundGuard.session(configuration: configuration))
        try require(!wired.suggestionsConfigured, "A blank suggestions model is reported as not configured")
        MemoryEndpointWire.state.reset()
        MemoryEndpointWire.state.embeddingsStatus = 500
        defer { MemoryEndpointWire.state.reset() }
        do {
            _ = try await wired.embed("tea")
            throw Failure(description: "A server error was accepted")
        } catch let error as NativeMemoryServiceError {
            try require(error == .serverError(500) && error.isUnreachable && error.localizedDescription == MemoryScreenCopy.unreachable,
                        "A 5xx from the address is a server error that reads as unreachable, with no server text: \(error)")
        }
        print("  memory states OK (set up suggestions, server error, unreachable, both, recovery from each, chat answers in each, failed address check, one operation failing, manual requests, waiting suggestions, unrelated setting changes, unreachable with no model, past-chat scan, reranking, sticky server errors, removing a failing model, checking a new suggestion, server errors from the address)")
    }
}

extension SelfTest {
    @MainActor
    static func runMemoryStates() async throws {
        try await MemoryStatesFixture.run()
    }
}
