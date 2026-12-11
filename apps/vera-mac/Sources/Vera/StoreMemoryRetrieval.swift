import Foundation

struct NativeMemoryRetrievalResult: Sendable {
    var selected: [NativeMemoryRanked]
    var trace: NativeMemoryRetrievalTrace?
}

enum NativeMemoryDeadline {
    static func run<T: Sendable>(milliseconds: Int, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        guard milliseconds > 0 else { throw NativeMemoryServiceError.timeout }
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: .milliseconds(milliseconds))
                throw NativeMemoryServiceError.timeout
            }
            guard let first = try await group.next() else { throw NativeMemoryServiceError.timeout }
            group.cancelAll()
            return first
        }
    }
}

extension ChatStore {
    func memoryVectorModel(_ service: (any NativeMemoryServing)?, settings: NativeMemorySettings) -> String {
        let configured = settings.embeddingsModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let service else { return "" }
        let name = service.embeddingsModelName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        return configured.isEmpty ? (service.supportsSemanticRecall ? "default" : "") : configured
    }

    func refreshMemoryVectorStatus() {
        guard nativeMemorySettings.enabled, let local = repository as? LocalChatRepository else {
            memoryVectorStatus = nil
            return
        }
        let model = memoryVectorModel(nativeMemoryService, settings: nativeMemorySettings)
        memoryVectorStatus = try? local.memoryVectorStatus(model: model, now: nativeMemoryNow(), sensitive: nativeMemorySettings.sensitiveHandling)
    }

    private func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let duration = start.duration(to: .now)
        return Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }

    func retrieveApprovedMemory(_ text: String, history: [NativeTurnHistoryMessage] = [], previous: String? = nil,
                                settings: NativeMemorySettings? = nil,
                                service: (any NativeMemoryServing)? = nil,
                                projectID: String? = nil) async -> NativeMemoryRetrievalResult {
        let settings = settings ?? nativeMemorySettings
        guard settings.enabled, nativeMemorySettings.enabled, let local = repository as? LocalChatRepository else {
            return NativeMemoryRetrievalResult(selected: [], trace: nil)
        }
        let started = ContinuousClock.now
        let budget = NativeMemoryRetrievalLimits.latencyBudgetMilliseconds
        let semanticService = service ?? nativeMemoryService
        let query = NativeMemoryRetrieval.query(current: text, history: history, previous: previous)
        let semanticText = query.semanticText
        let askedText = query.askedText
        let model = memoryVectorModel(semanticService, settings: settings)
        let sensitive = nativeMemorySettings.sensitiveHandling
        let scope = settings.bankScope
        let liveScope = nativeMemorySettings.bankScope
        let now = nativeMemoryNow()
        var trace = NativeMemoryRetrievalTrace(query: semanticText, mode: .lexical, rerankNote: "No rerank ran.", vectorStatus: "")
        let settingsUnchanged: () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.nativeMemorySettings.enabled && self.nativeMemorySettings.sensitiveHandling == sensitive && self.nativeMemorySettings.bankScope == liveScope
        }
        func abandoned() -> NativeMemoryRetrievalResult {
            trace.notes.append("Memory settings changed while this turn was being prepared, so no memory was used.")
            return NativeMemoryRetrievalResult(selected: [], trace: trace)
        }
        func stillEligible(_ candidates: [NativeMemoryCandidate]) throws -> [NativeMemoryCandidate] {
            let ranked = candidates.map { NativeMemoryRanked(record: $0.record, score: $0.fused, revision: $0.revision) }
            let kept = try local.eligibleMemory(ranked, bankScope: nativeMemorySettings.bankScope, now: nativeMemoryNow(), sensitive: nativeMemorySettings.sensitiveHandling)
            let ids = Set(kept.map(\.record.id))
            return candidates.filter { ids.contains($0.record.id) }
        }
        if memoryIndexingProgress != nil {
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(NativeMemoryRetrievalLimits.backfillWaitMilliseconds))
            while memoryIndexingProgress != nil, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(25))
            }
            if memoryIndexingProgress != nil { trace.notes.append("Vectors were still being prepared when this turn started.") }
        }
        guard settingsUnchanged() else { return abandoned() }
        do {
            try local.refreshDomainProjections(now: now)
            let currentSensitive = NativeMemorySafety.containsSensitiveData(query.current)
            let lexical = currentSensitive ? [] : try local.lexicalMemoryCandidates(terms: query.lexicalTerms, bankScope: scope, now: now, sensitive: sensitive)
            if currentSensitive { trace.notes.append("The request looked sensitive, so saved memory was not searched.") }
            trace.lexical = NativeMemoryRetrieval.entries(lexical, source: "lexical") { $0.lexicalScore ?? 0 }
            var semantic: [NativeMemoryCandidate] = []
            let status = try local.memoryVectorStatus(model: model, now: now, sensitive: sensitive)
            memoryVectorStatus = status
            trace.vectorStatus = status.label
            var semanticAvailable = false
            var outage: NativeMemoryServiceError?
            if let semanticService, !currentSensitive, semanticService.supportsSemanticRecall || !settings.embeddingsModel.trimmingCharacters(in: .whitespaces).isEmpty {
                if !status.complete {
                    trace.notes.append("Semantic recall is waiting for vectors, so this turn used local search only.")
                    if memoryIndexingProgress == nil, model == memoryVectorModel(nativeMemoryService, settings: nativeMemorySettings) { backfillMemoryVectorsIfNeeded() }
                } else if NativeMemorySafety.containsSensitiveData(askedText) {
                    trace.notes.append("The conversation window looked sensitive, so it was not sent to the memory endpoint.")
                } else {
                    do {
                        guard settingsUnchanged() else { return abandoned() }
                        let remaining = budget - elapsedMilliseconds(since: started)
                        let embedded = try await NativeMemoryDeadline.run(milliseconds: remaining) { try await semanticService.embed(askedText) }
                        semantic = try local.semanticMemoryCandidates(query: embedded, model: model, bankScope: scope, now: now, sensitive: sensitive)
                        semanticAvailable = true
                    } catch let error as NativeMemoryServiceError where error == .timeout {
                        trace.notes.append("The embeddings request ran past the retrieval deadline, so this turn used local search.")
                    } catch let error as NativeMemoryServiceError where error.isEndpointOutage {
                        Self.logMemoryProblem(error, "memory_embed_failed")
                        memoryEndpointStatus = .unreachable(NativeMemoryServiceError.settingsDetail(error))
                        trace.notes.append("The memory endpoint could not be reached, so recall used local search.")
                        outage = error
                    } catch {
                        Self.logMemoryProblem(error, "memory_embed_failed")
                        trace.notes.append("The embeddings request failed: \(error.localizedDescription)")
                    }
                }
            }
            guard settingsUnchanged() else { return abandoned() }
            trace.semantic = NativeMemoryRetrieval.entries(semantic, source: "semantic") { $0.cosine ?? 0 }
            var ordered: [NativeMemoryCandidate]
            if semanticAvailable {
                trace.mode = .fused
                ordered = NativeMemoryRetrieval.fuse(lexical: lexical, semantic: semantic)
            } else {
                ordered = lexical
                for index in ordered.indices { ordered[index].fused = 1 / (NativeMemoryRetrievalLimits.fusionConstant + Double(index + 1)) }
            }
            let typed = try local.typedMemoryRecords(bankScope: scope, now: now, sensitive: sensitive)
            ordered = NativeMemoryRetrieval.preferTyped(ordered, typed: typed)
            ordered = try stillEligible(ordered)
            trace.fused = NativeMemoryRetrieval.entries(ordered, source: trace.mode == .fused ? "fused" : "lexical") { $0.fused }
            let rerankModel = semanticService?.rerankModelName.trimmingCharacters(in: .whitespaces) ?? ""
            if !rerankModel.isEmpty, let semanticService, !ordered.isEmpty, !currentSensitive {
                if NativeMemorySafety.containsSensitiveData(semanticText) {
                    trace.rerankNote = "No rerank ran: the conversation window looked sensitive."
                } else {
                    let head = Array(ordered.prefix(NativeMemoryRetrievalLimits.rerankCount))
                    let documents = head.map(\.documentText)
                    do {
                        let remaining = budget - elapsedMilliseconds(since: started)
                        let scores = try await NativeMemoryDeadline.run(milliseconds: remaining) {
                            try await semanticService.rerank(query: semanticText, documents: documents)
                        }
                        memoryAnswered(.rerank)
                        if scores.isEmpty {
                            trace.rerankNote = "No rerank ran: the memory model returned no scores."
                        } else {
                            let reranked = NativeMemoryRetrieval.applyRerank(head, scores: scores)
                            ordered = reranked + Array(ordered.dropFirst(head.count))
                            trace.reranked = NativeMemoryRetrieval.entries(reranked, source: "rerank") { $0.rerank ?? 0 }
                            trace.rerankNote = "Reranked \(reranked.filter { $0.rerank != nil }.count) of \(head.count) candidates with \(rerankModel)."
                        }
                    } catch let error as NativeMemoryServiceError where error == .timeout {
                        trace.rerankNote = "No rerank ran: the rerank request ran past the retrieval deadline, so the fused order stands."
                    } catch {
                        Self.logMemoryProblem(error, "memory_rerank_failed")
                        memoryAddressFailed(error as? NativeMemoryServiceError, .rerank)
                        trace.rerankNote = MemoryScreenCopy.rerankFailed
                    }
                }
            } else if rerankModel.isEmpty {
                trace.rerankNote = "No rerank ran: no rerank model is set."
            }
            guard settingsUnchanged() else { return abandoned() }
            ordered = try stillEligible(ordered)
            if let projectID {
                let preferred = NativeMemoryRetrieval.preferProject(ordered, projectID: projectID)
                if preferred.map(\.record.id) != ordered.map(\.record.id) { trace.notes.append("Project facts ranked first.") }
                ordered = preferred
            }
            let about = NativeMemoryRetrieval.relevant(ordered, current: query.current, previous: query.previous)
            if about.count < ordered.count {
                let left = ordered.count - about.count
                trace.notes.append("\(left) \(left == 1 ? "memory was" : "memories were") left out for not being about this message.")
            }
            ordered = about
            let budgeted = NativeMemoryRetrieval.budget(ordered)
            let ranked = budgeted.map { NativeMemoryRanked(record: $0.record, score: $0.rerank ?? $0.fused, revision: $0.revision) }
            let selected = try local.eligibleMemory(ranked, bankScope: nativeMemorySettings.bankScope, now: nativeMemoryNow(), sensitive: sensitive)
            trace.injected = selected.enumerated().map { index, item in
                NativeMemoryTraceEntry(id: item.record.id, title: item.record.title, source: "injected", rank: index + 1, score: item.score)
            }
            trace.elapsedMilliseconds = elapsedMilliseconds(since: started)
            if let outage {
                memoryServiceState = memoryFailureState(outage, .embed)
            } else {
                if semanticAvailable { memoryAnswered(.embed) }
                memoryServiceState = settledMemoryState()
            }
            return NativeMemoryRetrievalResult(selected: selected, trace: trace)
        } catch {
            memoryServiceState = .retrievalUnavailable("Saved memory could not be searched on this Mac.")
            trace.notes.append("Local search failed: \(error.localizedDescription)")
            return NativeMemoryRetrievalResult(selected: [], trace: trace)
        }
    }

    func backfillMemoryVectorsIfNeeded() {
        guard nativeMemorySettings.enabled, let service = nativeMemoryService,
              let local = repository as? LocalChatRepository else { return }
        guard memoryIndexingProgress == nil else {
            memoryBackfillPending = true
            return
        }
        let model = memoryVectorModel(service, settings: nativeMemorySettings)
        guard !model.isEmpty else {
            refreshMemoryVectorStatus()
            return
        }
        if let dropped = try? local.invalidateMemoryVectors(exceptModel: model), dropped > 0 { reloadNativeMemory() }
        refreshMemoryVectorStatus()
        let sensitive = nativeMemorySettings.sensitiveHandling
        guard let missing = try? local.memoriesMissingVectors(model: model, now: nativeMemoryNow(), sensitive: sensitive), !missing.isEmpty else { return }
        memoryServiceState = .indexing
        memoryIndexingProgress = NativeMemoryIndexingProgress(completed: 0, total: missing.count)
        memoryBackfillPending = false
        Task {
            defer {
                memoryIndexingProgress = nil
                refreshMemoryVectorStatus()
                if memoryBackfillPending {
                    memoryBackfillPending = false
                    backfillMemoryVectorsIfNeeded()
                }
            }
            for (offset, memory) in missing.enumerated() {
                guard nativeMemorySettings.enabled, memoryVectorModel(nativeMemoryService, settings: nativeMemorySettings) == model,
                      nativeMemorySettings.sensitiveHandling == sensitive else { return }
                do {
                    guard NativeMemorySafety.recordIsSafe(memory),
                          !(try local.eligibleMemory([NativeMemoryRanked(record: memory, score: 1)], bankScope: "all", sensitive: nativeMemorySettings.sensitiveHandling)).isEmpty else { continue }
                    let embedding = try await service.embed(memory.details.joined(separator: "\n"))
                    guard nativeMemorySettings.enabled, memoryVectorModel(nativeMemoryService, settings: nativeMemorySettings) == model,
                          nativeMemorySettings.sensitiveHandling == sensitive else { return }
                    guard !(try local.eligibleMemory([NativeMemoryRanked(record: memory, score: 1)], bankScope: "all", sensitive: nativeMemorySettings.sensitiveHandling)).isEmpty else { continue }
                    try local.saveMemoryVector(embedding, model: model, expected: memory)
                    memoryAnswered(.embed)
                    memoryIndexingProgress = NativeMemoryIndexingProgress(completed: offset + 1, total: missing.count)
                } catch NativeMemoryEvidenceError.changed {
                    continue
                } catch {
                    memoryServiceState = memoryFailureState(error, .embed)
                    return
                }
            }
            reloadNativeMemory()
        }
    }
}

extension ChatStore {
    func askedBefore(_ messageID: String, conversationID: String) -> String? {
        guard let messages = conversations.first(where: { $0.id == conversationID })?.messages,
              let current = messages.firstIndex(where: { $0.id == messageID }) else { return nil }
        return messages[..<current].last { $0.role == .user && $0.contentType != .runOrigin && !$0.text.isEmpty }?.text
    }
}
