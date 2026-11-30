import Foundation

extension ChatStore {
    var companionRulesSummary: String {
        NativeDotContext.headerSummary(resolver: ruleResolver(for: veraThreadID ?? "", requestText: ""))
    }

    func companionOverviewModel() -> CompanionOverviewModel {
        let threadID = veraThreadID
        let projection = repository as? any NativeTaskProjectionRepository
        var tasks: [CompanionActivityItem] = []
        let owned = Set(schedules.filter(\.runsAsCompanion).map(\.id))
        let linked = Set(scheduleRuns.values.flatMap { $0 }.filter { owned.contains($0.scheduleID) }
            .compactMap { $0.taskReferenceID.flatMap(UUID.init(uuidString:)) })
        for reference in nativeTaskReferences where (reference.origin.conversationID == threadID || linked.contains(reference.id)) && reference.replacedBy == nil {
            let saved = try? projection?.taskProjection(id: reference.id)
            let snapshot = saved?.snapshot ?? reference.snapshot
            guard let display = try? NativeTaskProjection.display(reference: reference, snapshot: snapshot,
                                                                   connectionNote: saved?.connectionNote) else { continue }
            let date = snapshot.map { Date(timeIntervalSince1970: $0.updatedAt) }
                ?? conversations.first { $0.id == reference.origin.conversationID }?.messages.first { $0.id == reference.origin.assistantMessageID }?.createdAt
                ?? .distantPast
            var card = display.card
            if reference.pendingChange != nil { card.canCancel = true }
            tasks.append(CompanionOverviewModel.taskItem(card: card, reference: reference, decision: snapshot?.decision,
                                                         hasArtifact: display.artifact != nil && settledBeforeDelivery(reference.id), date: date))
        }
        let runs = scheduleRuns.values.flatMap { $0 }
        let activity = CompanionOverviewModel.activity(tasks: tasks, runs: runs, schedules: schedules)
        let results = threadID == nil ? [] : artifactRecords.filter { $0.conversationID == threadID || ($0.conversationID != nil && $0.originTitle == CompanionSavedText.marker) }.map(CompanionOverviewModel.result)
        let options = dotServiceOptions()
        return CompanionOverviewModel.build(
            name: companion.leading, profile: dotProfile,
            services: CompanionOverviewModel.servicesLine(options: options, selected: dotSelectedServices(options)),
            rules: companionRulesSummary, activity: activity, results: results, schedules: schedules,
            lastMessage: conversations.first { $0.id == threadID }?.messages.last?.createdAt)
    }

    func refreshCompanionOverview() {
        reloadSchedules()
        reloadArtifacts()
        reloadNativeTaskReferences()
    }

    func stopCompanionWork(_ item: CompanionActivityItem) {
        switch item.source {
        case .task(let id):
            if (try? nativeTaskRepository?.withdrawTaskChange(id: id)) == true { reloadNativeTaskReferences() } else { cancelNativeTask(id.uuidString) }
        case .run(let runID):
            if let run = scheduleRuns.values.flatMap({ $0 }).first(where: { $0.id == runID }) { stopScheduleRun(run) }
        }
    }

    func retryCompanionWork(_ item: CompanionActivityItem) {
        if case .task(let id) = item.source { retryNativeTask(id.uuidString) }
    }

    func companionActivityDetail(_ item: CompanionActivityItem) -> CompanionActivityDetail {
        switch item.source {
        case .task(let id):
            guard let reference = nativeTaskReferences.first(where: { $0.id == id }) else {
                return CompanionActivityDetail(request: nil, outcome: nil, canOpen: false)
            }
            let projection = repository as? any NativeTaskProjectionRepository
            let saved = try? projection?.taskProjection(id: id)
            let snapshot = saved?.snapshot ?? reference.snapshot
            let conversation = companionActivityConversation(reference.origin.conversationID)
            let request = conversation?.messages.first { $0.id == reference.origin.userMessageID }?.text
            let display = try? NativeTaskProjection.display(reference: reference, snapshot: snapshot,
                                                           connectionNote: saved?.connectionNote)
            let stopped = display?.card.stoppedStep.map { stop -> String in
                StoppedStepCopy.plain(stop, why: display?.card.why, places: rulePlaces(for: display?.card.why?.rule.map { [$0.record] } ?? []),
                                      name: companionName)
            }
            let settled = settledBeforeDelivery(id)
            let delivered = resultWasDelivered(id)
            let unfinished = display?.card.status == .failed ? display?.card.answer : nil
            let outcome = stopped ?? (settled && unfinished == nil ? display?.artifact?.report ?? display?.card.answer : nil)
                ?? (delivered || display?.card.status == .setAside || display?.card.milestone == NativeTaskProjection.workingLine
                    ? nil : display.map { shown -> String in
                        [shown.card.milestoneLine.plain(name: companionName), unfinished].compactMap { $0 }.joined(separator: "\n\n")
                    })
            return CompanionActivityDetail(request: request ?? reference.request.objective, outcome: outcome,
                                           canOpen: conversation != nil, before: reference.request.dot?.carried?.request,
                                           savedPieceID: savedPieceID([display?.artifact?.id, display?.card.id].compactMap { $0 }))
        case .run(let id):
            guard let run = scheduleRuns.values.flatMap({ $0 }).first(where: { $0.id == id }) else {
                return CompanionActivityDetail(request: nil, outcome: nil, canOpen: false)
            }
            let reference = nativeTaskReferences.first { $0.id.uuidString.lowercased() == run.taskReferenceID?.lowercased() }
            return CompanionActivityDetail(request: reference?.request.objective, outcome: scheduleRunNote(run).plain(name: companionName),
                                           canOpen: run.conversationID.flatMap(companionActivityConversation) != nil)
        }
    }

    private func savedPieceID(_ ids: [String]) -> String? {
        ids.lazy.compactMap { self.taskPieceIDs[Self.taskArtifactSourceKey($0)] }
            .first { id in self.artifactRecords.contains { $0.id == id } }
    }

    private func companionActivityConversation(_ id: String) -> Conversation? {
        conversations.first { $0.id == id } ?? (try? repository?.listConversations().first { $0.id == id })
    }

    @discardableResult
    func openCompanionActivity(_ item: CompanionActivityItem) -> Bool {
        switch item.source {
        case .task(let id):
            guard let reference = nativeTaskReferences.first(where: { $0.id == id }),
                  let conversation = companionActivityConversation(reference.origin.conversationID) else { return false }
            if !conversations.contains(where: { $0.id == conversation.id }) { conversations.insert(conversation, at: 0) }
            revealOngoingWork(reference)
            return true
        case .run(let runID):
            guard let run = scheduleRuns.values.flatMap({ $0 }).first(where: { $0.id == runID }),
                  let id = run.conversationID, companionActivityConversation(id) != nil else { return false }
            openScheduleRun(run)
            return selectedID == id
        }
    }

    func openCompanionResult(_ id: String) {
        guard let record = artifactRecords.first(where: { $0.id == id }) else { return }
        requestedArtifactID = record.id
        section = .artifacts
    }

    @discardableResult
    func switchCompanionSchedule(_ id: String, on: Bool) -> String? {
        guard schedules.contains(where: { $0.id == id && $0.runsAsCompanion }) else { return nil }
        setSchedule(id, enabled: on)
        return schedules.first { $0.id == id }?.enabled == on ? nil : scheduleError
    }

    func openCompanionSchedules() {
        section = .scheduled
    }

    func openCompanionOutputs() {
        pendingLibraryConversationID = veraThreadID
        section = .artifacts
    }
}
