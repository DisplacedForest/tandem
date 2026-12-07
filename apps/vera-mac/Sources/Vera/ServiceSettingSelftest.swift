import Foundation

@MainActor
enum ServiceSettingSelftest {
    static let require = NativeTaskFixture.require
    static let endpoint = URL(string: "https://settings.example/mcp")!
    static let reported = URL(string: "https://reported.example/mcp")!

    static func row(_ server: NativeMCPServerConfiguration) -> [String: Any] {
        var row: [String: Any] = ["id": server.id, "name": server.name, "url": server.endpoint.absoluteString,
                                  "scopes": server.scopes.sorted(), "timeout_seconds": server.timeout]
        if !server.readTools.isEmpty { row["read_tools"] = server.readTools.sorted() }
        if !server.actTools.isEmpty { row["act_tools"] = server.actTools.sorted() }
        return server.permissions.applying(to: row)
    }

    static func wire(_ store: ChatStore, _ manager: NativeMCPManager, _ servers: [NativeMCPServerConfiguration]) -> (ConfigStore, NativeMCPInstallSelftest.Disk) {
        let disk = NativeMCPInstallSelftest.Disk()
        disk.contents = ["native_mcp_servers": servers.map(row)]
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { disk.contents }, nativeMCP: manager,
                                 cleansRetiredKeys: false, writeConfiguration: { next in
            if disk.failing?(next) == true { throw NativeToolError.failed("Synthetic save failure") }
            disk.contents = next
        })
        store.followServiceSettings(of: config)
        return (config, disk)
    }

    static func wire(_ store: ChatStore, _ manager: NativeMCPManager, _ server: NativeMCPServerConfiguration) -> (ConfigStore, NativeMCPInstallSelftest.Disk) {
        wire(store, manager, [server])
    }

    static func run() async throws {
        try merging()
        try reconciling()
        try await unicodePermissions()
        try await narrowWrite()
        try await moves()
        try await order()
        print("  one home for a whole tool OK (narrow writes, stale and wrong service refused, byte-exact tool names, saved rules moved at launch and on connect, limited and switched off rules preserved, interrupted and failed moves retried, Apply everywhere, stricter rules beat settings, open sheets reconcile permissions, Save applies only what changed)")
    }

    static func merging() throws {
        let opened = NativeMCPStandingPermission(all: false, tools: ["a"])
        let edited = NativeMCPStandingPermission(all: false, tools: [])
        let current = NativeMCPStandingPermission(all: false, tools: ["a", "b"])
        try require(NativeMCPStandingPermission.carrying(from: opened, to: edited, onto: current).tools == ["b"],
                    "Save removes what the sheet removed and keeps a tool allowed from a card while it was open")
        try require(NativeMCPStandingPermission.carrying(from: opened, to: opened, onto: current) == current, "Save with nothing changed keeps what a card allowed")
        try require(NativeMCPStandingPermission.carrying(from: opened, to: NativeMCPStandingPermission(all: true, tools: ["a"]), onto: current).all,
                    "Turning the switch on in the sheet turns it on")
        try require(!NativeMCPStandingPermission.carrying(from: NativeMCPStandingPermission(all: true), to: NativeMCPStandingPermission(), onto: NativeMCPStandingPermission(all: true, tools: ["b"])).all,
                    "Turning the switch off in the sheet turns it off")
        try require(NativeMCPStandingPermission.carrying(from: ["x"], to: [], onto: ["x", "y"]) == ["y"] && NativeMCPStandingPermission.carrying(from: [], to: ["z"], onto: ["y"]) == ["y", "z"],
                    "Switched-off tools carry only what the sheet changed")
        let some = NativeMCPStandingPermission(all: false, tools: ["a"])
        try require(NativeMCPStandingPermission(all: true).covers(some) && some.covers(NativeMCPStandingPermission()) && !some.covers(NativeMCPStandingPermission(all: true))
                    && !some.covers(NativeMCPStandingPermission(all: false, tools: ["a", "b"])) && !NativeMCPStandingPermission().covers(some),
                    "Only an addition counts as covering what was there")
        let composed = "caf\u{e9}"
        let decomposed = "cafe\u{301}"
        try require(!NativeMCPStandingPermission(all: false, tools: [decomposed]).covers(NativeMCPStandingPermission(all: false, tools: [composed])),
                    "Names that only look alike are not an addition")
    }

    static func reconciling() throws {
        let ask = NativeMCPStandingPermission()
        let allow = NativeMCPStandingPermission(tools: ["a"])
        let other = NativeMCPStandingPermission(tools: ["b"])
        let both = NativeMCPStandingPermission(tools: ["a", "b"])
        let whole = NativeMCPStandingPermission(all: true)
        let rows: [(NativeMCPStandingPermission, NativeMCPStandingPermission, NativeMCPStandingPermission, NativeMCPStandingPermission, String)] = [
            (ask, ask, allow, allow, "An outside add updates both snapshots when the tool is unedited"),
            (ask, allow, allow, allow, "An outside add preserves a local allow for the same tool at Save"),
            (ask, other, allow, both, "An outside add preserves an unrelated pending allow"),
            (other, ask, both, allow, "An outside add preserves an unrelated pending removal"),
            (allow, allow, ask, ask, "An outside removal updates both snapshots when the tool is unedited"),
            (allow, ask, ask, ask, "An outside removal preserves a local Ask for the same tool"),
            (ask, ask, whole, whole, "An outside whole-service allow updates both snapshots"),
            (ask, whole, whole, whole, "An outside whole-service allow preserves the local switch edit"),
            (whole, whole, ask, ask, "An outside whole-service removal updates both snapshots"),
            (whole, ask, NativeMCPStandingPermission(all: true, tools: ["a"]), allow, "An outside tool allow preserves a pending switch-off"),
            (allow, ask, NativeMCPStandingPermission(all: true, tools: ["a"]), whole, "An outside switch change preserves a pending tool removal"),
            (ask, other, ask, other, "Unchanged saved permissions preserve pending edits")
        ]
        for (opened, edited, current, expected, message) in rows {
            let next = NativeMCPStandingPermission.reconciling(opened: opened, edited: edited, current: current)
            try require(next.opened == current && next.edited == expected, message)
            try require(NativeMCPStandingPermission.carrying(from: next.opened, to: next.edited, onto: current) == expected, message)
        }
        for name: String? in ["a", nil] {
            let current = ask.setting(name, allowed: true)
            let next = NativeMCPStandingPermission.reconciling(opened: ask, edited: ask, current: current)
            let edited = next.edited.setting(name, allowed: true).setting(name, allowed: false)
            try require(NativeMCPStandingPermission.carrying(from: next.opened, to: edited, onto: current) == ask,
                        "After an outside allow is reconciled, choosing Allow then Ask saves Ask for a tool or the whole service")
        }
        let composed = "caf\u{e9}"
        let decomposed = "cafe\u{301}"
        for (first, second) in [(composed, decomposed), (decomposed, composed)] {
            let one = ask.setting(first, allowed: true)
            let other = ask.setting(second, allowed: true)
            let next = NativeMCPStandingPermission.reconciling(opened: ask, edited: one, current: other)
            try require(next.opened == other && next.edited.tools.count == 2 && next.edited.allows(first) && next.edited.allows(second),
                        "Reconciliation preserves a local allow beside a byte-distinct outside allow")
            let edited = next.edited.setting(second, allowed: false)
            let saved = NativeMCPStandingPermission.carrying(from: next.opened, to: edited, onto: other)
            try require(saved == one && saved.allows(first) && !saved.allows(second),
                        "Save removes only the exact outside spelling changed back to Ask")
        }
    }

    static func fixture() async throws -> (ChatStore, NativeMCPManager, NativeMCPServerConfiguration, NativeMCPServerConfiguration, NativeMCPChangesConnection, ConfigStore?) {
        let names = ["post_update", "close_update", "move_update", "tag_update"]
        let declared = try NativeMCPServerConfiguration(id: UUID().uuidString, name: "Synthetic tracker", endpoint: endpoint, readTools: [], actTools: Set(names),
                                                        scopes: ["focused", "assistant", IntegrationsText.ownWorkScope])
        let reporting = try NativeMCPServerConfiguration(id: UUID().uuidString, name: "Synthetic shelf", endpoint: reported, readTools: [],
                                                         scopes: ["focused", "assistant", IntegrationsText.ownWorkScope])
        let connection = NativeMCPChangesConnection(names.map { NativeMCPChangesSelftest.tool($0) })
        let shelf = NativeMCPChangesConnection([NativeMCPChangesSelftest.tool("shelve_item", readOnly: false)])
        let manager = NativeMCPManager(servers: [declared, reporting], enabled: Set(names.map(declared.toolID)),
                                       factory: { server in server.id == declared.id ? connection : shelf })
        await manager.connect(declared.id)
        try require(manager.servers.first { $0.id == declared.id }?.connected == true, "The fixture service connects")
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: try LocalChatRepository(inMemory: true), nativeMCP: manager)
        store.prepareRuleRecords()
        return (store, manager, declared, reporting, connection, nil)
    }

    static func permissions(_ manager: NativeMCPManager, _ server: NativeMCPServerConfiguration) -> NativeMCPStandingPermission {
        manager.servers.first { $0.id == server.id }?.configuration.permissions ?? NativeMCPStandingPermission()
    }

    static func unicodePermissions() async throws {
        let composed = "caf\u{e9}"
        let decomposed = "cafe\u{301}"
        for (first, second) in [(composed, decomposed), (decomposed, composed)] {
            let one = NativeMCPStandingPermission().setting(first, allowed: true)
            let other = NativeMCPStandingPermission().setting(second, allowed: true)
            try require(one.allows(first) && !one.allows(second) && other.allows(second) && !other.allows(first) && one != other,
                        "Byte-distinct names have independent permissions and compare differently")
            let both = one.setting(second, allowed: true)
            try require(both.tools.count == 2 && both.allows(first) && both.allows(second)
                        && both == other.setting(first, allowed: true) && both.setting(first, allowed: true).tools.count == 2,
                        "Both spellings stay allowed regardless of insertion order, without duplicates")
            try require(both.setting(first, allowed: false) == other && both.setting(second, allowed: false) == one
                        && both.setting(first, allowed: false).setting(second, allowed: false).isEmpty,
                        "Removing either spelling leaves only the other spelling allowed")
            try require(NativeMCPStandingPermission.carrying(from: NativeMCPStandingPermission(), to: other, onto: one) == both
                        && NativeMCPStandingPermission.carrying(from: both, to: other, onto: both) == other
                        && NativeMCPStandingPermission.carrying(from: one, to: other, onto: one) == other,
                        "Merging adds, removes and replaces only the exact spelling that changed")
            let server = try NativeMCPServerConfiguration(id: UUID().uuidString, name: "Synthetic Unicode fixture", endpoint: endpoint,
                                                          readTools: [], permissions: one)
            let connection = NativeMCPChangesConnection([NativeMCPChangesSelftest.tool(second)])
            let manager = NativeMCPManager(servers: [server], enabled: [], factory: { _ in connection })
            await manager.connect(server.id)
            try require(manager.servers.first?.connected == true && server.toolID(first) != server.toolID(second),
                        "The fixture reports the new spelling with a distinct tool ID")
            let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: try LocalChatRepository(inMemory: true), nativeMCP: manager)
            store.prepareRuleRecords()
            let (config, disk) = wire(store, manager, server)
            func savedPermissions(_ contents: [String: Any]) throws -> NativeMCPStandingPermission {
                let rows = contents["native_mcp_servers"] as? [[String: Any]]
                return try NativeMCPStandingPermission.load(rows?.first?["permissions"], id: server.id, endpoint: endpoint)
            }
            try require(config.setNativeMCPPermission(NativeServiceSetting(tag: server.ruleTag, toolID: server.toolID(second), allowed: true))
                        && permissions(manager, server) == both && permissions(manager, server).allows(first) && permissions(manager, server).allows(second),
                        "A reported spelling can be allowed beside a saved canonically equivalent spelling")
            let data = try JSONSerialization.data(withJSONObject: disk.contents)
            let saved = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            let savedRows = saved["native_mcp_servers"] as? [[String: Any]]
            let savedPermission = savedRows?.first?["permissions"] as? [String: Any]
            let savedNames = savedPermission?["tools"] as? [String] ?? []
            try require(savedNames.count == 2 && savedNames.contains { $0.utf8.elementsEqual(first.utf8) }
                        && savedNames.contains { $0.utf8.elementsEqual(second.utf8) }
                        && savedPermissions(saved) == both,
                        "Saved JSON keeps both exact spellings in a list of strings and reloads both permissions")
            let loaded = try NativeMCPStandingPermission.load(["binding": NativeMCPStandingPermission.binding(id: server.id, endpoint: endpoint),
                                                              "all": false, "tools": [first, second, first]], id: server.id, endpoint: endpoint)
            try require(loaded.tools.count == 2 && loaded == both, "Loading removes only byte-identical duplicates")
            try require(config.setNativeMCPPermission(NativeServiceSetting(tag: server.ruleTag, toolID: server.toolID(first), allowed: false))
                        && !permissions(manager, server).allows(first) && permissions(manager, server).allows(second)
                        && savedPermissions(disk.contents) == other,
                        "Removing the saved spelling preserves the reported spelling in memory and on disk")
            try require(config.setNativeMCPPermission(NativeServiceSetting(tag: server.ruleTag, toolID: server.toolID(second), allowed: false))
                        && !permissions(manager, server).allows(first) && !permissions(manager, server).allows(second)
                        && savedPermissions(disk.contents).isEmpty,
                        "Removing the remaining spelling clears only its permission in memory and on disk")
            await config.settleNativeMCP()
            await manager.disconnect(server.id)
        }
    }

    static func narrowWrite() async throws {
        let (store, manager, server, reporting, _, _) = try await fixture()
        let (config, disk) = wire(store, manager, [server, reporting])
        let id = server.toolID("post_update")
        let revision = manager.authority.access.permissionRevision()
        try require(!config.setNativeMCPPermission(NativeServiceSetting(tag: reporting.ruleTag, toolID: id, allowed: true)), "A tool is never set on another service")
        try require(!config.setNativeMCPPermission(NativeServiceSetting(tag: server.ruleTag, toolID: "mcp_unknown", allowed: true)), "An unknown tool is refused")
        let moved = try NativeMCPServerConfiguration(id: server.id, name: server.name, endpoint: URL(string: "https://moved.example/mcp")!, readTools: [], actTools: server.actTools)
        try require(!config.setNativeMCPPermission(NativeServiceSetting(tag: moved.ruleTag, toolID: id, allowed: true)), "A tag from another address is refused")
        try require(permissions(manager, server).isEmpty, "Refused writes change nothing")
        try require(config.setNativeMCPPermission(NativeServiceSetting(tag: server.ruleTag, toolID: id, allowed: true))
                    && permissions(manager, server).tools == ["post_update"], "The narrow write sets one tool")
        try require(manager.authority.access.permissionRevision() == revision, "Adding an allowed tool leaves the shared counter alone")
        try require(config.setNativeMCPPermission(NativeServiceSetting(tag: server.ruleTag, toolID: nil, allowed: true)) && permissions(manager, server).all
                    && manager.authority.access.permissionRevision() == revision, "Turning the whole service on leaves the shared counter alone")
        try require(config.setNativeMCPPermission(NativeServiceSetting(tag: server.ruleTag, toolID: nil, allowed: false)) && !permissions(manager, server).all
                    && manager.authority.access.permissionRevision() > revision, "Turning the whole service off moves the shared counter")
        let afterOff = manager.authority.access.permissionRevision()
        try require(config.setNativeMCPPermission(NativeServiceSetting(tag: server.ruleTag, toolID: id, allowed: false)) && permissions(manager, server).isEmpty
                    && manager.authority.access.permissionRevision() > afterOff, "Removing an allowed tool moves the shared counter")
        disk.contents["unrelated"] = true
        try require(!config.setNativeMCPPermission(NativeServiceSetting(tag: server.ruleTag, toolID: id, allowed: true)) && permissions(manager, server).isEmpty,
                    "A settings file changed by something else is never written over")
        disk.contents.removeValue(forKey: "unrelated")
        try require(config.setNativeMCPPermission(NativeServiceSetting(tag: server.ruleTag, toolID: id, allowed: true)), "The tool is allowed")
        disk.contents["unrelated"] = true
        try require(!config.setNativeMCPPermission(NativeServiceSetting(tag: server.ruleTag, toolID: id, allowed: true)),
                    "A write that changes nothing still refuses a settings file changed by something else, so no rule is withdrawn on its word")
        disk.contents.removeValue(forKey: "unrelated")
        try require(config.setNativeMCPPermission(NativeServiceSetting(tag: server.ruleTag, toolID: id, allowed: false)) && permissions(manager, server).isEmpty,
                    "The tool is set back to ask")
        disk.failing = { _ in true }
        try require(!config.setNativeMCPPermission(NativeServiceSetting(tag: server.ruleTag, toolID: id, allowed: true)) && permissions(manager, server).isEmpty,
                    "A failed write reports failure and changes nothing")
        disk.failing = nil
        try require(config.setNativeMCPPermission(NativeServiceSetting(tag: server.ruleTag, toolID: id, allowed: true))
                    && NativeMCPServerConfiguration.load(["native_mcp_servers": config.nativeMCPServerRows]).0.first { $0.id == server.id }?.permissions.tools == ["post_update"]
                    && ((disk.contents["native_mcp_servers"] as? [[String: Any]])?.first { ($0["id"] as? String) == server.id }?["permissions"] as? [String: Any])?["tools"] as? [String] == ["post_update"],
                    "The setting is saved where Plugins reads it")
    }

    static func moves() async throws {
        let (store, manager, server, reporting, _, _) = try await fixture()
        let tag = NativeRuleTarget.make(.service, server.ruleTag)
        func allow(_ name: String, server: NativeMCPServerConfiguration, scope: NativeRuleScope = .everywhere, target: NativeRuleTarget? = nil,
                   uses: Int? = nil, effect: NativeRuleEffect = .allow) throws -> NativeRuleRecord {
            let record = NativeRuleRecord(scope: scope, action: .serviceChanges, toolID: server.toolID(name), target: target, effect: effect,
                                          statement: "Always allow: \(name)", origin: .confirmCard, remainingUses: uses)
            guard let saved = store.addRuleRecord(record) else { throw NativeTaskFixture.Failure.assertion("The fixture rule saves") }
            return saved
        }
        let tagged = try allow("post_update", server: server, target: tag)
        let untagged = try allow("close_update", server: server)
        let off = try allow("move_update", server: server)
        _ = store.disableRuleRecord(id: off.id)
        let limited = try allow("tag_update", server: server, uses: 2)
        let chat = try allow("post_update", server: server, scope: .conversation("c"), target: tag)
        let never = try allow("close_update", server: server, target: tag, effect: .forbid)
        let elsewhere = try allow("shelve_item", server: reporting)
        func status(_ record: NativeRuleRecord) -> NativeRuleStatus? { store.ruleRecords.first { $0.id == record.id }?.status }
        let (_, disk) = wire(store, manager, [server, reporting])
        try require(permissions(manager, server) == NativeMCPStandingPermission(tools: ["post_update", "close_update"]) && status(tagged) == .revoked && status(untagged) == .revoked,
                    "Saved whole tool allows move into the service's settings at launch, tagged or not")
        try require(status(off) == .disabled && status(limited) == .active && status(chat) == .active && status(never) == .active && status(elsewhere) == .active,
                    "A switched off, limited, chat-scoped or never rule, and one for a service that hasn't reported its tools, are left alone")
        try require(store.moveWholeToolRules(manager.servers) == 0, "Moving again does nothing")

        let interrupted = try allow("post_update", server: server, target: tag)
        try require(store.moveWholeToolRules(manager.servers) == 1 && status(interrupted) == .revoked && permissions(manager, server).allows("post_update"),
                    "The interrupted move finishes")

        disk.failing = { _ in true }
        guard store.addRuleRecord(NativeRuleRecord(scope: .everywhere, action: .serviceChanges, toolID: server.toolID("tag_update"), target: tag, effect: .allow,
                                                   statement: "Always allow: tag_update", origin: .confirmCard, originConversationID: "c",
                                                   originMessageID: UUID().uuidString.lowercased(), originToolCallID: "call-1")) != nil else {
            throw NativeTaskFixture.Failure.assertion("The card-shaped rule saves")
        }
        func kept() -> [NativeRuleRecord] {
            store.ruleRecords.filter { $0.toolID == server.toolID("tag_update") && $0.scope == .everywhere && $0.status == .active && $0.remainingUses == nil }
        }
        try require(store.moveWholeToolRules(manager.servers) == 0 && kept().count == 1 && !permissions(manager, server).allows("tag_update"),
                    "A failed settings write keeps the rule working as before")
        disk.failing = nil
        try require(store.moveWholeToolRules(manager.servers) == 1 && kept().isEmpty && permissions(manager, server).allows("tag_update"),
                    "It moves on the next try")

        await manager.disconnect(server.id)
        let offline = try allow("move_update", server: server, target: tag)
        try require(store.moveWholeToolRules(manager.servers) == 0 && status(offline) == .active && !permissions(manager, server).allows("move_update"),
                    "A rule for a disconnected service stays a rule, even when the service declares its tools")
        _ = store.revokeRuleRecord(id: offline.id)
        await manager.connect(server.id)

        await manager.connect(reporting.id)
        for _ in 0..<200 where status(elsewhere) != .revoked { try await Task.sleep(for: .milliseconds(10)) }
        try require(status(elsewhere) == .revoked && permissions(manager, reporting).tools == ["shelve_item"],
                    "A rule for a service that reports its tools moves the first time it connects")
        await manager.disconnect(reporting.id)

        store.newConversation()
        guard let chatID = store.selectedID else { throw NativeTaskFixture.Failure.assertion("A chat opens") }
        let chatOnly = NativeRuleScope.conversation(chatID)
        let limitedChat = try allow("move_update", server: server, scope: chatOnly, target: tag, uses: 1)
        let offChat = try allow("move_update", server: server, scope: chatOnly, target: tag)
        _ = store.disableRuleRecord(id: offChat.id)
        for saved in [limitedChat, offChat] {
            guard let record = store.ruleRecords.first(where: { $0.id == saved.id }), let row = store.serviceRuleRows(serviceID: server.id).first(where: { $0.id == record.id }), let confirm = row.confirm else {
                throw NativeTaskFixture.Failure.assertion("The chat rule can be widened")
            }
            _ = store.widenRule(row, confirmed: confirm.confirmed)
            let after = store.ruleRecords.first { $0.id == record.id }
            try require(after?.scope == .everywhere && after?.status == record.status && after?.remainingUses == record.remainingUses
                        && !permissions(manager, server).allows("move_update"),
                        "Apply everywhere on a limited or switched off rule keeps it a rule with its limits and never sets Plugins")
        }
        try require(store.writeServiceSetting(NativeServiceSetting(tag: server.ruleTag, toolID: nil, allowed: true)), "The whole service turns on")
        let underWhole = try allow("move_update", server: server, scope: chatOnly, target: tag)
        guard let wholeRow = store.serviceRuleRows(serviceID: server.id).first(where: { $0.id == underWhole.id }), let wholeConfirm = wholeRow.confirm else {
            throw NativeTaskFixture.Failure.assertion("The chat rule can be widened while the whole service is on")
        }
        try require(store.widenRule(wholeRow, confirmed: wholeConfirm.confirmed) && status(underWhole) == .revoked
                    && permissions(manager, server).tools.contains("move_update"), "Apply everywhere saves the tool itself even while the whole service is on")
        try require(store.writeServiceSetting(NativeServiceSetting(tag: server.ruleTag, toolID: nil, allowed: false))
                    && permissions(manager, server).allows("move_update"), "Turning the whole service off keeps the tool that was applied everywhere")
    }

    static func order() async throws {
        let (store, manager, server, reporting, _, _) = try await fixture()
        _ = wire(store, manager, [server, reporting])
        _ = store.writeServiceSetting(NativeServiceSetting(tag: server.ruleTag, toolID: server.toolID("post_update"), allowed: true))
        guard let allowed = NativeMCPChangesSelftest.definition(manager, server, "post_update"),
              let other = NativeMCPChangesSelftest.definition(manager, server, "close_update") else { throw NativeTaskFixture.Failure.assertion("The tools are offered") }
        let ruled = NativeMCPStandingPermissionSelftest.ruled
        try require(ruled(allowed, NativeRuleSource()).confirmationFor?([:]) == false && ruled(other, NativeRuleSource()).confirmationFor?([:]) == true,
                    "The tool Plugins allows runs without asking and the others ask")
        let stricter = NativeRuleSource()
        stricter.set(NativeConversationRules(choices: [.serviceChanges: .ask]), for: "fixture-conversation")
        try require(ruled(allowed, stricter).confirmationFor?([:]) == true, "A chat set to ask before service changes asks for it")
        var rules = NativeRules.defaults
        rules.set(.handOff, for: .serviceChanges)
        let notAllowed = NativeRuleSource()
        notAllowed.setGlobal(rules)
        try require(ruled(allowed, notAllowed).chatDecision?([:]).decision == .handOff, "Not allowed for service changes stops it")
        let tag = NativeRuleTarget.make(.service, server.ruleTag)
        let neverOther = NativeRuleSource()
        neverOther.setRecords([NativeRuleRecord(action: .serviceChanges, toolID: other.id, target: tag, effect: .forbid, statement: "Never: close_update")])
        try require(ruled(allowed, neverOther).confirmationFor?([:]) == false, "A never on another tool of the service leaves the setting's allow alone")
        let neverThis = NativeRuleSource()
        neverThis.setRecords([NativeRuleRecord(action: .serviceChanges, toolID: allowed.id, target: tag, effect: .forbid, statement: "Never: post_update")])
        try require(ruled(allowed, neverThis).chatDecision?([:]).decision == .handOff, "A never on the tool beats the setting")
        let worker = NativeMCPChangesSelftest.definition(manager, server, "post_update", scope: IntegrationsText.ownWorkScope)
        let resolver = stricter.resolver(for: "fixture-conversation", requestText: "")
        try require(worker.map { NativeCompanionWorker.ruleDecision($0, [:], resolver: resolver, honoringLimitedUse: false).decision != .act(.grant) } == true,
                    "Handed-off work from a stricter chat asks too")
    }
}
