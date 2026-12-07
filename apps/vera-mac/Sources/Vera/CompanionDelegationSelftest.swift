import Foundation

@MainActor
enum CompanionDelegationSelftest {
    static func run() async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let relay = NativeCompanionWorkerRelay()
        let service = NativeCompanionFakeService()
        let gate = NativeSessionGate()
        let entered = CompanionTalkBox(false)
        let model = NativeCompanionScriptedModel { messages in
            if !messages.contains(where: { $0.role == "tool" }) {
                return NativeCompanionScriptedModel.call("garden_status", "{}", id: "read")
            }
            return .text("The garden check is complete. The original setting was 70 percent.")
        }
        let tools = NativeCompanionHarness.tools(service, reconcile: false).filter { $0.name == "garden_status" }
        relay.extraTools = tools
        let environment = relay.environment(database: repository.database)
        let engine = NativeTaskLocalEngine(database: repository.database, pollSeconds: 0.05, workers: { _ in
            ["companion": NativeTaskWorker(timeoutSeconds: 60) { task in
                try await NativeDSHWorker.step(task, environment: environment) { phase, attempt, ordinal, messages, offered, _ in
                    entered.value = true
                    await gate.wait()
                    return try model.complete(phase, attempt + "-\(ordinal)", messages, offered)
                }
            }]
        })
        let transport = CompanionAskedWorkTransport { user, messages, _ in
            if user == "Are you still here?" { return CompanionAskedWorkTransport.say("Yes, I'm here.") }
            if CompanionAskedWorkTransport.answered(messages) { return CompanionAskedWorkTransport.say("I'll check that.") }
            return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general("Check the garden status. The confirmed original setting was 70 percent.")])
        }
        let houseID = NativeMCPReportedToolsSelftest.id
        let house = NativeMCPChangesConnection([NativeMCPChangesSelftest.tool("get_state", readOnly: true), NativeMCPChangesSelftest.tool("turn_on")])
        let disk = NativeMCPReportedToolsSelftest.Disk(["native_mcp_servers": [NativeMCPReportedToolsSelftest.row]])
        let (manager, _) = NativeMCPReportedToolsSelftest.make(disk, house)
        let store = ChatStore(veraAPI: VeraAPIClient(base: NativeTaskLocalEngine.identity.base),
            nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository,
            nativeAssistantName: "Ada", nativeEnabledToolIDs: Set(tools.map(\.id)), nativeToolRegistry: NativeToolRegistry(definitions: tools),
            nativeMCP: manager,
            nativeTaskClient: engine.client, nativeSearchAvailable: { false }, artifactPersistenceEnabled: false)
        store.loadDotProfile()
        store.skipDotSetup()
        store.ensureVeraThread()
        relay.attach(store)
        store.stopNativeTaskRecovery()
        try await reachEligibility(store)
        guard let thread = store.veraThreadID, let projection = store.repository as? any NativeTaskProjectionRepository,
              let handoff = store.nativeTaskService else { throw NativeTaskFixture.Failure.assertion("The companion is ready") }
        store.nativeTaskTracker = NativeTaskTracker(repository: projection, client: engine.client, service: handoff, transport: engine.transport,
            configuredBase: { NativeTaskLocalEngine.identity.base }, onUpdate: { [weak store] updates in store?.applyNativeTaskUpdates(updates) })
        store.startNativeTaskRecovery()
        try await engine.start()
        await manager.connect(houseID)
        do {
            let harness = CompanionAskedWorkFixture.Harness(store: store, repository: repository, transport: transport, threadID: thread, posts: NativeChatRulesCounter())
            let acknowledgment = try await CompanionAskedWorkFixture.send(harness, "Check the garden. Its original setting was 70 percent.")
            try NativeTaskFixture.require(acknowledgment.text == "I'll check that.", "The companion acknowledges the saved handoff")
            try await CompanionTalkControlFixture.eventually("DSH receives the delegated request") { entered.value }
            try NativeTaskFixture.require(service.count("garden_status") == 0, "The foreground never runs the service lookup")
            let available = try await CompanionAskedWorkFixture.send(harness, "Are you still here?")
            try NativeTaskFixture.require(available.text == "Yes, I'm here.", "The companion stays responsive while DSH is running")
            try NativeTaskFixture.require(transport.records.allSatisfy { !$0.tools.contains(where: { $0.name == "garden_status" }) }, "Service tools are absent from the companion's foreground schemas")
            let systems = transport.records.filter { $0.messages.first?.content != NativeCompanionPromise.judgePrompt }
                .compactMap { $0.messages.first(where: { $0.role == "system" })?.content }
            try NativeTaskFixture.require(!systems.isEmpty && systems.allSatisfy {
                $0.contains(NativeCompanionReach.heading + "\n" + NativeCompanionReach.lead) && $0.contains("\n- \"Check the garden\"\n")
                    && $0.contains(NativeCompanionReach.policyLine) && $0.contains(NativeDotContext.asksHeading) && !$0.contains("garden_status")
            }, "The companion's prompt names what its work can reach without the function name")
            let reachable = store.companionWorkerContext(connectedToolIDs: store.dotProfile.connectedToolIDs?.sorted())?.tools.map(\.title) ?? []
            try NativeTaskFixture.require(reachable.contains("Check the garden") && store.companionReach(said: "Are you still here?")?.others.contains("Check the garden") == true,
                                          "The section and the tools handed-off work gets come from the same list")
            let houseLine = "\n- \"House\": \"get_state\", \"turn_on\"\n"
            let houseTools = Set(manager.servers.flatMap(\.tools).map(\.id))
            let workTools = Set(store.companionWorkerContext(connectedToolIDs: store.dotProfile.connectedToolIDs?.sorted())?.tools.map(\.id) ?? [])
            try NativeTaskFixture.require(houseTools.count == 2 && houseTools.isSubset(of: workTools) && systems.allSatisfy { $0.contains(houseLine) }
                                          && systems.allSatisfy { prompt in houseTools.allSatisfy { !prompt.contains($0) } },
                                          "A connected service the work can use is named in the companion's prompt with its tool titles and no function names")
            try NativeTaskFixture.require(transport.records.allSatisfy { record in !record.tools.contains(where: { houseTools.contains($0.name) }) },
                                          "The connected service's tools are not offered to the companion's own turn")
            await manager.disconnect(houseID)
            let sentBefore = transport.records.count
            let afterDisconnect = try await CompanionAskedWorkFixture.send(harness, "Are you still here?")
            let laterSystems = transport.records.dropFirst(sentBefore).filter { $0.messages.first?.content != NativeCompanionPromise.judgePrompt }.compactMap { $0.messages.first(where: { $0.role == "system" })?.content }
            let laterWork = Set(store.companionWorkerContext(connectedToolIDs: store.dotProfile.connectedToolIDs?.sorted())?.tools.map(\.id) ?? [])
            try NativeTaskFixture.require(afterDisconnect.text == "Yes, I'm here." && !laterSystems.isEmpty
                                          && laterSystems.allSatisfy { !$0.contains("\"House\"") && $0.contains("\n- \"Check the garden\"\n") }
                                          && laterWork.isDisjoint(with: houseTools),
                                          "After the service disconnects, the next turn's prompt and the work's tools both drop it")
            let connectedBefore = store.dotProfile.connectedToolIDs
            relay.extraTools = []
            store.dotProfile.connectedToolIDs = []
            let afterRemoval = store.companionWorkerContext(connectedToolIDs: store.dotProfile.connectedToolIDs?.sorted())?.tools.map(\.title) ?? []
            try NativeTaskFixture.require(!afterRemoval.contains("Check the garden") && store.companionReach(said: "Are you still here?")?.section.contains("Check the garden") == false,
                                          "Taking a tool away removes it from both on the next turn")
            relay.extraTools = tools
            store.dotProfile.connectedToolIDs = connectedBefore
            await gate.release()
            try await CompanionTalkControlFixture.eventually("The delegated result is delivered") {
                ((try? repository.messages(conversationID: thread)) ?? []).contains { $0.text.contains("The garden check is complete.") }
            }
            let saved = try repository.messages(conversationID: thread)
            try NativeTaskFixture.require(service.count("garden_status") == 1, "DSH executes the lookup once")
            try NativeTaskFixture.require(saved.filter { $0.text.contains("The garden check is complete.") }.count == 1, "The result reaches the originating conversation exactly once")
            try NativeTaskFixture.require(model.allRequests.contains { $0.contains { $0.content.contains("confirmed original setting was 70 percent") } }, "Confirmed conversational context reaches delegated work")
            try NativeTaskFixture.require(model.allOffered.contains { $0.contains("garden_status") }, "Delegated work retains the service tools hidden from the companion")
            try NativeTaskFixture.require(model.allRequests.allSatisfy { request in
                request.first(where: { $0.role == "system" })?.content.contains(NativeCompanionWorker.askWithTheToolRule) == true
            } && !model.allRequests.isEmpty, "Work the person asked for is told to call the tool and let the app ask")
            store.conversationTurnLoop?.cancel()
            store.stopNativeTaskRecovery()
            await engine.stop()
        } catch {
            await gate.release()
            store.conversationTurnLoop?.cancel()
            store.stopNativeTaskRecovery()
            await engine.stop()
            throw error
        }
    }

    static func reachEligibility(_ store: ChatStore) async throws {
        let require = NativeTaskFixture.require
        let previous = store.companionWorkerRelay.extraTools
        defer { store.companionWorkerRelay.extraTools = previous }
        let excluded = NativeCompanionWorker.excludedToolIDs.sorted().enumerated().map { index, id in
            NativeCompanionReachSelftest.tool(id, "excluded_\(index)", "Excluded tool \(index)")
        }
        let fixtures = [NativeCompanionReachSelftest.tool(NativeRemindersTools.toolID, "reach_reminders", "Apple Reminders"),
                        NativeCompanionReachSelftest.tool(NativeWeatherTools.toolID, "reach_weather", "Weather")] + excluded
        store.companionWorkerRelay.extraTools = previous + fixtures
        let catalog = NativeChatToolCatalog.tools(veraAPIConfigured: false)
        let long = String(repeating: "e\u{301}", count: 10_000) + " Show my reminders."
        let cases: [(typed: String, listed: Bool)] = [("Show my reminders.", true), (long, true), ("", false), (" \n", false)]
        for sample in cases {
            let request = try await store.companionHandOff(said: sample.typed)("Check my reminders and the weather.", nil)
            guard let dot = request.dot, let context = store.companionWorkerContext(connectedToolIDs: dot.connectedToolIDs),
                  let reach = store.companionReach(said: sample.typed) else {
                throw NativeTaskFixture.Failure.assertion("The hand-off and its reachable tools are available")
            }
            try require(!dot.origin.unattended && Set(fixtures.map(\.id)).isSubset(of: Set(context.tools.map(\.id))),
                        "Reminders, Weather and excluded tools are enabled before work the person started filters them")
            let offered = context.tools.filter {
                NativeCompanionWorker.allowsTool($0.id, unattended: dot.origin.unattended, typedRequest: dot.typedRequest) && $0.isAvailable()
            }
            let expected = NativeCompanionReach.build(tools: offered, memberships: [:], catalog: catalog)
            try require(reach.section == expected.section,
                        "The reach section agrees with the filter the work applies, using the typed text the hand-off actually carries")
            try require(reach.section.contains("Apple Reminders") == sample.listed && reach.section.contains("Weather") == sample.listed
                        && offered.contains(where: { $0.id == NativeRemindersTools.toolID }) == sample.listed
                        && offered.contains(where: { $0.id == NativeWeatherTools.toolID }) == sample.listed,
                        "Reminders and Weather are listed for ordinary and long typed requests, but not empty or whitespace requests")
            try require(excluded.allSatisfy { !reach.section.contains($0.title) }
                        && offered.allSatisfy { !NativeCompanionWorker.excludedToolIDs.contains($0.id) },
                        "Tools that work is never given never appear in reach")
        }
    }
}
