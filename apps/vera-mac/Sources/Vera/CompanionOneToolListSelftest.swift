import Foundation
import GRDB

@MainActor
extension SelfTest {
    nonisolated private static let oldListKey = "connected_tool_ids"

    nonisolated private static func oldProfile(_ list: Any?) throws -> Data {
        var object: [String: Any] = ["state": "active", "updated_at": 1_800_000_000.0]
        if let list { object[oldListKey] = list }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    nonisolated private static func keys(_ data: Data) throws -> Set<String> {
        Set(((try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]).keys)
    }

    private static func oneListStore(_ repository: LocalChatRepository, enabled: Set<String>) async -> ChatStore {
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository,
                              nativeAssistantName: "Ada", nativeEnabledToolIDs: enabled, artifactPersistenceEnabled: false)
        await store.connect()
        store.nativeSchedulerLoop?.cancel()
        await store.nativeSchedulerLoop?.value
        store.nativeSchedulerLoop = nil
        return store
    }

    private static func heldUnattendedWork(_ repository: LocalChatRepository) async throws {
        let require = NativeTaskFixture.require
        let held = CompanionTalkBox(true)
        let environment = NativeCompanionWorkerEnvironment(
            context: { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: "companion-thread-1", tools: []) },
            unattendedHeld: { held.value },
            authority: { conversation, request in
                NativeCompanionWorkerAuthority(resolver: NativeRuleSource().resolver(for: conversation, requestText: request), grantsRevision: 0)
            },
            ledger: NativeEffectLedgerStore(database: repository.database), tasks: NativeTaskStore(database: repository.database))
        for mode in ["scheduled", "proactive", "manual"] {
            var checkpoint = NativeCompanionCheckpoint()
            let dot = try NativeCompanionTaskPayload(assignment: "Check the seed trays", mode: mode)
            let result = try await NativeCompanionWorker.held(dot, environment: environment, &checkpoint)
            try require((result?.state == .failed) == (mode != "manual"), "Recovered \(mode) work is held only when it runs on its own")
        }
        held.value = false
        var checkpoint = NativeCompanionCheckpoint()
        let scheduled = try NativeCompanionTaskPayload(assignment: "Check the seed trays", mode: "scheduled")
        let readable = try await NativeCompanionWorker.held(scheduled, environment: environment, &checkpoint)
        try require(readable.map { _ in false } ?? true, "Readable state lets scheduled work run")
    }

    static func runCompanionOneToolList() async throws {
        let require = NativeTaskFixture.require
        let enabled: Set<String> = [NativeWebTools.searchToolID, NativeWeatherTools.toolID]

        let fresh = try JSONDecoder().decode(NativeDotProfile.self, from: oldProfile(nil))
        try require(!fresh.setupCompleted, "A profile that never saved a list is not marked set up by this change")
        for list in [NSNull(), [] as [String], ["service:garden", NativeWebTools.searchToolID]] as [Any] {
            let decoded = try JSONDecoder().decode(NativeDotProfile.self, from: oldProfile(list))
            try require(decoded.setupCompleted && decoded.state == .active, "An old profile with a saved list still loads as set up: \(list)")
            try require(!(try keys(JSONEncoder().encode(decoded))).contains(oldListKey), "The next save leaves the old list out: \(list)")
        }

        for list in [[] as [String], ["nothing-here"]] {
            let repository = try LocalChatRepository(inMemory: true)
            try await repository.database.write { db in
                try db.execute(sql: "INSERT INTO native_dot_profile(id, profile_json, updated_at) VALUES(?, ?, ?)",
                               arguments: [NativeDotProfileStore.rowID, String(decoding: try oldProfile(list), as: UTF8.self), 1_800_000_000.0])
            }
            let store = await oneListStore(repository, enabled: enabled)
            defer { store.stopNativeTaskRecovery() }
            store.ensureVeraThread()
            guard let threadID = store.veraThreadID else { throw NativeTaskFixture.Failure.assertion("The companion thread exists") }
            try require(store.dotProfileReady, "An old profile is ready to use")
            let companion = store.turnConsentedToolIDs(conversationID: threadID, mentions: [])
            store.newConversation()
            guard let focused = store.selectedID, focused != threadID else { throw NativeTaskFixture.Failure.assertion("A focused chat exists") }
            let ordinary = store.turnConsentedToolIDs(conversationID: focused, mentions: [])
            try require(companion == ordinary && companion == enabled,
                        "An old saved list \(list) no longer narrows the companion: companion \(companion.sorted()), chat \(ordinary.sorted())")
            store.updateNativeToolConsent([NativeWeatherTools.toolID])
            try require(store.turnConsentedToolIDs(conversationID: threadID, mentions: []) == [NativeWeatherTools.toolID],
                        "Turning a tool off in Settings takes it from the companion too")
            store.saveDotProfile { $0.setupCompleted = true }
            guard let raw = try await repository.database.read({ db in
                try String.fetchOne(db, sql: "SELECT profile_json FROM native_dot_profile WHERE id = ?", arguments: [NativeDotProfileStore.rowID])
            }) else { throw NativeTaskFixture.Failure.assertion("The profile is stored") }
            try require(!(try keys(Data(raw.utf8))).contains(oldListKey), "Saving the profile drops the old list")
        }

        let repository = try LocalChatRepository(inMemory: true)
        try await repository.database.write { db in
            try db.execute(sql: "INSERT INTO native_dot_profile(id, profile_json, updated_at) VALUES(?, ?, ?)",
                           arguments: [NativeDotProfileStore.rowID, "{\"state\":", 1_800_000_000.0])
        }
        let store = await oneListStore(repository, enabled: enabled)
        defer { store.stopNativeTaskRecovery() }
        store.ensureVeraThread()
        guard let threadID = store.veraThreadID else { throw NativeTaskFixture.Failure.assertion("The companion thread exists") }
        try require(!store.dotProfileReady && store.isDotPaused, "An unreadable profile shows as paused")
        try require(store.companionOverviewModel().paused, "The profile panel offers Resume too, so its button can't save a real pause")
        store.prepareCompanionOpening()
        try require(store.companionConfigurationError?.lead == CompanionErrorCopy.loadLead, "Opening the conversation keeps the notice and its Resume button")
        try await heldUnattendedWork(repository)
        try require(store.turnConsentedToolIDs(conversationID: threadID, mentions: []) == enabled, "Chat in the companion's conversation keeps its tools")
        try require(store.companionWorkerTools() != nil, "Work asked for in chat still has its tools")
        var refused = false
        do { _ = try await store.companionHandOff()("Check the seed trays") } catch is NativeTaskTools.NotStarted { refused = true } catch {}
        try require(!refused, "An unreadable profile doesn't stop work asked for in chat")
        let line = store.chatConfigurationError ?? ""
        try require(store.companionConfigurationError?.lead == CompanionErrorCopy.loadLead
                    && line == CompanionSentence.plain(CompanionErrorCopy.loadLead, name: store.companionName),
                    "The notice says what is paused and why, with no reason text: \(line)")
        try require(!line.lowercased().contains("setting") && !line.lowercased().contains("service"), "The notice names no settings or services")
        var missed = try NativeSchedule(owner: .dot, workerType: "research", title: "Morning check", instruction: "Check the trays",
                                        cadence: .daily(minuteOfDay: 420), timeZone: TimeZone(identifier: "UTC")!)
        missed.nextRunAt = Date().addingTimeInterval(-60)
        try store.nativeScheduleStore?.save(missed)
        store.setDotState(.active)
        try require(store.dotProfileReady && !store.isDotPaused && store.companionConfigurationError == nil, "Resume saves a fresh state and clears the notice")
        let after = try store.nativeScheduleStore?.all().first { $0.id == missed.id }
        try require((after?.nextRunAt ?? .distantPast) > Date() && store.dotProfile.resumedAt != nil,
                    "A run that came due while the state couldn't be read is skipped on Resume, not caught up")
        try require(store.turnConsentedToolIDs(conversationID: threadID, mentions: []) == enabled, "Resuming restores only what Settings allows")
        try require(store.companionWorkerTools()?.enabled.isSubset(of: enabled.union(store.companionWorkerRelay.extraTools.map(\.id))) == true,
                    "Handed-off work gets only what Settings allows")

        for action in ["connect", "disconnect"] {
            var failed = false
            do { _ = try NativeCompanionProfileTools.change(["action": .string(action), "value": .string("Garden sensors")]) } catch { failed = true }
            try require(failed, "The retired \(action) action fails as unsupported")
            try require(NativeCompanionProfileTools.asks((action: action, value: "Garden sensors", category: nil)) == nil, "The retired \(action) action has no permission question")
        }
        let turn = NativeConversationTurn(id: UUID(), conversationID: threadID, userMessageID: UUID(), assistantMessageID: UUID(),
            mode: .chat, profile: "", enabledToolIDs: [], persona: "", userScope: "", instructions: "", grounding: [],
            memorySettings: store.nativeMemorySettings, createdAt: Date(), history: [])
        guard let tool = store.companionProfileTool(for: turn) else { throw NativeTaskFixture.Failure.assertion("The profile tool is offered") }
        let toolText = tool.description + " " + String(describing: tool.parameters)
        try require(!toolText.contains("connect") && !tool.description.lowercased().contains("service"), "The profile tool no longer offers services: \(tool.description)")
        var executeRefused = false
        do { _ = try await tool.execute(["action": .string("connect"), "value": .string("Garden sensors")]) } catch { executeRefused = true }
        try require(executeRefused && store.dotProfile == NativeDotProfile(state: store.dotProfile.state, setupCompleted: true, updatedAt: store.dotProfile.updatedAt,
                                                                           resumedAt: store.dotProfile.resumedAt),
                    "A replayed connect call changes nothing")

        let payload = try NativeCompanionTaskPayload(assignment: "Check the seed trays", mode: "manual")
        let body = try JSONEncoder().encode(payload)
        try require(!(try keys(body)).contains(oldListKey), "New work never writes a list")
        var object = (try JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        object[oldListKey] = ["", ""]
        let oldBody = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let resumed = try JSONDecoder().decode(NativeCompanionTaskPayload.self, from: oldBody)
        try require(resumed.assignment == "Check the seed trays", "Old work with any saved list still resumes")
        let reencoded = (try JSONSerialization.jsonObject(with: JSONEncoder().encode(resumed)) as? [String: Any]) ?? [:]
        try require(reencoded[oldListKey] as? [String] == ["", ""], "Old work keeps its saved bytes so it still matches what was sent")

        let summary = store.dotRemovalSummary().sentence(name: "Ada")
        try require(!summary.lowercased().contains("service") && !summary.lowercased().contains("setting"), "Start over names no services or settings: \(summary)")
    }
}
