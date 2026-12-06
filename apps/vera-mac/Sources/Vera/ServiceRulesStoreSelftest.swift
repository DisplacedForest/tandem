import Foundation
import GRDB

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
        try departureTable()
        try sweepWithLockedRows()
        try mismatchRelaunched()
        try mismatchThenOrigin()
        try lockedRoundTrip()
        try crashRecovery()
        try recoveryRetry()
        try unavailableRecorder()
        try atomicDeparture()
        try freshRuleAfterDeparture()
        try failedWriteAndClear()
        try resolutionDuringWrite()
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
        try require(row(tagged).line.plain(name: nil) == "Always allow set_widget in Fixture hub, in Evening lights", "A tagged allow row names the tool: \(row(tagged).line.plain(name: nil))")
        var never = record(.forbid, tool: "mcp_set", scope: .conversation("c"))
        never.target = try tag(binding)
        try require(row(never).line.plain(name: nil) == "Never allow set_widget in Fixture hub, in Evening lights", "A tagged never row names the tool")
        try require(row(tagged).confirm == .unnamedTool(service) && row(tagged).widens, "A tagged chat allow widens only through the confirm, asked in plain words")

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
        try require(row(named).line.plain(name: nil) == "Never allow \u{201C}set widget\u{201D} in Fixture hub, everywhere", "A rule with its saved raw name keeps it, quoted in readable words")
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
        let here = RuleOffer.record(subject, conversationID: "c", tag: binding, now: start)
        let wide = RuleOffer.record(subject, conversationID: "c", everywhere: true, tag: binding, now: start)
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
        let hubTag = try tag(hub.ruleTag)
        let relayTag = try tag(relay.ruleTag)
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
        try require(store.tagServiceRules(ChatStore.serviceTags(manager.servers)) == 0 && store.ruleRecords == before, "Tagging twice changes nothing")

        let config = ConfigStore(credentialStore: keys, readConfiguration: { disk.contents }, nativeMCP: manager, writeConfiguration: { next in
            if disk.failing?(next) == true { throw NativeToolError.failed("Synthetic save failure") }
            disk.contents = next
        })
        store.followServiceRemovals(of: config)
        try require(config.nativeMCPServiceIDs == [hubID, relayID], "Both services' ids are configured")
        try require(saved(never.id)?.status == .active && saved(relayRule.id)?.status == .active, "The launch sweep keeps rules of configured services")

        let narrowText = NativeServiceConditions.rule(binding: hub.ruleTag, pinned: ["category": .string("beacon")], free: [])
        guard let narrowTarget = narrowText.flatMap({ NativeRuleTarget.make(.conditions, $0) }),
              let narrow = store.addRuleRecord(record(.allow, tool: setID, target: narrowTarget)),
              let untagged = store.addRuleRecord(record(.allow, tool: hub.toolID("late_widget"))),
              let toolOnly = store.addRuleRecord(record(.forbid, tool: clearID, action: nil, statement: "Never use it")) else {
            throw NativeToolError.failed("The extra hub rules save")
        }
        try require(store.tagServiceRules(ChatStore.serviceTags(manager.servers)) == 0, "A tool the service doesn't list stays untagged")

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
        guard let fresh = store.addRuleRecord(record(.forbid, tool: movedHub.toolID("set_widget"), target: try tag(movedHub.ruleTag))) else {
            throw NativeToolError.failed("A rule for the new address saves")
        }
        try config.removeNativeMCPServer(id: relayID)
        try require(saved(relayRule.id)?.status == .revoked, "Removing a service removes its rules")
        try require(saved(fresh.id)?.status == .active, "Removing one service leaves another's rules")

        let goneID = "4e5f6a7b-8c9d-4e0f-9a1b-2c3d4e5f6a7b"
        guard let orphan = store.addRuleRecord(record(.forbid, tool: "mcp_gone_set",
                                                      target: try tag(NativeServiceRuleTag.make(id: goneID, endpoint: URL(string: relayAddress)!)))) else {
            throw NativeToolError.failed("A rule for a gone service saves")
        }
        func relaunch() -> ConfigStore {
            ConfigStore(credentialStore: keys, readConfiguration: { disk.contents },
                        nativeMCP: NativeMCPManager(servers: [], tokens: keys), writeConfiguration: { disk.contents = $0 })
        }
        let relaunched = relaunch()
        try require(relaunched.nativeMCPServiceIDs == [hubID], "After relaunch the one configured service gives its id")
        store.followServiceRemovals(of: relaunched)
        try require(saved(orphan.id)?.status == .revoked, "The launch sweep removes a rule tagged for a service that isn't configured")
        try require(saved(fresh.id)?.status == .active, "The launch sweep keeps a rule tagged for a configured service")
        try require(saved(untagged.id)?.status == .active && saved(send.id)?.status == .active, "The sweep leaves untagged rules and other rules alone")

        relaunched.nativeMCPServicesLeft = nil
        try relaunched.removeNativeMCPServer(id: hubID)
        try require(saved(fresh.id)?.status == .active, "With the hook missing, as after a crash, the rule is still there")
        let emptied = relaunch()
        try require(emptied.nativeMCPServiceIDs == nil, "With no service configured there is nothing to sweep by")
        store.followServiceRemovals(of: emptied)
        try require(saved(fresh.id)?.status == .active, "An empty service list read at launch never sweeps a saved rule")

        let lockedRow: [String: Any] = ["id": "2c3d4e5f-6a7b-4c8d-9e0f-1a2b3c4d5e6f", "name": "Fixture vault", "url": "https://fixture-vault.example",
                                        NativeMCPAddressBook.marker: true]
        try require(ConfigStore.nativeMCPServiceIDs([hubRow(), lockedRow]) == [hubID, "2c3d4e5f-6a7b-4c8d-9e0f-1a2b3c4d5e6f"],
                    "A locked address still gives its service id")
        try require(ConfigStore.nativeMCPServiceIDs([hubRow(), ["id": "bad"]]) == nil, "With a row that has no usable id, the sweep doesn't run")
        try require(ConfigStore.nativeMCPServiceIDs([hubRow(), ["name": "No id"]]) == nil, "With a row that has no id, the sweep doesn't run")
        try require(ConfigStore.nativeMCPServiceIDs([]) == nil, "An empty list gives nothing to sweep by")
        var upper = hubRow()
        upper["id"] = hubID.uppercased()
        try require(ConfigStore.nativeMCPServiceIDs([upper]) == [hubID], "Ids are compared without case")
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
            try require(config.nativeMCPServiceIDs == nil, "Settings \(name) give no list to sweep by")
            store.followServiceRemovals(of: config)
            try require(store.ruleRecords.first { $0.id == tagged.id }?.status == .active, "Settings \(name) sweep nothing")
        }
        let empty = ConfigStore(credentialStore: keys, readConfiguration: { ["native_mcp_servers": [[String: Any]]()] },
                                nativeMCP: NativeMCPManager(servers: [], tokens: keys), writeConfiguration: { _ in })
        try require(empty.nativeMCPServiceIDs == nil, "A list that was read and is empty is never trusted")
        store.followServiceRemovals(of: empty)
        try require(store.ruleRecords.first { $0.id == tagged.id }?.status == .active, "An empty list sweeps nothing")
    }

    static let vaultID = "2c3d4e5f-6a7b-4c8d-9e0f-1a2b3c4d5e6f"
    static let cellarID = "3d4e5f6a-7b8c-4d9e-8f0a-1b2c3d4e5f6a"

    static func locked(_ id: String, _ host: String, name: String? = nil) -> [String: Any] {
        ["id": id, "name": name ?? "Fixture " + host, "url": "https://" + host + ".example", "act_tools": ["set_widget"], NativeMCPAddressBook.marker: true]
    }

    static func typed(_ row: [String: Any], _ url: String) -> [String: Any] {
        var next = row
        next.removeValue(forKey: NativeMCPAddressBook.marker)
        next["url"] = url
        return next
    }

    static func serviceTag(_ id: String, _ url: String) -> String { NativeServiceRuleTag.make(id: id, endpoint: URL(string: url)!) }

    static func write(_ next: [String: Any], to disk: NativeMCPInstallSelftest.Disk) throws {
        if disk.failing?(next) == true { throw NativeToolError.failed("Synthetic save failure") }
        disk.contents = next
    }

    @MainActor
    final class World {
        let disk: NativeMCPInstallSelftest.Disk
        let keys: NativeCredentialFixtureStore
        var config: ConfigStore
        var store: ChatStore
        let records: NativeRuleRecordStore
        let repository: LocalChatRepository

        init(_ rows: [[String: Any]], keys: NativeCredentialFixtureStore = NativeCredentialFixtureStore(), tags: [String]) throws {
            self.keys = keys
            let disk = NativeMCPInstallSelftest.Disk()
            disk.contents = ["native_mcp_servers": rows]
            self.disk = disk
            let repository = try LocalChatRepository(inMemory: true)
            self.repository = repository
            records = NativeRuleRecordStore(database: repository.database, now: { ServiceRulesStoreSelftest.start })
            for tag in tags {
                _ = try records.add(ServiceRulesStoreSelftest.record(.forbid, tool: "mcp_" + tag.prefix(8), target: try ServiceRulesStoreSelftest.tag(tag)))
            }
            config = ConfigStore(credentialStore: keys, readConfiguration: { disk.contents },
                                 nativeMCP: NativeMCPManager(servers: NativeMCPServerConfiguration.load(disk.contents).0, tokens: keys),
                                 writeConfiguration: { next in try ServiceRulesStoreSelftest.write(next, to: disk) })
            store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, artifactPersistenceEnabled: false)
            store.followServiceRemovals(of: config)
        }

        func status(_ tag: String) -> NativeRuleStatus? {
            store.ruleRecords.first { $0.target?.value == tag }?.status
        }

        func row(_ id: String) -> [String: Any] {
            config.nativeMCPServerRows.first { ($0["id"] as? String) == id } ?? [:]
        }

        func add(_ tag: String) throws {
            guard store.addRuleRecord(ServiceRulesStoreSelftest.record(.forbid, tool: "mcp_" + tag.prefix(8), target: try ServiceRulesStoreSelftest.tag(tag))) != nil else {
                throw NativeToolError.failed("The fixture rule saves")
            }
        }

        func restart() {
            let disk = disk
            config = ConfigStore(credentialStore: keys, readConfiguration: { disk.contents },
                                 nativeMCP: NativeMCPManager(servers: NativeMCPServerConfiguration.load(disk.contents).0, tokens: keys),
                                 writeConfiguration: { next in try ServiceRulesStoreSelftest.write(next, to: disk) })
            store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, artifactPersistenceEnabled: false)
            store.followServiceRemovals(of: config)
        }

        func relaunch() -> ConfigStore {
            let disk = disk
            let next = ConfigStore(credentialStore: keys, readConfiguration: { disk.contents },
                                   nativeMCP: NativeMCPManager(servers: [], tokens: keys), writeConfiguration: { next in try ServiceRulesStoreSelftest.write(next, to: disk) })
            store.followServiceRemovals(of: next)
            return next
        }
    }

    static func departureTable() throws {
        let vault = locked(vaultID, "vault")
        let old = [hubRow(), vault]
        func departures(_ next: [[String: Any]]) -> [NativeMCPDeparture] {
            let servers = NativeMCPServerConfiguration.load(["native_mcp_servers": next]).0
            return ConfigStore.nativeMCPDepartures(old, leaving: servers) { $0 == hubID ? ["mcp_hub_old"] : ["mcp_vault_old"] }
        }
        let movedHub = hubRow(url: "https://fixture-hub.example/other")
        let movedHubTools = NativeMCPServerConfiguration.load(["native_mcp_servers": [movedHub]]).0[0].declaredToolIDs
        let typedVault = typed(vault, "https://vault.example/new")
        let typedVaultTools = NativeMCPServerConfiguration.load(["native_mcp_servers": [typedVault]]).0[0].declaredToolIDs
        let originVault = typed(vault, "https://vault.example")
        let originVaultTools = NativeMCPServerConfiguration.load(["native_mcp_servers": [originVault]]).0[0].declaredToolIDs
        let rows: [([[String: Any]], [NativeMCPDeparture], String)] = [
            ([vault], [NativeMCPDeparture(serviceID: hubID, toolIDs: ["mcp_hub_old"])], "A readable service removed departs with its tools"),
            ([hubRow()], [NativeMCPDeparture(serviceID: vaultID, toolIDs: [])], "A locked service removed departs, with no tools to name"),
            ([hubRow(), typedVault], [NativeMCPDeparture(serviceID: vaultID, toolIDs: typedVaultTools)], "A locked address replaced by a typed one departs"),
            ([hubRow(), originVault], [NativeMCPDeparture(serviceID: vaultID, toolIDs: originVaultTools)],
             "Typing the shown origin over a locked address departs"),
            ([hubRow(), locked(vaultID, "vault", name: "Renamed vault")], [], "A locked service that stays locked doesn't depart"),
            ([movedHub, vault], [NativeMCPDeparture(serviceID: hubID, toolIDs: Set(["mcp_hub_old"]).union(movedHubTools))],
             "A readable service at a new address departs with its old and new tools"),
            ([hubRow(name: "Renamed hub"), vault], [], "A readable service at the same address doesn't depart"),
            (old, [], "Nothing changed, nothing departs"),
        ]
        for (next, expected, name) in rows {
            try require(departures(next) == expected, name + ": \(departures(next))")
        }
        var upper = hubRow()
        upper["id"] = hubID.uppercased()
        try require(departures([upper, vault]).isEmpty, "An id that differs only by case is the same service")
        let otherService = record(.forbid, tool: "mcp_hub_old", target: try tag(serviceTag(vaultID, "https://vault.example/mcp")))
        let untaggedHub = record(.forbid, tool: "mcp_hub_old")
        let olderAddress = record(.forbid, tool: "mcp_elsewhere", target: try tag(serviceTag(hubID, "https://fixture-hub.example/older")))
        let send = record(.forbid, tool: "mcp_hub_old", target: NativeRuleTarget.make(.recipient, "ana@fixture.example"), action: .networkSends,
                          statement: "Never send")
        let gone = ChatStore.departed([otherService, untaggedHub, olderAddress, send], [NativeMCPDeparture(serviceID: hubID, toolIDs: ["mcp_hub_old"])])
        try require(Set(gone) == [untaggedHub.id, olderAddress.id],
                    "A departure removes the service's rules for any address and untagged rules by tool, never another service's or a send")
    }

    static func sweepWithLockedRows() throws {
        let hubTag = serviceTag(hubID, hubAddress)
        let vaultTag = serviceTag(vaultID, "https://vault.example/mcp")
        let vaultOther = serviceTag(vaultID, "https://vault.example/older")
        let goneTag = serviceTag("4e5f6a7b-8c9d-4e0f-9a1b-2c3d4e5f6a7b", hubAddress)
        let world = try World([hubRow(), locked(vaultID, "vault")], tags: [hubTag, vaultTag, vaultOther, goneTag])
        try require(world.config.nativeMCPServiceIDs == [hubID, vaultID], "Ids come from the rows even while an address is locked")
        try require(world.status(goneTag) == .revoked, "The launch sweep removes a rule for a service that's gone, with a locked row present")
        try require(world.status(hubTag) == .active && world.status(vaultTag) == .active && world.status(vaultOther) == .active,
                    "The launch sweep keeps every rule of a configured service, whatever address it was saved for")
    }

    static func mismatchRelaunched() throws {
        let keys = NativeCredentialFixtureStore()
        keys.values[NativeMCPAddressBook.account(hubID)] = "https://elsewhere.example/mcp"
        let shown: [String: Any] = ["id": hubID, "name": "Fixture hub", "url": "https://fixture-hub.example", "act_tools": ["set_widget"],
                                    NativeMCPAddressBook.marker: true]
        let real = serviceTag(hubID, hubAddress)
        let world = try World([shown], keys: keys, tags: [real])
        try require(!NativeMCPAddressBook.unresolved(world.row(hubID)), "The mismatch path ran: the row lost its mark")
        try require(world.status(real) == .active, "The launch sweep keeps the rule while the address didn't match")
        var persisted = shown
        persisted.removeValue(forKey: NativeMCPAddressBook.marker)
        world.disk.contents = ["native_mcp_servers": [persisted]]
        let relaunched = world.relaunch()
        try require(relaunched.nativeMCPServiceIDs == [hubID], "The relaunched list still names the service")
        try require(world.status(real) == .active, "Relaunched with the mark gone, the sweep still keeps the rule")
    }

    static func mismatchThenOrigin() throws {
        let keys = NativeCredentialFixtureStore()
        keys.values[NativeMCPAddressBook.account(hubID)] = "https://elsewhere.example/mcp"
        let shown: [String: Any] = ["id": hubID, "name": "Fixture hub", "url": "https://fixture-hub.example", "act_tools": ["set_widget"],
                                    NativeMCPAddressBook.marker: true]
        let real = serviceTag(hubID, hubAddress)
        let world = try World([shown], keys: keys, tags: [real])
        try world.config.updateNativeMCPServer(typed(world.row(hubID), "https://fixture-hub.example"))
        let origin = NativeMCPServerConfiguration.load(["native_mcp_servers": [world.row(hubID)]]).0[0]
        let query = NativeRuleQuery(action: .serviceChanges, toolID: "mcp_" + real.prefix(8),
                                    subjects: [NativeRuleTarget.serviceSubject(tag: origin.ruleTag, arguments: [:])])
        let held = world.store.ruleRecords.first { $0.target?.value == real }
        try require(held.map { !$0.matches(query, at: start) } == true, "After typing the shown origin, the old address's rule can't match")
        try world.config.updateNativeMCPServer(typed(world.row(hubID), hubAddress))
        try require(world.status(real) == .revoked, "Typing the real address back removes every rule the service had")
    }

    static func lockedRoundTrip() throws {
        let vaultReal = serviceTag(vaultID, "https://vault.example/mcp")
        let cellarReal = serviceTag(cellarID, "https://cellar.example/mcp")
        let world = try World([locked(vaultID, "vault"), locked(cellarID, "cellar")], tags: [vaultReal, cellarReal])
        try world.config.updateNativeMCPServer(typed(world.row(vaultID), "https://vault.example/new"))
        try require(world.status(vaultReal) == .revoked, "A locked address changed while another is locked removes its rules at once")
        let vaultNew = serviceTag(vaultID, "https://vault.example/new")
        try world.add(vaultNew)
        try world.config.updateNativeMCPServer(typed(world.row(vaultID), "https://vault.example/mcp"))
        try require(world.status(vaultNew) == .revoked, "Changing back removes the rules of the address in between")
        try require(world.store.ruleRecords.filter { $0.target?.value == vaultReal }.allSatisfy { $0.status == .revoked },
                    "The original address's rule stays removed")
        var renamed = world.row(cellarID)
        renamed["name"] = "Fixture cellar renamed"
        try world.config.updateNativeMCPServer(renamed)
        try require(world.status(cellarReal) == .active, "A name change on a locked service keeps its rules")
        try world.config.removeNativeMCPServer(id: cellarID)
        try require(world.status(cellarReal) == .revoked, "Removing a locked service removes its rules in the same session")
    }

    static func crashRecovery() throws {
        let origin = "https://fixture-hub.example"
        let bare = hubRow(url: origin)
        let bareTag = serviceTag(hubID, origin)
        let relayTag = serviceTag(relayID, relayAddress)
        let world = try World([bare, relayRow()], tags: [bareTag, relayTag])
        let bareTool = NativeMCPServerConfiguration.load(["native_mcp_servers": [bare]]).0[0].toolID("set_widget")
        guard let byTool = world.store.addRuleRecord(record(.forbid, tool: bareTool, action: nil, statement: "Never use it")) else {
            throw NativeToolError.failed("The untagged fixture rule saves")
        }
        world.config.nativeMCPServicesLeft = nil
        try world.config.updateNativeMCPServer(hubRow(url: hubAddress))
        try require(world.status(bareTag) == .active, "With the hook missing, as after a crash, the rule is still there")
        try require(try world.records.leaving() == [hubID], "The service is recorded as leaving before the settings are written")
        world.keys.values[NativeMCPAddressBook.account(hubID)] = "https://elsewhere.example/mcp"
        world.restart()
        try require(!NativeMCPAddressBook.unresolved(world.row(hubID)) && (world.row(hubID)["url"] as? String) == origin,
                    "After relaunch the address falls back to the bare origin, unlocked")
        try require(world.status(bareTag) == .revoked, "Launch recovery removes the rule the interrupted change owed")
        try require(world.store.ruleRecords.first { $0.id == byTool.id }?.status == .revoked,
                    "Launch recovery also removes an untagged rule for the old address's tools")
        try require(world.status(relayTag) == .active, "Launch recovery leaves another service's rules")
        try require(try world.records.leaving().isEmpty, "Recovery clears the record")
        try world.config.updateNativeMCPServer(typed(world.row(hubID), origin))
        let live = NativeMCPServerConfiguration.load(["native_mcp_servers": [world.row(hubID)]]).0[0]
        let query = NativeRuleQuery(action: .serviceChanges, toolID: "mcp_" + bareTag.prefix(8),
                                    subjects: [NativeRuleTarget.serviceSubject(tag: live.ruleTag, arguments: [:])])
        let active = world.store.ruleRecords.filter { $0.status == .active }
        try require(live.ruleTag == bareTag && NativeRuleMatcher.resolve(active, query: query, context: nil, at: start, honoringLimitedUse: true) == nil,
                    "Typing the shown origin and connecting finds no rule to match")

        let lostTag = serviceTag(hubID, hubAddress)
        let lost = try World([hubRow(), relayRow()], tags: [lostTag, relayTag])
        _ = try lost.config.nativeMCPServicesLeaving?([NativeMCPDeparture(serviceID: hubID, toolIDs: [])])
        lost.restart()
        try require(lost.status(lostTag) == .revoked && lost.config.nativeMCPServiceIDs == [hubID, relayID],
                    "A crash between the record and the write loses the rule, and the service asks again")
        try require(lost.status(relayTag) == .active, "That recovery leaves another service's rules")

        let failing = try World([hubRow(), relayRow()], tags: [lostTag])
        failing.disk.failing = { _ in true }
        var refused = false
        do { try failing.config.updateNativeMCPServer(hubRow(url: "https://fixture-hub.example/other")) } catch { refused = true }
        try require(refused && (try failing.records.leaving()).isEmpty, "A failed write clears the record")
        try require(failing.status(lostTag) == .active, "A failed write keeps the rule")
        _ = try failing.records.markLeaving([NativeMCPDeparture(serviceID: relayID, toolIDs: [])])
        refused = false
        do { try failing.config.removeNativeMCPServer(id: relayID) } catch { refused = true }
        try require(refused && (try failing.records.leaving()).isEmpty, "An earlier departure is recovered before recording the next change")
        failing.disk.failing = nil

        let second = serviceTag(hubID, "https://fixture-hub.example/second")
        let quick = try World([hubRow(), relayRow()], tags: [lostTag])
        try quick.config.updateNativeMCPServer(hubRow(url: "https://fixture-hub.example/second"))
        try quick.add(second)
        try quick.config.updateNativeMCPServer(hubRow(url: hubAddress))
        try require(quick.status(lostTag) == .revoked && quick.status(second) == .revoked && (try quick.records.leaving()).isEmpty,
                    "Two changes in a row each remove the service's rules and leave no record")
    }

    static func allow(_ world: World, address: String = hubAddress) throws -> NativeRuleRecord {
        let binding = serviceTag(hubID, address)
        let target = try tag(binding)
        let rule = record(.allow, tool: "mcp_set_widget", target: target)
        guard let saved = world.store.addRuleRecord(rule) else {
            throw NativeToolError.failed("The fixture allow saves")
        }
        return saved
    }

    static func decision(_ world: World, rule: NativeRuleRecord) -> NativeRuleDecision {
        let resolver = world.store.nativeRuleSource.resolver(for: "fixture", requestText: "")
        let targets = NativeRuleTarget.serviceSubject(tag: rule.serviceTag ?? "", arguments: [:])
        return resolver.tool(rule.toolID, targets: targets).decision(for: .serviceChanges)
    }

    static func sql(_ world: World, _ statement: String) throws {
        try world.repository.database.write { db in try db.execute(sql: statement) }
    }

    static let refuseClear = """
        CREATE TRIGGER refuse_departure_clear BEFORE DELETE ON native_service_rule_departures
        BEGIN SELECT RAISE(ABORT, 'Synthetic clear failure'); END
        """

    static func recoveryRetry() throws {
        let failures = [
            ("ALTER TABLE native_service_rule_departures RENAME TO held_departures",
             "ALTER TABLE held_departures RENAME TO native_service_rule_departures", "Reading departures"),
            ("ALTER TABLE native_rule_records RENAME TO held_rules",
             "ALTER TABLE held_rules RENAME TO native_rule_records", "Reading rules"),
            ("""
             CREATE TRIGGER refuse_rule_revoke BEFORE UPDATE OF status ON native_rule_records
             WHEN NEW.status = 'revoked' BEGIN SELECT RAISE(ABORT, 'Synthetic revoke failure'); END
             """, "DROP TRIGGER refuse_rule_revoke", "Revoking rules")
        ]
        for (breakStore, repairStore, name) in failures {
            let world = try World([hubRow()], tags: [])
            let saved = try allow(world)
            try require(decision(world, rule: saved) == .act(.grant), "The tagged allow works before recovery is owed")
            _ = try world.records.markLeaving([NativeMCPDeparture(serviceID: hubID, toolIDs: [])])
            try sql(world, breakStore)
            world.store.recoverDepartedServices()
            let source = world.store.nativeRuleSource
            try require(source.hasFailed && !source.currentRecords.contains { $0.id == saved.id },
                        name + " failing drops the loaded allow")
            try require(decision(world, rule: saved) == .ask, name + " failing cannot authorize the service change")
            try sql(world, repairStore)
            try require(try world.records.leaving() == [hubID], "Failed recovery leaves the departure for retry")
            try require(try world.records.record(id: saved.id)?.status == .active, "Failed recovery leaves the rule stored")
            try require(decision(world, rule: saved) == .ask, "The service still asks after recovery succeeds")
            try require(try world.records.leaving().isEmpty, "Resolving a rule retries the departure after the store recovers")
            try require(try world.records.record(id: saved.id)?.status == .revoked, "The retry revokes the captured allow")
        }

        let world = try World([hubRow()], tags: [])
        let saved = try allow(world)
        _ = try world.records.markLeaving([NativeMCPDeparture(serviceID: hubID, toolIDs: [])])
        try sql(world, refuseClear)
        world.restart()
        try require(world.store.nativeRuleSource.hasFailed, "Failed launch recovery holds back loaded allows")
        try require(decision(world, rule: saved) == .ask, "A failed launch recovery cannot use the tagged allow")
        try sql(world, "DROP TRIGGER refuse_departure_clear")
        try world.config.updateNativeMCPServer(hubRow(name: "Renamed fixture hub"))
        try require(try world.records.leaving().isEmpty, "Saving a service list retries launch recovery")
        try require(try world.records.record(id: saved.id)?.status == .revoked, "The save retry finishes the owed revocation")
    }

    static func unavailableRecorder() throws {
        let message = "The change couldn't be saved, so nothing was changed. Try again."
        let world = try World([hubRow(), relayRow()], tags: [])
        let unavailable = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: nil, artifactPersistenceEnabled: false)
        unavailable.followServiceRemovals(of: world.config)
        var refusal: String?
        do { try world.config.removeNativeMCPServer(id: hubID) }
        catch { refusal = error.localizedDescription }
        try require(refusal == message, "An attached recorder without a rules store refuses removal with the save error")
        try require(world.config.nativeMCPServiceIDs == [hubID, relayID], "A refused removal keeps both services")
        refusal = nil
        do { try world.config.updateNativeMCPServer(hubRow(url: "https://fixture-hub.example/new")) }
        catch { refusal = error.localizedDescription }
        try require(refusal == message, "An attached recorder without a rules store refuses an address change")
        var renamed = world.row(hubID)
        renamed["name"] = "Renamed fixture hub"
        renamed["timeout_seconds"] = 15.0
        try world.config.updateNativeMCPServer(renamed)
        try require(world.row(hubID)["name"] as? String == "Renamed fixture hub",
                    "A name and timeout change needs no departure record")

        let disk = NativeMCPInstallSelftest.Disk()
        disk.contents = ["native_mcp_servers": [hubRow(), relayRow()]]
        let keys = NativeCredentialFixtureStore()
        let config = ConfigStore(credentialStore: keys, readConfiguration: { disk.contents },
                                 nativeMCP: NativeMCPManager(servers: [], tokens: keys),
                                 writeConfiguration: { disk.contents = $0 })
        try config.updateNativeMCPServer(hubRow(url: "https://fixture-hub.example/new"))
        try require(config.nativeMCPServerRows.contains { ($0["url"] as? String) == "https://fixture-hub.example/new" },
                    "A fixture with no attached recorder can change an address")
        try config.removeNativeMCPServer(id: hubID)
        try require(config.nativeMCPServiceIDs == [relayID], "A fixture with no attached recorder can remove a service")

        let blocked = try World([hubRow()], tags: [])
        let saved = try allow(blocked)
        try sql(blocked, """
            CREATE TRIGGER refuse_departure_record BEFORE INSERT ON native_service_rule_departures
            BEGIN SELECT RAISE(ABORT, 'Synthetic recording failure'); END
            """)
        refusal = nil
        do { try blocked.config.removeNativeMCPServer(id: hubID) }
        catch { refusal = error.localizedDescription }
        try require(refusal == message && blocked.config.nativeMCPServiceIDs == [hubID],
                    "A departure that cannot be recorded refuses the settings change")
        try require(try blocked.records.record(id: saved.id)?.status == .active, "A recording failure leaves the rule stored")
        try require(try blocked.records.leaving().isEmpty, "A recording failure leaves no partial departure")
    }

    static func atomicDeparture() throws {
        let world = try World([hubRow()], tags: [])
        let saved = try allow(world)
        let revision = try world.records.version()
        _ = try world.records.markLeaving([NativeMCPDeparture(serviceID: hubID, toolIDs: [])])
        try require(try world.records.confirm(revision: revision, authorizing: [saved.id]) == .stale,
                    "Recording a departure invalidates an earlier authorization")
        let recordedRevision = try world.records.version()
        try sql(world, refuseClear)
        var refused = false
        do { _ = try world.records.finishLeaving() } catch { refused = true }
        try require(refused, "A failed record deletion fails the whole departure transaction")
        try require(try world.records.record(id: saved.id)?.status == .active, "A failed record deletion rolls back revocation")
        try require(try world.records.leaving() == [hubID], "A failed record deletion keeps the departure")
        try require(try world.records.version() == recordedRevision, "A failed departure rolls back the rule revision")
        try sql(world, "DROP TRIGGER refuse_departure_clear")
        try require(try world.records.finishLeaving() == 1, "The departure transaction succeeds after repair")
        try require(try world.records.record(id: saved.id)?.status == .revoked, "The successful transaction revokes the rule")
        try require(try world.records.leaving().isEmpty, "The successful transaction deletes the departure")
    }

    static func freshRuleAfterDeparture() throws {
        let world = try World([hubRow()], tags: [])
        let old = try allow(world)
        let nextAddress = "https://fixture-hub.example/new"
        try sql(world, refuseClear)
        try world.config.updateNativeMCPServer(hubRow(url: nextAddress))
        try require(world.row(hubID)["url"] as? String == nextAddress, "The address change completes despite failed departure cleanup")
        try require(try world.records.leaving() == [hubID], "Failed cleanup leaves the captured departure for retry")
        try require(try world.records.record(id: old.id)?.status == .active, "Failed cleanup rolls back revocation at commit time")
        let fresh = try allow(world, address: nextAddress)
        try require(decision(world, rule: fresh) == .ask, "A fresh saved allow stays held back while recovery fails")
        try sql(world, "DROP TRIGGER refuse_departure_clear")
        world.restart()
        try require(try world.records.record(id: old.id)?.status == .revoked, "Relaunch finishes the old rule's departure")
        try require(try world.records.record(id: fresh.id)?.status == .active, "Relaunch preserves the rule saved after the completed change")
        try require(decision(world, rule: fresh) == .act(.grant), "The new address's saved allow works after relaunch")
        try require(try world.records.leaving().isEmpty, "Relaunch clears the completed departure")
    }

    static func failedWriteAndClear() throws {
        let world = try World([hubRow(), relayRow()], tags: [])
        let saved = try allow(world)
        world.disk.failing = { _ in true }
        try sql(world, refuseClear)
        var refused = false
        do { try world.config.updateNativeMCPServer(hubRow(url: "https://fixture-hub.example/new")) }
        catch { refused = true }
        try require(refused && (world.row(hubID)["url"] as? String) == hubAddress, "A failed settings write keeps the old address")
        try require(try world.records.leaving() == [hubID], "A failed cancellation retains its departure")
        try require(try world.records.record(id: saved.id)?.status == .active, "A failed write and clear leave the rule stored")
        try require(decision(world, rule: saved) == .ask, "A failed cancellation holds the saved allow back")
        try require(try world.records.record(id: saved.id)?.status == .active, "A rule retry cannot revoke a known canceled change")
        world.disk.failing = nil
        var refusal: String?
        do { try world.config.removeNativeMCPServer(id: relayID) }
        catch { refusal = error.localizedDescription }
        try require(refusal == "The change couldn't be saved, so nothing was changed. Try again.",
                    "A failed cancellation refuses another departure")
        try require(try world.records.leaving() == [hubID], "Another departure is not recorded before cancellation succeeds")
        try require(world.config.nativeMCPServiceIDs == [hubID, relayID], "The refused departure keeps both services")
        try sql(world, "DROP TRIGGER refuse_departure_clear")
        try world.config.removeNativeMCPServer(id: relayID)
        try require(try world.records.leaving().isEmpty, "The next change clears the canceled departure first")
        try require(try world.records.record(id: saved.id)?.status == .active, "Successful cancellation keeps the old service's rule")
        world.restart()
        try require(decision(world, rule: saved) == .act(.grant), "The preserved allow works again after relaunch")

        let uncertain = try World([hubRow()], tags: [])
        let previous = try allow(uncertain)
        uncertain.disk.failing = { _ in true }
        try sql(uncertain, refuseClear)
        refused = false
        do { try uncertain.config.removeNativeMCPServer(id: hubID) } catch { refused = true }
        try require(refused, "The interrupted fixture settings write fails")
        try sql(uncertain, "DROP TRIGGER refuse_departure_clear")
        uncertain.restart()
        try require(try uncertain.records.record(id: previous.id)?.status == .revoked,
                    "Relaunch without the cancellation knowledge loses the earlier rule and asks again")
        try require(uncertain.config.nativeMCPServiceIDs == [hubID], "That recovery leaves the unchanged settings alone")
    }

    static func resolutionDuringWrite() throws {
        let world = try World([hubRow()], tags: [])
        let saved = try allow(world)
        let source = world.store.nativeRuleSource
        var seen: [(failed: Bool, status: NativeRuleStatus?)] = []
        var confirmed: [NativeRuleRecordStore.Authorization?] = []
        world.disk.failing = { _ in
            _ = source.resolver(for: "fixture", requestText: "")
            seen.append((source.hasFailed, try? world.records.record(id: saved.id)?.status))
            ChatStore.reloadRules(source, from: world.records)
            let revision = source.resolver(for: "fixture", requestText: "").revision
            confirmed.append(try? world.records.confirm(revision: revision, authorizing: [saved.id]))
            return false
        }
        try world.config.updateNativeMCPServer(hubRow(url: "https://fixture-hub.example/new"))
        world.disk.failing = nil
        try require(seen.count == 1, "The fixture resolved a rule while the service list was being written")
        try require(seen.first?.failed == false, "A rule resolution during a service list write doesn't fail the rule source")
        try require(seen.first?.status == .active, "A rule resolution during the write doesn't revoke before the write lands")
        try require(confirmed.count == 1 && confirmed.first == .some(.stale),
                    "A rule of the leaving service can't authorize during the write, even after the rules are reloaded at the new version")
        try require(!source.hasFailed && (try world.records.record(id: saved.id)?.status) == .revoked && (try world.records.leaving()).isEmpty,
                    "Once the write lands, the departure completes and the rule source stays healthy")
    }
}
