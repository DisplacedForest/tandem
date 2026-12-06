import Foundation

struct CompanionConfigurationError: Equatable, Sendable {
    var lead: String
    var detail: String

    var line: CompanionLine { .namedThenText(lead, detail) }
    func plain(name: String?) -> String { line.plain(name: name) }
}

enum CompanionErrorCopy {
    static let loadLead = "{name}'s settings couldn't load: "
    static let loadTail = " Nothing is started or run on a schedule until you save these settings again."
    static let saveLead = "{name}'s settings couldn't be saved: "
    static let clearLead = "{name}'s settings couldn't be cleared: "
    static let threadLead = "{name}'s thread couldn't be created: "
    static let resetLead = "{name} couldn't start over: "
    static let resetTail = " Nothing was removed."
}

extension ChatStore {
    var isDotPaused: Bool { dotProfile.isPaused }

    func loadDotProfile() {
        if let local = repository as? LocalChatRepository {
            let store = NativeDotProfileStore(database: local.database)
            nativeDotProfileStore = store
            do {
                dotProfile = try store.load() ?? NativeDotProfile()
                dotProfileReady = true
                resolveCompanionConfigurationError(CompanionErrorCopy.loadLead)
            } catch {
                dotProfile = NativeDotProfile(setupCompleted: true)
                dotProfileReady = false
                reportCompanionConfigurationError(CompanionErrorCopy.loadLead, description: error.localizedDescription,
                                                  tail: CompanionErrorCopy.loadTail)
            }
        } else {
            nativeDotProfileStore = nil
            dotProfile = NativeDotProfile()
            dotProfileReady = true
        }
        dotProfileLoaded = true
    }

    func saveDotProfile(_ mutate: (inout NativeDotProfile) -> Void) {
        var next = dotProfile
        mutate(&next)
        next.updatedAt = Date()
        do {
            try nativeDotProfileStore?.save(next)
        } catch {
            reportCompanionConfigurationError(CompanionErrorCopy.saveLead, description: error.localizedDescription)
            return
        }
        dotProfile = next
        if !dotProfileReady {
            dotProfileReady = true
            resolveCompanionConfigurationError(CompanionErrorCopy.loadLead)
        }
        resolveCompanionConfigurationError(CompanionErrorCopy.saveLead)
    }

    func skipDotSetup() {
        saveDotProfile { $0.setupCompleted = true }
    }

    func setDotState(_ state: NativeDotState) {
        guard dotProfile.state != state else { return }
        let now = Date()
        let resuming = dotProfile.state == .paused && state == .active
        if resuming {
            skipMissedDotRuns(now: now)
        }
        saveDotProfile {
            $0.state = state
            if resuming { $0.resumedAt = now }
        }
    }

    func skipMissedDotRuns(now: Date) {
        guard let store = nativeScheduleStore else { return }
        for var schedule in (try? store.all()) ?? [] where schedule.runsAsCompanion && schedule.enabled {
            guard let due = schedule.nextRunAt, due <= now else { continue }
            schedule.advance(after: now, from: due)
            do { try store.save(schedule) } catch {
                scheduleError = "A schedule couldn't move to its next time: \(error.localizedDescription)"
            }
        }
        reloadSchedules()
    }

    func turnConsentedToolIDs(conversationID: String, mentions: Set<String>) -> Set<String> {
        let enabled = enabledNativeToolIDs
        guard isVeraThread(conversationID) else { return enabled.union(mentions) }
        var global = enabled
        for server in nativeMCP?.servers ?? [] {
            for tool in server.tools where nativeMCP?.authority.access.allowed(tool, scope: "focused") == true {
                global.insert(tool.id)
            }
        }
        return dotToolIDs(base: enabled.union(mentions.intersection(global)))
    }

    func turnDotContext(_ turn: NativeConversationTurn) -> String? {
        if let stored = turn.dotContext { return NativeDotContext.retired(stored) }
        guard isVeraThread(turn.conversationID) else { return nil }
        return dotContext(for: turn.conversationID, requestText: typedWords(for: turn).said)
    }

    func memorySourceIsLive(_ source: NativeMemoryTurnSource?, generation: Int, wasVeraThread: Bool) -> Bool {
        guard let source else { return true }
        if wasVeraThread && generation != dotResetGeneration { return false }
        return !discardedConversationIDs.contains(source.conversationID)
    }

    func dotToolIDs(base: Set<String>) -> Set<String> {
        dotProfileReady ? base : []
    }

    func dotContext(for conversationID: String, requestText: String) -> String? {
        guard isVeraThread(conversationID) else { return nil }
        return NativeDotContext.render(resolver: ruleResolver(for: conversationID, requestText: requestText))
    }

    func dotRemovalSummary() -> NativeDotRemovalSummary {
        var summary = NativeDotRemovalSummary()
        summary.artifacts = veraThreadID.flatMap { try? artifactRepository?.artifactIDs(conversationID: $0).count } ?? 0
        summary.schedules = ((try? nativeScheduleStore?.all()) ?? schedules).filter(\.runsAsCompanion).count
        guard let threadID = veraThreadID else { return summary }
        summary.messages = ((try? repository?.messages(conversationID: threadID)) ?? []).count
        if let memoryRepository = repository as? any NativeMemoryRepository {
            summary.memories = ((try? memoryRepository.allMemories()) ?? [])
                .filter { $0.status != .deleted && $0.sourceConversationID == threadID }.count
            summary.proposals = ((try? memoryRepository.pendingProposals()) ?? [])
                .filter { $0.sourceConversationID == threadID }.count
        }
        return summary
    }

    var resetFailure: CompanionConfigurationError? {
        companionConfigurationError.flatMap { (error: CompanionConfigurationError) -> CompanionConfigurationError? in
            error.lead == CompanionErrorCopy.resetLead ? error : nil
        }
    }

    func acknowledgeResetFailure() {
        resolveCompanionConfigurationError(CompanionErrorCopy.resetLead)
    }

    func keepCompanionArtifacts(threadID: String) throws {
        if let companionArtifactKeeper { return try companionArtifactKeeper(threadID) }
        _ = try artifactRepository?.resolveArtifacts(conversationID: threadID, choice: .keepAsCompanion)
    }

    @discardableResult
    func resetDot() -> Bool {
        let threadID = veraThreadID
        if let threadID {
            do {
                try keepCompanionArtifacts(threadID: threadID)
                resolveCompanionConfigurationError(CompanionErrorCopy.resetLead)
            } catch {
                reloadArtifacts()
                reportCompanionConfigurationError(CompanionErrorCopy.resetLead, description: error.localizedDescription,
                                                  tail: CompanionErrorCopy.resetTail)
                return false
            }
        }
        let viewing = section
        let wasShowing = threadID != nil && selectedID == threadID && (viewing == .vera || viewing == .chat)
        dotResetGeneration += 1
        suspendsTurnScheduling = true
        cancelCompanionWork()
        if let threadID {
            for turn in conversationTurns where turn.conversationID == threadID {
                stopAnswer(turn.assistantMessageID)
            }
        }
        for schedule in ((try? nativeScheduleStore?.all()) ?? schedules) where schedule.runsAsCompanion {
            deleteSchedule(schedule.id)
        }
        if let threadID, let memoryRepository = repository as? any NativeMemoryRepository {
            let note = "Removed when the companion started over"
            for memory in (try? memoryRepository.allMemories()) ?? []
            where memory.status != .deleted && memory.sourceConversationID == threadID {
                do { try memoryRepository.deleteMemory(memory.id, note: note) } catch {
                    memoryServiceState = .failed(memoryProblem(error, "memory_remove_failed", lead: MemoryScreenCopy.couldntRemove))
                }
            }
            for proposal in (try? memoryRepository.pendingProposals()) ?? [] where proposal.sourceConversationID == threadID {
                do { try memoryRepository.decideProposal(proposal.id, status: .dismissed, note: note, memoryID: nil) } catch {
                    memoryServiceState = .failed(memoryProblem(error, "memory_dismiss_failed", lead: MemoryScreenCopy.couldntDismissSuggested))
                }
            }
        }
        discardVeraThread()
        reloadArtifacts()
        suspendsTurnScheduling = false
        scheduleConversationTurns()
        do {
            try nativeDotProfileStore?.reset()
            resolveCompanionConfigurationError(CompanionErrorCopy.clearLead)
        } catch {
            reportCompanionConfigurationError(CompanionErrorCopy.clearLead, description: error.localizedDescription)
        }
        dotProfile = NativeDotProfile()
        dotProfile.needsIntroduction = true
        do {
            try nativeDotProfileStore?.save(dotProfile)
            dotProfileReady = true
            resolveCompanionConfigurationError(CompanionErrorCopy.loadLead)
        } catch { chatConfigurationError = "The fresh profile couldn't save: \(error.localizedDescription)" }
        ensureVeraThread()
        syncRuleSource()
        reloadNativeMemory()
        if wasShowing || section == .vera {
            openVeraThread()
        } else if selectedID == nil {
            newConversation()
            section = viewing
        }
        return true
    }
}
