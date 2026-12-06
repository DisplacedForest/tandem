import Foundation

extension ChatStore {
    func companionWorkReferences() -> [NativeTaskReference] {
        nativeTaskReferences.filter { $0.createRequest.workerType == "companion" }
    }

    var companionWorkReferencesAwaitingApproval: [NativeTaskReference] {
        guard let veraThreadID else { return [] }
        return companionWorkReferences().filter { reference in
            guard reference.origin.conversationID == veraThreadID, let snapshot = reference.snapshot,
                  snapshot.state == .needsDecision, let decision = snapshot.decision else { return false }
            return decision.choices.contains(NativeCardChoiceKind.allowOnce.rawValue)
                && decision.choices.contains(NativeCardChoiceKind.decline.rawValue)
        }
    }

    var companionWorkAwaitingApproval: NativeTaskReference? { companionWorkReferencesAwaitingApproval.first }

    var companionApprovalWaiting: Bool { companionAwaitingApproval || companionWorkAwaitingApproval != nil }

    var companionChatApprovalMessageID: UUID? {
        guard let veraThreadID else { return nil }
        return conversationTurns.first { $0.conversationID == veraThreadID && turnConfirmations[$0.assistantMessageID] != nil }?
            .assistantMessageID
    }

    func revealCompanionApproval() {
        if let messageID = companionChatApprovalMessageID {
            pendingSourceNotice = nil
            pendingHighlightMessageID = messageID
            return
        }
        let waiting = companionWorkReferencesAwaitingApproval
        guard let reference = waiting.first(where: { $0.id.uuidString == pendingTaskReveal }) ?? waiting.first else { return }
        if let decisionID = reference.snapshot?.decision?.id { revealedCompanionWorkDecisionIDs.insert(decisionID) }
        revealOngoingWork(reference)
    }

    func revealWaitingCompanionWorkOnce() {
        guard !companionAwaitingApproval else { return }
        let waiting = companionWorkReferencesAwaitingApproval
        revealedCompanionWorkDecisionIDs.formIntersection(waiting.compactMap { $0.snapshot?.decision?.id })
        guard let reference = waiting.first(where: { reference in
            guard let decisionID = reference.snapshot?.decision?.id else { return false }
            return !revealedCompanionWorkDecisionIDs.contains(decisionID)
        }), let decisionID = reference.snapshot?.decision?.id else { return }
        revealedCompanionWorkDecisionIDs.insert(decisionID)
        taskRevealGeneration &+= 1
        pendingTaskReveal = reference.id.uuidString
    }

    func companionWorkInProgress() -> Bool {
        companionWorkReferences().contains { reference in
            guard !reference.cancelRequested else { return false }
            let projection = try? (nativeTaskRepository as? any NativeTaskProjectionRepository)?.taskProjection(id: reference.id)
            guard let saved = projection ?? nil, let state = saved.snapshot?.state else { return true }
            return !state.isTerminal
        }
    }

    func companionHandOff(said typed: String = "", restrictions: NativeRestrictionCheck? = nil, profile: NativeTaskProfileBinding? = nil) -> @Sendable (String) async throws -> NativeResearchTaskRequest {
        let engine = nativeTaskEngine.base.flatMap { try? NativeTaskEngineIdentity($0) } ?? NativeTaskLocalEngine.identity
        return { [weak self] assignment in
            let live: (paused: Bool, connected: [String]?)? = await MainActor.run { [weak self] in
                self.map { ($0.dotProfile.isPaused, $0.dotProfile.connectedToolIDs?.sorted()) }
            }
            guard let live else { throw NativeTaskTools.NotStarted(message: NativeTaskTools.notStarted) }
            guard !live.paused else { throw NativeTaskTools.NotStarted(message: NativeTaskTools.pausedReply) }
            var refusals: NativeCarriedRefusals?
            if let restrictions {
                var list = restrictions.known
                if list == nil { list = try await restrictions.within(NativeRestrictionCheck.handOffDeadline).refusals() }
                try Task.checkCancellation()
                refusals = NativeCarriedRefusals.carrying(list)
            }
            let profile = await NativeModelContext.reported(profile)
            if !typed.isEmpty, let whole = try? ChatStore.companionRequest(assignment, connectedToolIDs: live.connected, said: typed, refusals: refusals),
               ChatStore.fitsStore(whole, profile: profile, engine: engine) {
                return whole
            }
            return try ChatStore.companionRequest(assignment, connectedToolIDs: live.connected, said: "", refusals: refusals)
        }
    }

    func handOffBrief(origin: NativeTaskOrigin, said typed: String,
                      restrictions: NativeRestrictionCheck?) -> @Sendable (NativeResearchTaskRequest, [String]) async throws -> NativeTaskBrief? {
        let rules = nativeRuleSource
        return { request, checks in
            let carried = request.dot != nil
            var exclusions: NativeCarriedRefusals?
            if !carried, let restrictions {
                var list = restrictions.known
                if list == nil { list = try await restrictions.within(NativeRestrictionCheck.handOffDeadline).refusals() }
                try Task.checkCancellation()
                exclusions = NativeCarriedRefusals.carrying(list)
            }
            let resolver = rules.resolver(for: origin.conversationID, requestText: "")
            let applying = NativeRulePrompt.applicable(resolver.records, context: resolver.context, now: resolver.now).map(\.id)
            let words = carried ? nil : typed
            return NativeTaskBrief(outcome: request.objective, words: words, exclusions: exclusions,
                                   origin: .init(conversationID: origin.conversationID, messageID: origin.userMessageID.uuidString,
                                                 mode: "manual", scheduleID: nil),
                                   rules: applying, checks: checks, format: request.workerType == "document" ? "document" : "report")
        }
    }

    func typedMessageText(conversationID: String, messageID: UUID) -> String? {
        guard (try? turnRepository?.typedMessageIDs(conversationID: conversationID))?.contains(messageID) == true else { return nil }
        return (try? repository?.messages(conversationID: conversationID))?.first { $0.id == messageID && $0.role == .user }?.text
    }

    func carriedRefusals(messageID: UUID, said: String, authorizer: NativeRequestAuthorizer) async -> NativeCarriedRefusals? {
        guard !said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let check = NativeRestrictionCheck(authorizer: authorizer, messageID: messageID, text: said, cache: requestRestrictionCache)
        if let known = check.known { return NativeCarriedRefusals.carrying(known) }
        return NativeCarriedRefusals.carrying(try? await check.within(NativeRestrictionCheck.handOffDeadline).refusals())
    }

    nonisolated static func companionRequest(_ assignment: String, connectedToolIDs: [String]?, said: String? = nil,
                                             carried: NativeCompanionCarried? = nil,
                                             refusals: NativeCarriedRefusals? = nil) throws -> NativeResearchTaskRequest {
        try NativeResearchTaskRequest(dot: NativeCompanionTaskPayload(assignment: assignment, mode: "manual", connectedToolIDs: connectedToolIDs, said: said,
                                                                      carried: carried, refusals: refusals))
    }

    nonisolated static func savedBytes(_ request: NativeResearchTaskRequest, profile: NativeTaskProfileBinding? = nil,
                                       engine: NativeTaskEngineIdentity = NativeTaskLocalEngine.identity) -> Int {
        guard let encoded = try? nativeTaskEncoded(NativeResearchTaskPayload(request: request,
            nativeBinding: LocalChatRepository.admissionBinding(request, profile: profile, engine: engine))),
              let saved = try? NativeTaskStore.canonical(encoded, limit: .max) else { return .max }
        return saved.count
    }

    nonisolated static func fitsStore(_ request: NativeResearchTaskRequest, spare: Int = 0, profile: NativeTaskProfileBinding? = nil,
                                      engine: NativeTaskEngineIdentity = NativeTaskLocalEngine.identity) -> Bool {
        let bytes = savedBytes(request, profile: profile, engine: engine)
        return bytes != .max && bytes + spare <= NativeTaskStore.maximumJSONBytes
    }

    nonisolated static func fittedChange(_ work: String, connectedToolIDs: [String]?, said: String, carried: NativeCompanionCarried,
                                         refusals: NativeCarriedRefusals?, spare: Int = 0, profile: NativeTaskProfileBinding? = nil,
                                         engine: NativeTaskEngineIdentity = NativeTaskLocalEngine.identity) -> (request: NativeResearchTaskRequest, said: String)? {
        var said = said
        var carried = carried
        while true {
            guard let request = try? companionRequest(work, connectedToolIDs: connectedToolIDs, said: said, carried: carried, refusals: refusals) else {
                return nil
            }
            let bytes = savedBytes(request, profile: profile, engine: engine)
            guard bytes != .max else { return nil }
            let over = bytes + spare - NativeTaskStore.maximumJSONBytes
            if over <= 0 { return (request, said) }
            if !carried.request.isEmpty {
                carried = carried.shortened(by: over)
            } else if !said.isEmpty {
                said = ""
            } else {
                return nil
            }
        }
    }

    func cancelCompanionWork() {
        let stored = (try? nativeTaskRepository?.taskReferences(conversationID: nil)) ?? nil
        let references = (stored ?? nativeTaskReferences).filter { $0.createRequest.workerType == "companion" }
        for reference in references where !reference.cancelRequested {
            if let engine = nativeTaskLocalEngine, let remote = reference.remoteTaskID { _ = try? engine.store.cancel(remote) }
            cancelNativeTask(reference.id.uuidString)
        }
    }
}
