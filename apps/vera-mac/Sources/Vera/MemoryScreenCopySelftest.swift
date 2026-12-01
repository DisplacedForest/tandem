import Foundation

@MainActor
enum MemoryScreenCopySelftest {
    static let banned = ["proposal", "eligible", "episodic", "endpoint", "recall", "suppress", "\u{2014}"]
    static let systemError = "Could not connect to the server."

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
                                                  .failed(MemoryScreenCopy.couldntApprove), .failed(MemoryScreenCopy.couldntDismiss)]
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
            try require(SavedWording.current(old) == new && offending(new) == nil, "A saved housekeeping line reads with the current words: \(old)")
        }
        try require(SavedWording.current("Review memory capacity") == MemoryScreenCopy.fullTitle
                        && SavedWording.current("The local library reached its documented capacity.") == MemoryScreenCopy.fullSummary
                        && SavedWording.current("These memories appear to describe the same durable context.") == MemoryScreenCopy.relatedSummary
                        && SavedWording.current("Drinks coffee black") == "Drinks coffee black",
                    "Old housekeeping lines map to the new ones and other saved text is left alone")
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
        try require(!skipped.hasSuffix(MemoryScreenCopy.chatStillWorks) && skipped.contains("credential or secret"),
                    "A skipped secret is not dressed up as a reach failure: \(skipped)")
    }
}
