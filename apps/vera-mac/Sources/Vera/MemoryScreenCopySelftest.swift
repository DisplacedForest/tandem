import Foundation

final class MemoryHeldProbeService: NativeMemoryServing, @unchecked Sendable {
    let gate = NativeSessionGate()
    private let lock = NSLock()
    private var calls = 0

    func probe() async throws -> [String] {
        let call = lock.withLock { calls += 1; return calls }
        guard call == 1 else { return ["extract-small"] }
        await gate.wait()
        throw NativeMemoryServiceError.unreachable(MemoryScreenCopySelftest.systemError)
    }

    func probe(skippingHold: Bool) async throws -> [String] {
        lock.withLock { calls += 1 }
        return ["extract-small"]
    }

    func embed(_ text: String) async throws -> [Double] { [1, 0] }

    func proposals(
        user: String, assistant: String, sourceConversationID: String?, sourceMessageID: String?,
        existing: @escaping @Sendable () throws -> [NativeMemoryRecord], now: Date
    ) async throws -> [NativeMemoryProposal] { [] }

    func proposal(
        request: String, existing: @escaping @Sendable () throws -> [NativeMemoryRecord], now: Date
    ) async throws -> [NativeMemoryProposal] { [] }
}

@MainActor
enum MemoryScreenCopySelftest {
    static let banned = ["proposal", "eligible", "episodic", "endpoint", "recall", "suppress", "\u{2014}"]
    nonisolated static let systemError = "Could not connect to the server."

    static func offending(_ text: String) -> String? {
        let lowered = text.lowercased()
        if let word = banned.first(where: { lowered.contains($0) }) { return word }
        if lowered.range(of: #"\bturns?\b"#, options: .regularExpression) != nil { return "turn" }
        let retired = ChatStore.logSubsystem
        if text.range(of: #"\b"# + retired + #"\b"#, options: .regularExpression) != nil { return retired }
        return nil
    }

    static func run() async throws {
        let require = NativeTaskFixture.require
        let states: [NativeMemoryServiceState] = [.off, .setupRequired, .ready, .indexing, .pendingReview(1), .pendingReview(3), .maintenanceNeeded,
                                                  .unreachable(0), .unreachable(1), .unreachable(3), .retrievalUnavailable("Saved memory could not be searched on this Mac."),
                                                  .failed(MemoryScreenCopy.couldntApprove), .failed(MemoryScreenCopy.couldntDismiss),
                                                  .notice(MemoryScreenCopy.scanIsOff)]
        try require(MemoryScreenCopy.searchPastChatsDetail == "Looks back over your recent chats and suggests what to remember."
                        && MemoryScreenCopy.chatSuggestionsDetail == "Suggests memories as you chat. Nothing is remembered until you approve it."
                        && MemoryScreenCopy.composerHelper == "Say what to remember, fix or forget. It shows up below as a suggestion for you to approve.",
                    "The three helper lines say exactly what was agreed")
        let groom = [NativeMemoryGroomOutcome(removedIDs: [], invalidatedProposalCount: 0, dryRun: false, error: "disk full", finishedAt: Date()),
                     NativeMemoryGroomOutcome(removedIDs: ["a"], invalidatedProposalCount: 0, dryRun: true, error: nil, finishedAt: Date()),
                     NativeMemoryGroomOutcome(removedIDs: ["a", "b"], invalidatedProposalCount: 0, dryRun: true, error: nil, finishedAt: Date()),
                     NativeMemoryGroomOutcome(removedIDs: [], invalidatedProposalCount: 1, dryRun: false, error: nil, finishedAt: Date()),
                     NativeMemoryGroomOutcome(removedIDs: [], invalidatedProposalCount: 2, dryRun: false, error: nil, finishedAt: Date()),
                     NativeMemoryGroomOutcome(removedIDs: ["a"], invalidatedProposalCount: 0, dryRun: false, error: nil, finishedAt: Date())]
        try require(groom.map(\.label) == [MemoryScreenCopy.groomFailed, "1 expired memory would be removed", "2 expired memories would be removed",
                                           "Dismissed 1 suggestion whose memory is gone", "Dismissed 2 suggestions whose memory is gone", "Removed 1 expired memory"],
                    "The housekeeping line reads plainly and leaves the error out: \(groom.map(\.label))")
        let now = Date()
        var records: [NativeMemoryRecord] = []
        for index in 0..<3 {
            let ends = index == 0
            let expiry: Date? = ends ? now.addingTimeInterval(-86_400) : nil
            let durability: NativeMemoryDurability = ends ? .episodic : .durable
            let updated = now.addingTimeInterval(Double(index))
            records.append(NativeMemoryRecord(id: "m\(index)", title: index == 2 ? "Tea" : "Coffee", summary: "Drinks coffee",
                                              details: ["Drinks coffee black"], group: .profile, category: .preference, bank: "personal",
                                              durability: durability, expiry: expiry, status: .approved, embedding: nil,
                                              sourceConversationID: nil, sourceMessageID: nil, createdAt: now, updatedAt: updated))
        }
        let housekeeping = NativeMemoryMaintenance.proposals(records: records, existing: [], now: now, capacity: 2)
        let full = housekeeping.first { $0.kind == .cleanup }
        try require(full?.title == MemoryScreenCopy.fullTitle && full?.summary == MemoryScreenCopy.fullSummary,
                    "A full library suggests a removal in plain words: \(housekeeping.map(\.summary))")
        var shown: [String] = MemoryScreenCopy.fixed
        for proposal in housekeeping { shown += [proposal.title, proposal.summary] + proposal.details }
        shown += [MemoryScreenCopy.relatedSummary, MemoryScreenCopy.fullTitle, MemoryScreenCopy.fullSummary]
        shown += states.map(\.label)
        shown += states.map(MemoryScreenCopy.detail)
        shown += MemoryScreenCopy.filterStatuses.map(MemoryScreenCopy.statusName)
        shown += groom.map(\.label)
        shown += [MemoryScreenCopy.couldntApprove, MemoryScreenCopy.couldntDismiss, NativeMemoryServiceError.unreachable(systemError).localizedDescription]
        for text in shown {
            if let word = offending(text) { throw NativeTaskFixture.Failure.assertion("The Memory screen shows \"\(word)\" in: \(text)") }
        }
        try require(MemoryScreenCopy.filterStatuses.map(MemoryScreenCopy.statusName) == ["Approved", "Stopped"],
                    "The status filter says Approved and Stopped")
        try require(Set(MemoryScreenCopy.fixed).count == MemoryScreenCopy.fixed.count && MemoryScreenCopy.fixed.allSatisfy { !$0.isEmpty },
                    "No Memory screen label is blank or repeated")
        for (old, new) in SavedWording.memoryLines {
            try require(SavedWording.memory(old) == new && SavedWording.current(old) == old && offending(new) == nil,
                        "A saved housekeeping line reads with the current words only through the memory map: \(old)")
        }
        try require(SavedWording.memory("Review memory capacity") == MemoryScreenCopy.fullTitle
                        && SavedWording.memory("The local library reached its documented capacity.") == MemoryScreenCopy.fullSummary
                        && SavedWording.memory("These memories appear to describe the same durable context.") == MemoryScreenCopy.relatedSummary
                        && SavedWording.memory("Drinks coffee black") == "Drinks coffee black",
                    "Old housekeeping lines map to the new ones and other saved text is left alone")
        try savedSuggestions()
        try failures()
        try await reachPaths()
        print("  memory screen copy OK (fixed text, states, filters, housekeeping, saved lines, unreachable, other failures)")
    }

    private static func reachPaths() async throws {
        let require = NativeTaskFixture.require
        let unreachable = MemoryScreenCopy.unreachable + " " + MemoryScreenCopy.chatStillWorks
        let previous = RealMemoryShotWire.mode
        RealMemoryShotWire.mode = .unreachable
        defer { RealMemoryShotWire.mode = previous }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RealMemoryShotWire.self]
        let service = NativeMemoryService(configuration: NativeMemoryServiceConfiguration(
            baseURL: URL(string: "http://memory.example/v1")!, apiKey: nil, embeddingsModel: "embed-small", extractionModel: "extract-small"),
            session: OutboundGuard.session(configuration: configuration))
        var settings = NativeMemorySettings.fresh
        settings.enabled = true
        settings.embeddingsModel = "embed-small"
        settings.extractionModel = "extract-small"
        settings.generateFromChats = true
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: try LocalChatRepository(inMemory: true),
                              nativeMemorySettings: settings, nativeMemoryService: service)
        store.reloadNativeMemory()
        try require(store.memoryServiceState == .ready, "The fixture starts ready: \(store.memoryServiceState)")
        _ = await store.probeMemoryEndpoint()
        let probed = MemoryScreenCopy.detail(store.memoryServiceState)
        try require(store.memoryServiceState == .unreachable(0) && probed == unreachable && !probed.contains(systemError)
                        && store.memoryServiceState.label == MemoryScreenCopy.unavailable,
                    "A failed check shows the fixed line, not the system error: \(probed)")
        try require(store.memoryEndpointStatus.label.contains(systemError), "Settings keeps the system detail: \(store.memoryEndpointStatus.label)")
        store.reloadNativeMemory()
        _ = await store.selectApprovedMemory("what do I drink", settings: settings, service: service)
        let answered = MemoryScreenCopy.detail(store.memoryServiceState)
        try require(answered == unreachable && !answered.contains(systemError), "The answer-time lookup shows the fixed line: \(answered)")
        await store.learnFromCompletedTurn(user: "I prefer tea over coffee in the mornings", assistant: Message(role: .assistant, text: "Tea in the mornings, noted."),
                                           source: nil, turnKey: "copy|1", conversationExcluded: false)
        let queued = MemoryScreenCopy.detail(store.memoryServiceState)
        try require(store.memoryServiceState == .unreachable(1) && queued == "Memory can't be reached right now. 1 suggestion is waiting until it's back."
                        && !queued.contains(systemError),
                    "A queued suggestion says it waits, without the system error: \(queued)")
        store.requestMemoryChange("Remember the garage wifi password: maple-otter-42")
        let skipped = MemoryScreenCopy.detail(store.memoryServiceState)
        try require(!skipped.hasSuffix(MemoryScreenCopy.chatStillWorks) && skipped == MemoryScreenCopy.skippedSecret,
                    "A skipped secret is not dressed up as a reach failure: \(skipped)")
        store.scanPastChatsIfAllowed()
        try require(store.memoryServiceState == .notice(MemoryScreenCopy.scanIsOff)
                        && store.memoryServiceState.label == "Search past chats is off. Switch it on in Settings to look back."
                        && offending(store.memoryServiceState.label) == nil,
                    "Searching past chats while the setting is off says so plainly: \(store.memoryServiceState.label)")
        try await staleProbe()
        try await replacedService()
    }

    private static func savedSuggestions() throws {
        let require = NativeTaskFixture.require
        func suggestion(_ kind: NativeMemoryProposalKind, title: String, summary: String, details: [String]) -> NativeMemoryProposal {
            NativeMemoryProposal(id: UUID().uuidString, kind: kind, title: title, summary: summary, details: details, group: .profile,
                                 category: .preference, bank: "personal", durability: .durable, expiry: nil, targetIDs: [],
                                 sourceConversationID: nil, sourceMessageID: nil, createdAt: Date(), status: .pending)
        }
        guard let runLine = SavedWording.earlier.first?.0 else { throw NativeTaskFixture.Failure.assertion("No saved run line to try") }
        let typed = suggestion(.create, title: "Review memory capacity", summary: "The local library reached its documented capacity.",
                               details: [runLine, "The local library reached its documented capacity."])
        try require(MemoryScreenCopy.shownTitle(typed) == "Review memory capacity"
                        && MemoryScreenCopy.shownSummary(typed) == "The local library reached its documented capacity."
                        && MemoryProposalReviewView.initialDetails(typed) == runLine + "\nThe local library reached its documented capacity.",
                    "A person's or the model's own suggestion text is shown and edited exactly as saved")
        let old = suggestion(.cleanup, title: "Review memory capacity", summary: "The local library reached its documented capacity.",
                             details: ["Remove \"Coffee\" to make room. Nothing changes until you approve."])
        try require(MemoryScreenCopy.shownTitle(old) == MemoryScreenCopy.fullTitle && MemoryScreenCopy.shownSummary(old) == MemoryScreenCopy.fullSummary
                        && MemoryProposalReviewView.initialDetails(old) == old.details[0],
                    "A housekeeping suggestion saved with the old words reads with the new ones, details untouched")
        let related = suggestion(.consolidate, title: "Review related memories", summary: "These memories appear to describe the same durable context.",
                                 details: [runLine])
        try require(MemoryScreenCopy.shownSummary(related) == MemoryScreenCopy.relatedSummary && MemoryProposalReviewView.initialDetails(related) == runLine,
                    "An old related-memories summary reads with the new words")
    }

    private static func failures() throws {
        let require = NativeTaskFixture.require
        let typed: [(NativeMemoryServiceError, String)] = [(.notConfigured, MemoryScreenCopy.modelNotSet), (.authentication, MemoryScreenCopy.keyRejected),
                                                          (.malformed, MemoryScreenCopy.unreadableReply), (.timeout, MemoryScreenCopy.tooSlow),
                                                          (.sensitiveData, MemoryScreenCopy.skippedSecret)]
        for (error, expected) in typed {
            try require(MemoryScreenCopy.problem(error) == expected && offending(expected) == nil, "A known memory failure reads plainly: \(expected)")
        }
        let http = NativeMemoryServiceError.unavailable(#"The memory model returned HTTP 503: {"error":"endpoint unavailable"}"#)
        let raw = NSError(domain: "SQLite", code: 11, userInfo: [NSLocalizedDescriptionKey: "database disk image is malformed"])
        try require(MemoryScreenCopy.problem(http) == MemoryScreenCopy.couldntDoThat && MemoryScreenCopy.problem(raw) == MemoryScreenCopy.couldntDoThat
                        && MemoryScreenCopy.problem(raw, lead: MemoryScreenCopy.couldntSave) == MemoryScreenCopy.couldntSave
                        && MemoryScreenCopy.problem(NativeMemoryEvidenceError.changed, lead: MemoryScreenCopy.couldntSave)
                            == MemoryScreenCopy.couldntSave + " This memory changed. Open it again before saving.",
                    "Raw and HTTP errors never reach the screen; known reasons do")
        for error in [NativeDomainError.invalid, .conflict, .sourceUnavailable, .changed, .awaiting] {
            let shown = MemoryScreenCopy.problem(error)
            if let word = offending(shown) { throw NativeTaskFixture.Failure.assertion("A record failure shows \"\(word)\": \(shown)") }
        }
    }

    private static func staleProbe() async throws {
        let require = NativeTaskFixture.require
        let service = MemoryHeldProbeService()
        var settings = NativeMemorySettings.fresh
        settings.enabled = true
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: try LocalChatRepository(inMemory: true),
                              nativeMemorySettings: settings, nativeMemoryService: service)
        store.reloadNativeMemory()
        let first = Task { await store.probeMemoryEndpoint() }
        for _ in 0..<200 where await service.gate.waiting == 0 { try await Task.sleep(for: .milliseconds(5)) }
        try require(await service.gate.waiting == 1, "The first check is held")
        let second = await store.probeMemoryEndpoint()
        await service.gate.release()
        _ = await first.value
        try require(second == .connected(models: 1) && store.memoryEndpointStatus == .connected(models: 1) && store.memoryServiceState == .ready,
                    "A check that fails after a newer one succeeded changes nothing: \(store.memoryEndpointStatus) \(store.memoryServiceState)")
    }

    private static func replacedService() async throws {
        let require = NativeTaskFixture.require
        let service = MemoryHeldProbeService()
        var settings = NativeMemorySettings.fresh
        settings.enabled = true
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: try LocalChatRepository(inMemory: true),
                              nativeMemorySettings: settings, nativeMemoryService: service)
        store.reloadNativeMemory()
        let held = Task { await store.probeMemoryEndpoint() }
        for _ in 0..<200 where await service.gate.waiting == 0 { try await Task.sleep(for: .milliseconds(5)) }
        try require(await service.gate.waiting == 1, "The check against the old service is held")
        store.updateNativeMemory(settings: settings, service: nil)
        await service.gate.release()
        _ = await held.value
        try require(store.memoryEndpointStatus == .notConfigured && store.memoryServiceState == .ready,
                    "A check against a service that was removed changes nothing: \(store.memoryEndpointStatus) \(store.memoryServiceState)")
        let swapped = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: try LocalChatRepository(inMemory: true),
                                nativeMemorySettings: settings, nativeMemoryService: MemoryHeldProbeService())
        swapped.reloadNativeMemory()
        let old = swapped.nativeMemoryService as? MemoryHeldProbeService
        let waitingProbe = Task { await swapped.probeMemoryEndpoint() }
        for _ in 0..<200 where await old?.gate.waiting == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let next = MemoryHeldProbeService()
        _ = try? await next.probe(skippingHold: true)
        swapped.updateNativeMemory(settings: settings, service: next)
        await old?.gate.release()
        _ = await waitingProbe.value
        for _ in 0..<200 where swapped.memoryEndpointStatus == .checking { try await Task.sleep(for: .milliseconds(5)) }
        try require(swapped.memoryEndpointStatus == .connected(models: 1) && swapped.memoryServiceState == .ready,
                    "A service swapped in during a check is checked itself: \(swapped.memoryEndpointStatus) \(swapped.memoryServiceState)")
        let rejected = store.memoryFailureState(NativeMemoryServiceError.authentication, .suggest)
        let refused = store.memoryFailureState(NativeMemoryServiceError.unavailable("The memory model returned HTTP 422: sample"), .suggest)
        try require(rejected == .retrievalUnavailable(MemoryScreenCopy.keyRejected) && refused == .retrievalUnavailable(MemoryScreenCopy.couldntDoThat)
                        && MemoryScreenCopy.detail(rejected) == MemoryScreenCopy.keyRejected && !MemoryScreenCopy.detail(refused).contains(MemoryScreenCopy.chatStillWorks),
                    "A rejected key or a refused request is not shown as memory being out of reach")
    }
}
