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
        try await unicodePermissions()
        try await narrowWrite()
        try await rowsAndRemoval()
        try await moves()
        try await order()
        print("  one home for a whole tool OK (an add keeps calls alive and a removal cancels them, narrow write, stale and wrong service refused, rows from the service's settings, remove both ways, saved rules moved once at launch and on connect, switched off, limited, disconnected and failed moves left, an interrupted move shows one row, stricter chat and Not allowed beat the setting, a never beats it, Save applies only what changed)")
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

    static func rowsAndRemoval() async throws {
        let (store, manager, server, reporting, _, _) = try await fixture()
        let (config, disk) = wire(store, manager, [server, reporting])
        let id = server.toolID("post_update")
        try require(store.writeServiceSetting(NativeServiceSetting(tag: server.ruleTag, toolID: id, allowed: true)), "The store writes through the settings")
        let toolRow = store.ruleRows().first { $0.source == .service(NativeServiceSetting(tag: server.ruleTag, toolID: id, allowed: false)) }
        try require(toolRow?.line.plain(name: nil) == "Always allow post update in Synthetic tracker, everywhere" && toolRow?.menuTitles.isEmpty == true
                    && toolRow?.widens == false && toolRow?.toggleTitle == nil, "Rules shows the tool Plugins allows, with Remove only: \(String(describing: toolRow))")
        try require(store.ruleRecords.isEmpty, "The row is drawn from the service's settings, not a rule record")
        try require(store.writeServiceSetting(NativeServiceSetting(tag: server.ruleTag, toolID: nil, allowed: true)), "The whole service turns on")
        try require(store.ruleRows().contains { $0.line.plain(name: nil) == "Always allow every change in Synthetic tracker, everywhere" }, "Rules shows the whole service row")
        guard let whole = store.ruleRows().first(where: { $0.source == .service(NativeServiceSetting(tag: server.ruleTag, toolID: nil, allowed: false)) }) else {
            throw NativeTaskFixture.Failure.assertion("The whole service row is listed")
        }
        store.removeRule(whole)
        try require(!permissions(manager, server).all && permissions(manager, server).tools == ["post_update"], "Removing the whole service row turns the switch off and keeps the tool")
        guard let listed = toolRow else { throw NativeTaskFixture.Failure.assertion("The tool row is listed") }
        disk.failing = { _ in true }
        store.removeRule(listed)
        try require(permissions(manager, server).tools == ["post_update"] && store.rulesNotice == NativeCardChoices.notSaved, "A removal that can't be saved keeps the row and says so")
        disk.failing = nil
        store.rulesNotice = nil
        store.removeRule(listed)
        try require(permissions(manager, server).isEmpty && !store.ruleRows().contains { if case .service = $0.source { return true }; return false },
                    "Removing the row sets Plugins back to ask")
        guard let definition = NativeMCPChangesSelftest.definition(manager, server, "post_update") else { throw NativeTaskFixture.Failure.assertion("The tool is offered") }
        try require(NativeMCPStandingPermissionSelftest.ruled(definition).confirmationFor?([:]) == true, "The next call asks")
        try require(store.writeServiceSetting(NativeServiceSetting(tag: server.ruleTag, toolID: id, allowed: true)), "The tool is allowed again")
        guard var saved = config.nativeMCPServerRows.first(where: { ($0["id"] as? String) == server.id }) else { throw NativeTaskFixture.Failure.assertion("The row is saved") }
        saved = NativeMCPStandingPermission().applying(to: saved)
        try config.updateNativeMCPServer(saved)
        try require(!store.ruleRows().contains { if case .service = $0.source { return true }; return false }, "Ask before using in Plugins removes the row")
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
        try require(store.ruleRows().filter { $0.sentence.contains("post update") && $0.place.plain(name: nil) == RuleRows.everywhere }.count == 1,
                    "Each moved tool has exactly one row")

        let interrupted = try allow("post_update", server: server, target: tag)
        try require(store.ruleRows().filter { $0.sentence.contains("post update") && $0.place.plain(name: nil) == RuleRows.everywhere }.count == 1,
                    "A move interrupted between the settings write and the removal still shows one row")
        guard let shownRow = store.ruleRows().first(where: { $0.source == .service(NativeServiceSetting(tag: server.ruleTag, toolID: server.toolID("post_update"), allowed: false)) }) else {
            throw NativeTaskFixture.Failure.assertion("The tool row is listed")
        }
        store.movingServiceRules = true
        store.removeRule(shownRow)
        store.movingServiceRules = false
        try require(status(interrupted) == .revoked && !permissions(manager, server).allows("post_update") && store.moveWholeToolRules(manager.servers) == 0
                    && !permissions(manager, server).allows("post_update"), "Removing the row after an interrupted move takes back the hidden rule too, so nothing comes back")
        try require(store.writeServiceSetting(NativeServiceSetting(tag: server.ruleTag, toolID: server.toolID("post_update"), allowed: true)), "The tool is allowed again")
        let second = try allow("post_update", server: server, target: tag)
        try require(store.moveWholeToolRules(manager.servers) == 1 && status(second) == .revoked, "The interrupted move finishes")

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
        guard let shelfRow = store.ruleRows().first(where: { $0.source == .service(NativeServiceSetting(tag: reporting.ruleTag, toolID: reporting.toolID("shelve_item"), allowed: false)) }) else {
            throw NativeTaskFixture.Failure.assertion("The reporting service's row is listed while it is disconnected")
        }
        store.removeRule(shelfRow)
        try require(permissions(manager, reporting).isEmpty && store.rulesNotice == nil, "A tool's row can be removed while its service is disconnected")

        store.newConversation()
        guard let chatID = store.selectedID else { throw NativeTaskFixture.Failure.assertion("A chat opens") }
        let chatOnly = NativeRuleScope.conversation(chatID)
        let limitedChat = try allow("move_update", server: server, scope: chatOnly, target: tag, uses: 1)
        let offChat = try allow("move_update", server: server, scope: chatOnly, target: tag)
        _ = store.disableRuleRecord(id: offChat.id)
        for saved in [limitedChat, offChat] {
            guard let record = store.ruleRecords.first(where: { $0.id == saved.id }), let row = store.ruleRows().first(where: { $0.id == record.id }), let confirm = row.confirm else {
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
        guard let wholeRow = store.ruleRows().first(where: { $0.id == underWhole.id }), let wholeConfirm = wholeRow.confirm else {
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
