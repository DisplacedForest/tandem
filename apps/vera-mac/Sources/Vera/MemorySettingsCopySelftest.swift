import Foundation

enum MemorySettingsCopySelftest {
    static let banned = ["native chat", "proposal", "bounded", "semantic", "rerank calls", "token", "suppressed", "pending", "\u{2014}"]

    static func run() throws {
        let limits = [NativeMemoryRetrievalLimits.lexicalCandidates, NativeMemoryRetrievalLimits.semanticCandidates,
                      NativeMemoryRetrievalLimits.rerankCount, NativeMemoryRetrievalLimits.itemLimit, NativeMemoryRetrievalLimits.tokenBudget]
        let statuses = [NativeMemoryEndpointStatus.notConfigured.label, NativeMemoryEndpointStatus.checking.label,
                        NativeMemoryEndpointStatus.connected(models: 1).label, NativeMemoryEndpointStatus.connected(models: 3).label,
                        NativeMemoryServiceState.off.label, NativeMemoryServiceState.setupRequired.label,
                        NativeMemoryServiceState.ready.label, NativeMemoryServiceState.indexing.label,
                        NativeMemoryServiceState.pendingReview(1).label, NativeMemoryServiceState.pendingReview(3).label,
                        NativeMemoryServiceState.maintenanceNeeded.label, NativeMemoryServiceState.retrievalUnavailable("x").label, NativeMemoryServiceState.unreachable(0).label,
                        NativeMemoryServiceState.failed("x").label, NativeMemoryIndexingProgress(completed: 1, total: 2).label,
                        NativeMemoryVectorStatus(model: "", ready: 0, total: 0).label, NativeMemoryVectorStatus(model: "m", ready: 0, total: 0).label,
                        NativeMemoryVectorStatus(model: "m", ready: 1, total: 1).label, NativeMemoryVectorStatus(model: "m", ready: 3, total: 3).label,
                        NativeMemoryVectorStatus(model: "m", ready: 1, total: 3).label, DiscoveredModelPicker.none]
        let credentials = [NativeCredentialError.read, .format, .write, .removal, .migrationConflict].compactMap(\.errorDescription)
        let clientErrors: [NativeChatClient.ClientError] = [.invalidResponse, .http(401, "sample"), .http(500, "sample"), .http(500, ""), .malformedEvent,
                                                            .noUsableModels, .server("sample"), .interrupted]
        let serviceErrors: [NativeMemoryServiceError] = [.notConfigured, .authentication, .malformed, .timeout, .unavailable("sample"), .unreachable("sample"), .sensitiveData]
        let failures = clientErrors.compactMap(\.errorDescription) + serviceErrors.compactMap(\.errorDescription)
            + [NativeMemoryEndpointStatus.unreachable("sample").label,
               NativeMemoryEndpointStatus.unreachable(NativeMemoryServiceError.settingsDetail(NativeMemoryServiceError.unreachable("sample"))).label]
        let options = NativeMemorySensitiveHandling.allCases.flatMap { [$0.title, $0.caption] } + credentials + failures
        let shown = MemorySettingsCopy.fixed + options + statuses
        for text in shown {
            let lowered = text.lowercased()
            if let word = banned.first(where: { lowered.contains($0) }) {
                throw NativeTaskFixture.Failure.assertion("The Memory tab shows \"\(word)\" in: \(text)")
            }
        }
        for text in MemorySettingsCopy.fixed + options {
            let digits = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            if let number = digits.first(where: { limits.contains($0) }) {
                throw NativeTaskFixture.Failure.assertion("The Memory tab shows the recall number \(number) in: \(text)")
            }
        }
        try NativeTaskFixture.require(MemorySettingsCopy.save == "Save" && Set(MemorySettingsCopy.fixed).count == MemorySettingsCopy.fixed.count
                                      && MemorySettingsCopy.fixed.allSatisfy { !$0.isEmpty },
                                      "The Memory tab's button says Save and no label is blank or repeated")
        print("MEMORY SETTINGS COPY SELFTEST OK")
    }
}
