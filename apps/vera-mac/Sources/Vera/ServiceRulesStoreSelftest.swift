import Foundation

@MainActor
enum ServiceRulesStoreSelftest {
    nonisolated static let start = Date(timeIntervalSince1970: 1_800_000_000)
    static let hubID = "6f1d2c3b-0a4e-4d5f-8a6b-7c8d9e0f1a2b"
    nonisolated static let relayID = "0b1c2d3e-4f5a-4b6c-9d7e-8f9a0b1c2d3e"
    static let hubAddress = "https://fixture-hub.example/mcp"
    static let relayAddress = "https://fixture-relay.example/mcp"

    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NativeToolError.failed(message) }
    }

    static func run() async throws {
        try rows()
        try offerRecords()
        try await lifecycle()
        try unreadSettings()
        try lockedAddresses()
        try unreadAddresses()
        print("SERVICE RULES STORE SELFTEST OK")
    }

    static func hubRow(url: String = hubAddress, name: String = "Fixture hub") -> [String: Any] {
        ["id": hubID, "name": name, "url": url, "read_tools": ["peek_widget"], "act_tools": ["set_widget", "clear_widget"],
         "scopes": ["focused", "assistant", IntegrationsText.ownWorkScope]]
    }

    static func relayRow() -> [String: Any] {
        ["id": relayID, "name": "Fixture relay", "url": relayAddress, "scopes": ["focused", "assistant"]]
    }

    static func record(_ effect: NativeRuleEffect, tool: String?, target: NativeRuleTarget? = nil, scope: NativeRuleScope = .everywhere,
                       action: NativeActionClass? = .serviceChanges, statement: String = "Always allow: set_widget in Fixture hub") -> NativeRuleRecord {
        NativeRuleRecord(scope: scope, action: action, toolID: tool, target: target, effect: effect, statement: statement, createdAt: start)
    }

    static func tag(_ binding: String) throws -> NativeRuleTarget {
        guard let made = NativeRuleTarget.make(.service, binding) else { throw NativeToolError.failed("The fixture tag is a target") }
        return made
    }

    static func rows() throws {
        let service = NativeServiceTool(tool: "set_widget", service: "Fixture hub", detail: "Fixture set_widget")
        let binding = ServiceRulesSelftest.binding
        var places = RulePlaces()
        places.chats["c"] = "Evening lights"
        places.services["mcp_set"] = service
        places.tools["mcp_set"] = service.words
        func row(_ record: NativeRuleRecord) -> RuleRow { RuleRows.row(record, places: places, now: start, calendar: .current) }
        for scope in [NativeRuleScope.everywhere, .conversation("c")] {
            for effect in [NativeRuleEffect.allow, .forbid] {
                let plain = record(effect, tool: "mcp_set", scope: scope)
                var tagged = plain
                tagged.target = try tag(binding)
                let left = row(plain)
                let right = row(tagged)
                try require(left.line == right.line && left.widens == right.widens && left.confirm == right.confirm
                            && left.widenQuestion == right.widenQuestion,
                            "A tagged rule reads and acts like an untagged one: \(right.line.plain(name: nil))")
                try require(RuleRows.wholeServiceTool(tagged) && tagged.wholeTool, "A tagged tool rule is a whole tool rule")
            }
        }
        var tagged = record(.allow, tool: "mcp_set", scope: .conversation("c"))
        tagged.target = try tag(binding)
        try require(row(tagged).line.plain(name: nil) == "Always allow set_widget in Fixture hub, in Evening lights", "A tagged allow row names the tool")
        var never = record(.forbid, tool: "mcp_set", scope: .conversation("c"))
        never.target = try tag(binding)
        try require(row(never).line.plain(name: nil) == "Never allow set_widget in Fixture hub, in Evening lights", "A tagged never row names the tool")
        try require(row(tagged).confirm == .tool(service) && row(tagged).widens, "A tagged chat allow widens only through the confirm")

        let pinned: [String: NativeJSONValue] = ["domain": .array([.string("light")]), "area_id": .string("Porch")]
        guard let text = NativeServiceConditions.rule(binding: binding, pinned: pinned, free: ["name", "brightness_pct"]),
              let narrow = NativeRuleTarget.make(.conditions, text) else { throw NativeToolError.failed("The fixture conditions build") }
        let conditional = record(.allow, tool: "mcp_set", target: narrow, statement: "Something stale")
        let expected = "Always allow set_widget in Fixture hub when Area id is Porch, Domain is light, with any Brightness pct or Name, everywhere"
        try require(row(conditional).line.plain(name: nil) == expected, "A conditional row is built from its record: \(row(conditional).line.plain(name: nil))")
        try require(!row(conditional).line.plain(name: nil).contains(binding) && !row(conditional).line.plain(name: nil).contains("Something stale"),
                    "A conditional row shows no binding and not the stored sentence")
        let one = NativeServiceConditions.rule(binding: binding, pinned: ["level": .number(3)], free: ["mode"]).flatMap { NativeRuleTarget.make(.conditions, $0) }
        try require(RuleRows.sentence(record(.allow, tool: "mcp_set", target: one), tools: places.tools)
                        == "Always allow set_widget in Fixture hub when Level is 3, with any Mode", "A whole number shows without a decimal point")
        try require(RuleRows.shownValue(.array([.string("light"), .string("lock")])) == "light and lock" && RuleRows.shownValue(.bool(true)) == "true"
                    && RuleRows.shownValue(.null) == RuleRows.emptyValue && RuleRows.shownValue(.number(2.5)) == "2.5",
                    "Values read plainly")
        let long = RuleRows.shownValue(.string(String(repeating: "a", count: 200)))
        try require(long.count == RuleRows.shownValueLimit && long.hasSuffix("..."), "A long value is shortened")
        try require(RuleRows.argumentName("brightness_pct") == "Brightness pct" && RuleRows.argumentName("Name") == "Name", "Argument names are the server's")

        var gone = record(.forbid, tool: "mcp_gone", statement: "Never allow it")
        gone.target = try tag(binding)
        try require(row(gone).line.plain(name: nil) == "Never allow \(RuleRows.goneService), everywhere", "A rule whose service can't be named says so")
        let named = record(.forbid, tool: "mcp_gone", statement: "Never allow: set_widget in Fixture hub")
        try require(row(named).line.plain(name: nil) == "Never allow set_widget in Fixture hub, everywhere", "A rule with its saved name keeps it")
        let send = record(.forbid, tool: "mcp_gone", target: NativeRuleTarget.make(.recipient, "ana@fixture.example"), action: .networkSends,
                          statement: "Never")
        try require(RuleRows.sentence(send, tools: places.tools).hasSuffix(RuleRows.goneTool), "A send through a missing tool keeps its wording")
        let copy = RuleRows.screenStrings([row(conditional), row(gone), row(tagged)], name: nil)
        for word in SettingsPlainWordsSelftest.banned {
            try require(copy.allSatisfy { !$0.lowercased().contains(word) }, "Row copy never says \(word)")
        }
        try require(IntegrationsText.fixed.contains(IntegrationsText.addressNote)
                    && IntegrationsText.fixed.contains(IntegrationsText.removeQuestion("Fixture hub")), "The new lines are in the copy sweep")
        try require(IntegrationsText.addressNote == "Changing the address removes its saved permissions and rules."
                    && IntegrationsText.removeQuestion("Fixture hub").hasSuffix("Its saved permissions and rules are removed too."),
                    "The address note and the Remove question say rules go too")
    }

    static func offerRecords() throws {
        let service = NativeServiceTool(tool: "set_widget", service: "Fixture hub", detail: "Fixture set_widget")
        let subject = RuleOfferSubject.tool(id: "mcp_set", service: service)
        let binding = ServiceRulesSelftest.binding
        let here = RuleOffer.record(subject, conversationID: "c", binding: binding, now: start)
        let wide = RuleOffer.record(subject, conversationID: "c", everywhere: true, binding: binding, now: start)
        try require(here.target == (try tag(binding)) && wide.target == (try tag(binding)), "The offer's records carry the binding")
        let unknown = RuleOffer.record(subject, conversationID: "c", now: start)
        try require(unknown.target == nil, "A record built without a binding has no tag")
        try require(RuleOffer.record(.fileEdits, conversationID: "c").target == nil, "An offer for a kind of action carries no tag")
        var older = unknown
        older.status = .active
        try require(RuleOffer.same(older, here) && RuleOffer.same(here, older), "An untagged and a tagged offer record are the same rule")
        var other = here
        other.toolID = "mcp_other"
        try require(!RuleOffer.same(other, here), "A record for another tool is not the same")
        try require(RuleOffer.settled(subject, records: [here], conversationID: "c") && RuleOffer.settled(subject, records: [unknown], conversationID: "c"),
                    "A tagged or untagged rule both settle the offer")
    }

    static func lifecycle() async throws {
        let hubTools = [ServiceRulesSelftest.tool("peek_widget", readOnly: true), ServiceRulesSelftest.tool("set_widget", readOnly: false),
                        ServiceRulesSelftest.tool("clear_widget", readOnly: false)]
        let relayTools = [ServiceRulesSelftest.tool("relay_widget", readOnly: false)]
        let hubConnection = NativeMCPChangesConnection(hubTools)
        let relayConnection = NativeMCPChangesConnection(relayTools)
        let disk = NativeMCPInstallSelftest.Disk()
        disk.contents = ["native_mcp_servers": [hubRow(), relayRow()]]
        let (configured, failure) = NativeMCPServerConfiguration.load(disk.contents)
        guard failure == nil, configured.count == 2 else { throw NativeToolError.failed("The fixture services load") }
        let hub = configured[0]
        let relay = configured[1]
        let setID = hub.toolID("set_widget")
        let clearID = hub.toolID("clear_widget")
        let relayToolID = relay.toolID("relay_widget")
        let enabled: Set<String> = [hub.toolID("peek_widget"), setID, clearID, relayToolID]
        let keys = NativeCredentialFixtureStore()
        let manager = NativeMCPManager(servers: configured, enabled: enabled, authenticatedFactory: { server, _ in
            server.id == relayID ? relayConnection : hubConnection
        }, tokens: keys)
        let repository = try LocalChatRepository(inMemory: true)
        let records = NativeRuleRecordStore(database: repository.database, now: { start })
        let never = try records.add(record(.forbid, tool: setID))
        let off = try records.add(record(.allow, tool: clearID))
        _ = try records.disable(id: off.id)
        let relayRule = try records.add(record(.allow, tool: relayToolID, statement: "Always allow: relay_widget in Fixture relay"))
        let gone = try records.add(record(.forbid, tool: setID, scope: .conversation("gone")))
        _ = try records.revoke(id: gone.id)
        let send = try records.add(record(.forbid, tool: nil, target: NativeRuleTarget.make(.recipient, "ana@fixture.example"), action: .networkSends,
                                          statement: "Never send to ana"))

        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, nativeMCP: manager, artifactPersistenceEnabled: false)
        func saved(_ id: String) -> NativeRuleRecord? { store.ruleRecords.first { $0.id == id } }
        let hubTag = try tag(hub.binding)
        let relayTag = try tag(relay.binding)
        try require(saved(never.id)?.target == hubTag && saved(off.id)?.target == hubTag,
                    "At launch rules for a service's declared tools get its binding, a switched-off one too")
        try require(saved(off.id)?.status == .disabled && saved(never.id)?.updatedAt == never.updatedAt, "Tagging changes nothing else")
        try require(saved(relayRule.id)?.target == nil, "A service that reports its tools is tagged only once they are known")
        try require(saved(gone.id)?.target == nil && saved(send.id)?.target == NativeRuleTarget.make(.recipient, "ana@fixture.example"),
                    "A removed rule and a rule for sends are left alone")
        let version = try records.version()
        await manager.connect(relayID)
        try require(manager.servers.first { $0.id == relayID }?.connected == true, "The fixture relay connects")
        try require(saved(relayRule.id)?.target == relayTag, "When the service connects its rules get its binding")
        try require(try records.version() == version, "Tagging leaves the rules version alone, so an approved call isn't stopped")
        let before = store.ruleRecords
        try require(store.tagServiceRules(ChatStore.serviceBindings(manager.servers)) == 0 && store.ruleRecords == before, "Tagging twice changes nothing")

        let config = ConfigStore(credentialStore: keys, readConfiguration: { disk.contents }, nativeMCP: manager, writeConfiguration: { next in
            if disk.failing?(next) == true { throw NativeToolError.failed("Synthetic save failure") }
            disk.contents = next
        })
        store.followServiceRemovals(of: config)
        try require(config.nativeMCPBindings == [hub.binding, relay.binding], "Both services' bindings are configured")
        try require(saved(never.id)?.status == .active && saved(relayRule.id)?.status == .active, "The launch sweep keeps rules of configured services")

        let narrowText = NativeServiceConditions.rule(binding: hub.binding, pinned: ["category": .string("beacon")], free: [])
        guard let narrowTarget = narrowText.flatMap({ NativeRuleTarget.make(.conditions, $0) }),
              let narrow = store.addRuleRecord(record(.allow, tool: setID, target: narrowTarget)),
              let untagged = store.addRuleRecord(record(.allow, tool: hub.toolID("late_widget"))),
              let toolOnly = store.addRuleRecord(record(.forbid, tool: clearID, action: nil, statement: "Never use it")) else {
            throw NativeToolError.failed("The extra hub rules save")
        }
        try require(store.tagServiceRules(ChatStore.serviceBindings(manager.servers)) == 0, "A tool the service doesn't list stays untagged")

        var renamed = config.nativeMCPServerRows.first { ($0["id"] as? String) == hubID } ?? [:]
        renamed["name"] = "Renamed hub"
        try config.updateNativeMCPServer(renamed)
        var slower = config.nativeMCPServerRows.first { ($0["id"] as? String) == hubID } ?? [:]
        slower["timeout_seconds"] = 15.0
        try config.updateNativeMCPServer(slower)
        let hubRules = [never.id, off.id, narrow.id, toolOnly.id]
        try require(hubRules.allSatisfy { saved($0)?.status != .revoked }, "A name change or another saved change keeps the rules")

        disk.failing = { _ in true }
        var moved = config.nativeMCPServerRows.first { ($0["id"] as? String) == hubID } ?? [:]
        moved["url"] = "https://fixture-hub.example/other"
        var refused = false
        do { try config.updateNativeMCPServer(moved) } catch { refused = true }
        try require(refused && hubRules.allSatisfy { saved($0)?.status != .revoked }, "A failed save leaves the rules alone")
        disk.failing = nil

        try config.updateNativeMCPServer(moved)
        try require(hubRules.allSatisfy { saved($0)?.status == .revoked }, "Changing the address removes that service's rules, tagged, conditional and by tool")
        try require(saved(untagged.id)?.status == .active, "An untagged rule for a tool the service never listed can't be found and stays")
        try require(saved(relayRule.id)?.status == .active && saved(send.id)?.status == .active, "Another service's rules and other rules stay")
        try require(!store.ruleRows().contains { hubRules.contains($0.id) }, "Removed rules show nowhere afterwards")

        let movedHub = NativeMCPServerConfiguration.load(["native_mcp_servers": [moved]]).0[0]
        guard let fresh = store.addRuleRecord(record(.forbid, tool: movedHub.toolID("set_widget"), target: try tag(movedHub.binding))) else {
            throw NativeToolError.failed("A rule for the new address saves")
        }
        try config.removeNativeMCPServer(id: relayID)
        try require(saved(relayRule.id)?.status == .revoked, "Removing a service removes its rules")
        try require(saved(fresh.id)?.status == .active, "Removing one service leaves another's rules")

        config.nativeMCPServicesLeft = nil
        var third = config.nativeMCPServerRows.first { ($0["id"] as? String) == hubID } ?? [:]
        third["url"] = "https://fixture-hub.example/third"
        try config.updateNativeMCPServer(third)
        try require(saved(fresh.id)?.status == .active, "With the hook missing, as after a crash, the rule is still there")
        let thirdHub = NativeMCPServerConfiguration.load(["native_mcp_servers": [third]]).0[0]
        guard let current = store.addRuleRecord(record(.forbid, tool: thirdHub.toolID("set_widget"), target: try tag(thirdHub.binding))) else {
            throw NativeToolError.failed("A rule for the current address saves")
        }
        func relaunch() -> ConfigStore {
            ConfigStore(credentialStore: keys, readConfiguration: { disk.contents },
                        nativeMCP: NativeMCPManager(servers: [], tokens: keys), writeConfiguration: { disk.contents = $0 })
        }
        let relaunched = relaunch()
        try require(relaunched.nativeMCPBindings == [thirdHub.binding], "After relaunch the one configured service gives its binding")
        store.followServiceRemovals(of: relaunched)
        try require(saved(fresh.id)?.status == .revoked, "The launch sweep removes a rule tagged for a binding that isn't configured")
        try require(saved(current.id)?.status == .active, "The launch sweep keeps a rule tagged for the configured service")
        try require(saved(untagged.id)?.status == .active && saved(send.id)?.status == .active, "The sweep leaves untagged rules and other rules alone")

        relaunched.nativeMCPServicesLeft = nil
        try relaunched.removeNativeMCPServer(id: hubID)
        let emptied = relaunch()
        try require(emptied.nativeMCPBindings == nil, "With no service configured there is nothing to sweep by")
        store.followServiceRemovals(of: emptied)
        emptied.nativeMCPServicesLeft?(NativeMCPDepartures(services: [], sweep: true))
        try require(saved(current.id)?.status == .active, "An empty service list never sweeps a saved rule")

        let lockedRow: [String: Any] = ["id": "2c3d4e5f-6a7b-4c8d-9e0f-1a2b3c4d5e6f", "name": "Fixture vault", "url": "https://fixture-vault.example",
                                        NativeMCPAddressBook.marker: true]
        try require(ConfigStore.nativeMCPBindings([hubRow(), lockedRow]) == nil, "With an address that couldn't be read, the sweep doesn't run")
        try require(ConfigStore.nativeMCPBindings([hubRow(), ["id": "bad"]]) == nil, "With a service that can't be read, the sweep doesn't run")
        try require(ConfigStore.nativeMCPBindings([hubRow()]) == [hub.binding], "A readable list gives its bindings")
        try require(ConfigStore.nativeMCPBindings([]) == nil, "An empty list gives nothing to sweep by")
    }

    static func unreadSettings() throws {
        let repository = try LocalChatRepository(inMemory: true)
        let records = NativeRuleRecordStore(database: repository.database, now: { start })
        let tagged = try records.add(record(.forbid, tool: "mcp_fixture_set", target: try tag(ServiceRulesSelftest.binding)))
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, artifactPersistenceEnabled: false)
        let keys = NativeCredentialFixtureStore()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("service-rules-settings-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let broken = directory.appendingPathComponent("broken.json")
        try Data("{\"native_mcp_servers\": [".utf8).write(to: broken)
        let missing = directory.appendingPathComponent("missing.json")
        let sources: [(() -> [String: Any], String)] = [
            ({ ConfigFile.read(at: broken) }, "that can't be parsed"),
            ({ ConfigFile.read(at: missing) }, "that are missing"),
            ({ ["fixture_key": "kept"] }, "without a service list"),
        ]
        for (read, name) in sources {
            let config = ConfigStore(credentialStore: keys, readConfiguration: read, nativeMCP: NativeMCPManager(servers: [], tokens: keys),
                                     writeConfiguration: { _ in })
            try require(config.nativeMCPBindings == nil, "Settings \(name) give no list to sweep by")
            store.followServiceRemovals(of: config)
            config.nativeMCPServicesLeft?(NativeMCPDepartures(services: [], sweep: true))
            try require(store.ruleRecords.first { $0.id == tagged.id }?.status == .active, "Settings \(name) sweep nothing")
        }
        let empty = ConfigStore(credentialStore: keys, readConfiguration: { ["native_mcp_servers": [[String: Any]]()] },
                                nativeMCP: NativeMCPManager(servers: [], tokens: keys), writeConfiguration: { _ in })
        try require(empty.nativeMCPBindings == nil, "A list that was read and is empty is never trusted")
        store.followServiceRemovals(of: empty)
        empty.nativeMCPServicesLeft?(NativeMCPDepartures(services: [], sweep: true))
        try require(store.ruleRecords.first { $0.id == tagged.id }?.status == .active, "An empty list sweeps nothing")
    }

    static func lockedAddresses() throws {
        let vaultID = "2c3d4e5f-6a7b-4c8d-9e0f-1a2b3c4d5e6f"
        let cellarID = "3d4e5f6a-7b8c-4d9e-8f0a-1b2c3d4e5f6a"
        func locked(_ id: String, _ host: String) -> [String: Any] {
            ["id": id, "name": "Fixture " + host, "url": "https://" + host + ".example", "act_tools": ["set_widget"], NativeMCPAddressBook.marker: true]
        }
        let vaultRow = locked(vaultID, "vault")
        let cellarRow = locked(cellarID, "cellar")
        let (hubOnly, _) = NativeMCPServerConfiguration.load(["native_mcp_servers": [hubRow()]])
        let hubBinding = hubOnly[0].binding
        let removedLocked = ConfigStore.nativeMCPDepartures([hubRow(), vaultRow], leaving: hubOnly) { _ in [] }
        try require(removedLocked.services.isEmpty && removedLocked.sweep, "Removing a service whose address can't be read owes a sweep")
        let movedLocked = ConfigStore.nativeMCPDepartures([hubRow(), vaultRow], leaving: NativeMCPServerConfiguration.load(
            ["native_mcp_servers": [hubRow(), ["id": vaultID, "name": "Fixture vault", "url": "https://vault.example/new", "act_tools": ["set_widget"]]]]).0) { _ in [] }
        try require(movedLocked.services.isEmpty && movedLocked.sweep, "Changing an address that can't be read owes a sweep")
        let lockedOnly = NativeMCPServerConfiguration.load(["native_mcp_servers": [vaultRow]]).0
        let removedHub = ConfigStore.nativeMCPDepartures([hubRow(), vaultRow], leaving: lockedOnly) { _ in ["mcp_hub_tool"] }
        try require(removedHub.services == [NativeMCPDeparture(binding: hubBinding, toolIDs: ["mcp_hub_tool"])] && !removedHub.sweep,
                    "Removing a readable service lists it and owes nothing")
        let all = NativeMCPServerConfiguration.load(["native_mcp_servers": [hubRow(), vaultRow]]).0
        try require(ConfigStore.nativeMCPDepartures([hubRow(), vaultRow], leaving: all) { _ in [] }.isEmpty, "Nothing leaving owes nothing")

        let keys = NativeCredentialFixtureStore()
        let disk = NativeMCPInstallSelftest.Disk()
        disk.contents = ["native_mcp_servers": [hubRow(), vaultRow, cellarRow]]
        let configured = NativeMCPServerConfiguration.load(disk.contents).0
        let config = ConfigStore(credentialStore: keys, readConfiguration: { disk.contents }, nativeMCP: NativeMCPManager(servers: configured, tokens: keys),
                                 writeConfiguration: { disk.contents = $0 })
        try require(config.nativeMCPBindings == nil, "With addresses that can't be read there is no list to sweep by")
        let vaultReal = NativeMCPStandingPermission.binding(id: vaultID, endpoint: URL(string: "https://vault.example/mcp")!)
        let cellarAddress = "https://cellar.example/mcp"
        let cellarReal = NativeMCPStandingPermission.binding(id: cellarID, endpoint: URL(string: cellarAddress)!)
        let repository = try LocalChatRepository(inMemory: true)
        let records = NativeRuleRecordStore(database: repository.database, now: { start })
        let vaultRule = try records.add(record(.forbid, tool: "mcp_vault_set", target: try tag(vaultReal)))
        let cellarRule = try records.add(record(.forbid, tool: "mcp_cellar_set", target: try tag(cellarReal)))
        let hubRule = try records.add(record(.forbid, tool: "mcp_hub_set", target: try tag(hubBinding)))
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, artifactPersistenceEnabled: false)
        func status(_ id: String) -> NativeRuleStatus? { store.ruleRecords.first { $0.id == id }?.status }
        store.followServiceRemovals(of: config)
        try require([vaultRule, cellarRule, hubRule].allSatisfy { status($0.id) == .active }, "The launch sweep waits while addresses can't be read")
        try config.removeNativeMCPServer(id: vaultID)
        try require(status(vaultRule.id) == .active, "While another address can't be read, the owed sweep waits")
        keys.values[NativeMCPAddressBook.account(cellarID)] = cellarAddress
        try require(config.unlockNativeMCP(cellarID), "The second address becomes readable")
        try require(status(vaultRule.id) == .revoked, "Once every address can be read, the owed sweep removes the gone service's rules")
        try require(status(cellarRule.id) == .active && status(hubRule.id) == .active, "The sweep keeps rules of services still there")

        var readable = config.nativeMCPServerRows.first { ($0["id"] as? String) == cellarID } ?? [:]
        readable["name"] = "Fixture cellar renamed"
        try config.updateNativeMCPServer(readable)
        try require(status(cellarRule.id) == .active, "A name change keeps the rules once the address is readable")

        let lonelyDisk = NativeMCPInstallSelftest.Disk()
        lonelyDisk.contents = ["native_mcp_servers": [vaultRow]]
        let lonely = ConfigStore(credentialStore: keys, readConfiguration: { lonelyDisk.contents },
                                 nativeMCP: NativeMCPManager(servers: NativeMCPServerConfiguration.load(lonelyDisk.contents).0, tokens: keys),
                                 writeConfiguration: { lonelyDisk.contents = $0 })
        let lonelyRepository = try LocalChatRepository(inMemory: true)
        let lonelyRecords = NativeRuleRecordStore(database: lonelyRepository.database, now: { start })
        let lonelyRule = try lonelyRecords.add(record(.forbid, tool: "mcp_vault_set", target: try tag(vaultReal)))
        let lonelyStore = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: lonelyRepository, artifactPersistenceEnabled: false)
        lonelyStore.followServiceRemovals(of: lonely)
        try require(lonelyStore.ruleRecords.first { $0.id == lonelyRule.id }?.status == .active, "The launch sweep waits while the address can't be read")
        try lonely.removeNativeMCPServer(id: vaultID)
        try require(lonely.nativeMCPBindings == [], "An empty list this session wrote is trusted")
        try require(lonelyStore.ruleRecords.first { $0.id == lonelyRule.id }?.status == .revoked,
                    "Removing the only service, its address locked, removes its rules in the same session")
    }

    static func unreadAddresses() throws {
        func shown(_ id: String, _ host: String) -> [String: Any] {
            ["id": id, "name": "Fixture " + host, "url": "https://" + host + ".example", "act_tools": ["set_widget"], NativeMCPAddressBook.marker: true]
        }
        func setup(_ rows: [[String: Any]], keys: NativeCredentialFixtureStore, rule binding: String)
            throws -> (ConfigStore, ChatStore, NativeRuleRecord) {
            let disk = NativeMCPInstallSelftest.Disk()
            disk.contents = ["native_mcp_servers": rows]
            let config = ConfigStore(credentialStore: keys, readConfiguration: { disk.contents },
                                     nativeMCP: NativeMCPManager(servers: NativeMCPServerConfiguration.load(disk.contents).0, tokens: keys),
                                     writeConfiguration: { disk.contents = $0 })
            let repository = try LocalChatRepository(inMemory: true)
            let records = NativeRuleRecordStore(database: repository.database, now: { start })
            let rule = try records.add(record(.forbid, tool: "mcp_fixture_set", target: try tag(binding)))
            let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, artifactPersistenceEnabled: false)
            store.followServiceRemovals(of: config)
            return (config, store, rule)
        }
        func status(_ store: ChatStore, _ id: String) -> NativeRuleStatus? { store.ruleRecords.first { $0.id == id }?.status }

        let mismatchKeys = NativeCredentialFixtureStore()
        mismatchKeys.values[NativeMCPAddressBook.account(hubID)] = "https://elsewhere.example/mcp"
        let real = NativeMCPStandingPermission.binding(id: hubID, endpoint: URL(string: hubAddress)!)
        let hubShown: [String: Any] = ["id": hubID, "name": "Fixture hub", "url": "https://fixture-hub.example", "act_tools": ["set_widget"],
                                       NativeMCPAddressBook.marker: true]
        let (mismatched, mismatchStore, mismatchRule) = try setup([hubShown], keys: mismatchKeys, rule: real)
        try require(!NativeMCPAddressBook.unresolved(mismatched.nativeMCPServerRows[0]), "A keychain address for another place loses the mark")
        try require(mismatched.nativeMCPBindings == nil, "An address that didn't match its settings row gives no bindings")
        try require(status(mismatchStore, mismatchRule.id) == .active, "The launch sweep keeps the rule of an address that couldn't be read")
        let departure = ConfigStore.nativeMCPDepartures(mismatched.nativeMCPServerRows, leaving: [], unread: [hubID]) { _ in [] }
        try require(departure.services.isEmpty && departure.sweep, "Removing a service whose address didn't match owes a sweep")

        let cellarID = "3d4e5f6a-7b8c-4d9e-8f0a-1b2c3d4e5f6a"
        let cellarReal = NativeMCPStandingPermission.binding(id: cellarID, endpoint: URL(string: "https://cellar.example/mcp")!)
        let (typedConfig, typedStore, typedRule) = try setup([hubRow(), shown(cellarID, "cellar")], keys: NativeCredentialFixtureStore(), rule: cellarReal)
        try require(typedConfig.nativeMCPBindings == nil && status(typedStore, typedRule.id) == .active, "While the address is locked nothing is swept")
        var typed = typedConfig.nativeMCPServerRows.first { ($0["id"] as? String) == cellarID } ?? [:]
        typed.removeValue(forKey: NativeMCPAddressBook.marker)
        typed["url"] = "https://cellar.example"
        try typedConfig.updateNativeMCPServer(typed)
        try require(status(typedStore, typedRule.id) == .revoked, "Typing the shown origin over a locked address removes the old address's rule")

        let (namedConfig, namedStore, namedRule) = try setup([hubRow(), shown(cellarID, "cellar")], keys: NativeCredentialFixtureStore(), rule: cellarReal)
        var renamed = namedConfig.nativeMCPServerRows.first { ($0["id"] as? String) == cellarID } ?? [:]
        renamed["name"] = "Fixture cellar renamed"
        try namedConfig.updateNativeMCPServer(renamed)
        try require(status(namedStore, namedRule.id) == .active, "A name change on a locked service keeps its rule")
        let lockedOld = [hubRow(), shown(cellarID, "cellar")]
        let lockedNext = NativeMCPServerConfiguration.load(["native_mcp_servers": [hubRow(), renamed]]).0
        try require(ConfigStore.nativeMCPDepartures(lockedOld, leaving: lockedNext) { _ in [] }.isEmpty, "A name change on a locked service owes nothing")
        let typedNext = NativeMCPServerConfiguration.load(["native_mcp_servers": [hubRow(), typed]]).0
        try require(ConfigStore.nativeMCPDepartures(lockedOld, leaving: typedNext) { _ in [] }.sweep, "A typed address over a locked one owes a sweep")
    }
}
