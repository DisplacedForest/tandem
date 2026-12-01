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
        try require(unknown.target == nil, "Without a binding the offer saves untagged as before")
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
        try config.removeNativeMCPServer(id: hubID)
        try require(saved(fresh.id)?.status == .active, "With the hook missing, as after a crash, the rule is still there")
        let relaunched = ConfigStore(credentialStore: keys, readConfiguration: { disk.contents },
                                     nativeMCP: NativeMCPManager(servers: [], tokens: keys), writeConfiguration: { disk.contents = $0 })
        store.followServiceRemovals(of: relaunched)
        try require(relaunched.nativeMCPBindings == [], "Nothing is configured after both removals")
        try require(saved(fresh.id)?.status == .revoked, "The launch sweep removes a rule whose service is gone")
        try require(saved(untagged.id)?.status == .active && saved(send.id)?.status == .active, "The sweep leaves untagged rules and other rules alone")

        let lockedRow: [String: Any] = ["id": "2c3d4e5f-6a7b-4c8d-9e0f-1a2b3c4d5e6f", "name": "Fixture vault", "url": "https://fixture-vault.example",
                                        NativeMCPAddressBook.marker: true]
        try require(ConfigStore.nativeMCPBindings([hubRow(), lockedRow]) == nil, "With an address that couldn't be read, the sweep doesn't run")
        try require(ConfigStore.nativeMCPBindings([hubRow(), ["id": "bad"]]) == nil, "With a service that can't be read, the sweep doesn't run")
        try require(ConfigStore.nativeMCPBindings([hubRow()]) == [hub.binding], "A readable list gives its bindings")
    }
}
