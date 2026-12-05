import Foundation

final class MemoryStatesService: NativeMemoryServing, @unchecked Sendable {
    enum Address: Sendable {
        case answering
        case serverError
        case unreachable
    }

    private let lock = NSLock()
    private var currentAddress: Address
    private let suggestions: Bool

    init(address: Address, suggestions: Bool) {
        currentAddress = address
        self.suggestions = suggestions
    }

    var address: Address {
        get { lock.withLock { currentAddress } }
        set { lock.withLock { currentAddress = newValue } }
    }

    var supportsSemanticRecall: Bool { true }
    var embeddingsModelName: String { "embed-model" }
    var suggestionsConfigured: Bool { suggestions }

    private func answer() throws {
        switch address {
        case .answering: return
        case .serverError: throw NativeMemoryServiceError.serverError(500)
        case .unreachable: throw NativeMemoryServiceError.unreachable("Could not connect to the server.")
        }
    }

    func embed(_ text: String) async throws -> [Double] {
        try answer()
        return [1, 0]
    }

    func probe() async throws -> [String] {
        if address == .unreachable { try answer() }
        return ["embed-model"]
    }

    func proposals(
        user: String, assistant: String, sourceConversationID: String?, sourceMessageID: String?,
        existing: @escaping @Sendable () throws -> [NativeMemoryRecord], now: Date
    ) async throws -> [NativeMemoryProposal] {
        guard suggestions else { throw NativeMemoryServiceError.notConfigured }
        try answer()
        return []
    }

    func proposal(
        request: String, existing: @escaping @Sendable () throws -> [NativeMemoryRecord], now: Date
    ) async throws -> [NativeMemoryProposal] {
        guard suggestions else { throw NativeMemoryServiceError.notConfigured }
        try answer()
        return []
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

    static func store(_ service: MemoryStatesService) throws -> ChatStore {
        let chatConfig = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        return ChatStore(nativeConfig: chatConfig, nativeTransport: SelfTestNativeTransport(), repository: try LocalChatRepository(inMemory: true),
                         nativeMemorySettings: settings(), nativeMemoryService: service)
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
        print("  memory states OK (set up suggestions, server error, unreachable, both, recovery from each, chat answers in each, server errors from the address)")
    }
}

extension SelfTest {
    @MainActor
    static func runMemoryStates() async throws {
        try await MemoryStatesFixture.run()
    }
}
