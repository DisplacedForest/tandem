import Foundation

@MainActor
enum ServicePluginRulesSelftest {
    static let require = NativeTaskFixture.require

    static func run() async throws {
        try await rulesScreenAndSheet()
        try await ownerless()
        try listKnown()
        try await reportingOffline()
        try await rememberedTitle(raw: "check_in", title: "Check-in in calendar", service: "Synthetic tracker", renamed: "Hub")
        try await rememberedTitle(raw: "post_update", title: "Post update", service: "Tools in Studio", renamed: "Hub", legacyTitle: "Post update in Tools")
        try await rememberedTitle(raw: "lookup_map", title: "OpenStreetMap", service: "Maps", renamed: nil)
        print("  service rules on their plugin OK (Rules lists no service tool rule, each service lists its own, ownerless older rules removed only when no set-up service can own them, twice is a no-op)")
    }

    static func record(_ toolID: String?, action: NativeActionClass = .serviceChanges, scope: NativeRuleScope = .everywhere,
                       effect: NativeRuleEffect = .allow, tag: String? = nil, statement: String = "Always allow: post_update in Synthetic tracker") -> NativeRuleRecord {
        NativeRuleRecord(scope: scope, action: action, toolID: toolID, target: tag.flatMap { NativeRuleTarget.make(.service, $0) }, effect: effect,
                         statement: statement, origin: .confirmCard)
    }

    static func rulesScreenAndSheet() async throws {
        let (manager, _, server) = try await NativeMCPChangesSelftest.connected([NativeMCPChangesSelftest.tool("post_update"), NativeMCPChangesSelftest.tool("close_update")],
                                                                            reads: [], acts: ["post_update", "close_update"])
        let other = try NativeMCPServerConfiguration(id: UUID().uuidString, name: "Synthetic desk", endpoint: URL(string: "https://desk.example/mcp")!,
                                                     readTools: [], actTools: ["file_item"])
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: try LocalChatRepository(inMemory: true), nativeMCP: manager)
        store.prepareRuleRecords()
        store.newConversation()
        guard let chat = store.selectedID else { throw NativeTaskFixture.Failure.assertion("A chat opens") }
        func add(_ record: NativeRuleRecord) throws -> NativeRuleRecord {
            guard let saved = store.addRuleRecord(record) else { throw NativeTaskFixture.Failure.assertion("The rule saves: \(record.statement)") }
            return saved
        }
        let tagged = try add(record(server.toolID("post_update"), tag: server.ruleTag))
        let untagged = try add(record(server.toolID("close_update"), effect: .forbid, statement: "Never allow: close_update in Synthetic tracker"))
        let scoped = try add(record(server.toolID("post_update"), scope: .conversation(chat), tag: server.ruleTag))
        let elsewhere = try add(record(other.toolID("file_item"), tag: other.ruleTag, statement: "Always allow: file_item in Synthetic desk"))
        let kind = try add(record(nil, scope: .conversation(chat), statement: "In this chat, allow: changes through connected services"))
        let folder = try add(NativeRuleRecord(scope: .conversation(chat), action: .commands, toolID: NativeCommandTools.toolID,
                                              target: NativeRuleTarget.make(.commandPrefix, "make pdf"), effect: .allow,
                                              statement: "In this chat, allow commands that start with make pdf", origin: .confirmCard))
        let listed = Set(store.ruleRows().compactMap { row -> String? in if case .saved(let id) = row.source { return id }; return nil })
        try require(!listed.contains(tagged.id) && !listed.contains(untagged.id) && !listed.contains(scoped.id) && !listed.contains(elsewhere.id),
                    "Rules lists no rule about a connected service's tool")
        try require(listed.contains(kind.id) && listed.contains(folder.id), "Rules keeps command rules and kind-wide rules")
        let sheet = store.serviceRuleRows(serviceID: server.id)
        let ids = sheet.compactMap { row -> String? in if case .saved(let id) = row.source { return id }; return nil }
        try require(Set(ids) == [tagged.id, untagged.id, scoped.id], "A service's sheet lists its own rules, tagged or older untagged, everywhere or in one chat: \(ids)")
        try require(sheet.allSatisfy { !$0.line.plain(name: nil).contains("Synthetic tracker") }, "Rows in a service's own sheet don't repeat the service's name")
        try require(store.serviceRuleRows(serviceID: other.id).compactMap { row -> String? in if case .saved(let id) = row.source { return id }; return nil } == [elsewhere.id],
                    "Another service lists only its own rule")
        let renamed = try add(record(server.toolID("close_update"), scope: .conversation(chat), tag: server.ruleTag,
                                     statement: "Always allow: close_update in Old tracker in Studio"))
        await manager.disconnect(server.id)
        let offline = store.serviceRuleRows(serviceID: server.id)
        try require(offline.first { $0.id == renamed.id }?.sentence == "Always allow \u{201C}Close update\u{201D}",
                    "A disconnected service's rule names its tool from the service's own list, not from a saved name it may have outgrown: \(String(describing: offline.first { $0.id == renamed.id }?.sentence))")
        guard let row = sheet.first(where: { $0.id == untagged.id }) else { throw NativeTaskFixture.Failure.assertion("The never is listed") }
        store.removeRule(row)
        try require(!store.serviceRuleRows(serviceID: server.id).contains { $0.id == untagged.id }, "Remove in the sheet takes the rule back")
    }

    static func ownerless() async throws {
        let (manager, _, declared) = try await NativeMCPChangesSelftest.connected([NativeMCPChangesSelftest.tool("post_update")], reads: [], acts: ["post_update"])
        let reporting = try NativeMCPServerConfiguration(id: UUID().uuidString, name: "Synthetic shelf", endpoint: URL(string: "https://shelf.example/mcp")!, readTools: [])
        let gone = record("mcp_gone_tool")
        let goneNever = record("mcp_gone_other", effect: .forbid)
        let owned = record(declared.toolID("post_update"))
        let taggedGone = record("mcp_gone_tagged", tag: "7b1e2f30-4c5d-4e6f-8a7b-9c0d1e2f3a4b:binding")
        let notService = NativeRuleRecord(scope: .everywhere, action: .otherChanges, toolID: "tool-file", effect: .allow, statement: "Always allow: Post", origin: .confirmCard)
        let records = [gone, goneNever, owned, taggedGone, notService]
        let none = ChatStore.ownerless(records, servers: [])
        try require(Set(none) == [gone.id, goneNever.id, owned.id], "With no service set up, older untagged service rules of every kind are removed, and nothing else: \(none)")
        let live = manager.servers
        try require(Set(ChatStore.ownerless(records, servers: live)) == [gone.id, goneNever.id], "A rule a set-up service owns is kept")
        let offline = NativeMCPServerState(configuration: declared)
        try require(ChatStore.ownerless(records, servers: [offline]).isEmpty,
                    "Nothing is removed while a set-up service isn't connected, even one that declares its tools, since it may offer more than it declares")
        try require(ChatStore.ownerless(records, servers: live + [NativeMCPServerState(configuration: reporting)]).isEmpty,
                    "Nothing is removed while a set-up service hasn't listed its tools")
        var listedNone = NativeMCPServerState(configuration: reporting)
        listedNone.connected = true
        try require(Set(ChatStore.ownerless(records, servers: live + [listedNone])) == [gone.id, goneNever.id],
                    "A service that connected and listed no tools has a known, empty list, so it doesn't hold the cleanup back")
        let locked = try NativeMCPServerConfiguration(id: UUID().uuidString, name: "Synthetic lock", endpoint: URL(string: "https://lock.example")!,
                                                      readTools: [], actTools: ["x_item"], locked: true)
        try require(ChatStore.ownerless(records, servers: [NativeMCPServerState(configuration: locked)]).isEmpty,
                    "Nothing is removed while a set-up service's address can't be read")

        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: try LocalChatRepository(inMemory: true), nativeMCP: manager)
        store.prepareRuleRecords()
        for item in [gone, owned] { _ = store.addRuleRecord(item) }
        try require(store.sweepOwnerlessServiceRules(live) == 0, "Without knowing the service list, nothing is removed")
        store.serviceListKnown = { false }
        try require(store.sweepOwnerlessServiceRules(live) == 0, "An unknown service list removes nothing")
        store.serviceListKnown = { true }
        try require(store.sweepOwnerlessServiceRules(live) == 1, "The ownerless rule is removed")
        try require(store.sweepOwnerlessServiceRules(live) == 0, "Running it again removes nothing")
        try require(store.ruleRecords.first { $0.id == owned.id }?.status == .active, "The owned rule stays")
    }

    static func reportingOffline() async throws {
        let (manager, _, server) = try await NativeMCPChangesSelftest.connected([NativeMCPChangesSelftest.tool("SetWidget")], reads: [], acts: [])
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: try LocalChatRepository(inMemory: true), nativeMCP: manager)
        store.prepareRuleRecords()
        guard let saved = store.addRuleRecord(record(server.toolID("SetWidget"), tag: server.ruleTag, statement: "Always allow: SetWidget in Synthetic tracker")) else {
            throw NativeTaskFixture.Failure.assertion("The rule saves")
        }
        guard let renamed = store.addRuleRecord(record(server.toolID("SetWidget"), effect: .forbid, tag: server.ruleTag,
                                                       statement: "Never allow: SetWidget in Synthetic tracker in Studio")) else {
            throw NativeTaskFixture.Failure.assertion("The rule from before the rename saves")
        }
        let online = store.serviceRuleRows(serviceID: server.id).first { $0.id == saved.id }?.sentence
        await manager.disconnect(server.id)
        let offline = store.serviceRuleRows(serviceID: server.id).first { $0.id == saved.id }?.sentence
        try require(saved.serviceToolName == "Set widget" && online == "Always allow \u{201C}Set widget\u{201D}" && offline == online,
                    "A raw name stays readable after disconnect with no declared tools: \(String(describing: online)) then \(String(describing: offline))")
        let afterRename = store.serviceRuleRows(serviceID: server.id).first { $0.id == renamed.id }?.sentence
        try require(afterRename == "Never allow \u{201C}Set widget\u{201D}",
                    "A remembered raw name takes precedence over an outdated saved sentence: \(String(describing: afterRename))")
        guard let titled = store.addRuleRecord(record(server.toolID("check_in"), tag: server.ruleTag,
                                                      statement: "Always allow: Check-in in calendar in Synthetic tracker")) else {
            throw NativeTaskFixture.Failure.assertion("The titled rule saves")
        }
        let titledRow = store.serviceRuleRows(serviceID: server.id).first { $0.id == titled.id }?.sentence
        try require(titledRow == "Always allow \u{201C}Check-in in calendar\u{201D}",
                    "A saved title that matches the service's current name stays whole once disconnected, even with a hyphen before an in: \(String(describing: titledRow))")
        guard let legacy = store.addRuleRecord(record(server.toolID("post_update"), tag: server.ruleTag)) else {
            throw NativeTaskFixture.Failure.assertion("The older raw-name rule saves offline")
        }
        try require(legacy.serviceToolName == nil
                    && store.serviceRuleRows(serviceID: server.id).first { $0.id == legacy.id }?.sentence == "Always allow \u{201C}Post update\u{201D}",
                    "An older raw name reads naturally on a disconnected service without declared tools")
    }

    static func rememberedTitle(raw: String, title: String, service: String, renamed: String?, legacyTitle: String? = nil) async throws {
        var tool = NativeMCPChangesSelftest.tool(raw)
        tool.title = title
        let server = try NativeMCPServerConfiguration(id: UUID().uuidString, name: service, endpoint: NativeMCPChangesSelftest.endpoint, readTools: [])
        let connection = NativeMCPChangesConnection([tool])
        let manager = NativeMCPManager(servers: [server], factory: { _ in connection })
        await manager.connect(server.id)
        try require(manager.servers.first?.connected == true && server.readTools.isEmpty && server.actTools.isEmpty,
                    "The reporting service connects without declared tools")
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, nativeMCP: manager)
        store.prepareRuleRecords()
        let statement = "Always allow: \(title) in \(service)"
        guard let saved = store.addRuleRecord(record(server.toolID(raw), tag: server.ruleTag, statement: statement)) else {
            throw NativeTaskFixture.Failure.assertion("The connected title rule saves")
        }
        let expected = "Always allow \u{201C}\(title)\u{201D}"
        try require(saved.serviceToolName == title && saved.statement == statement
                    && store.serviceRuleRows(serviceID: server.id).first { $0.id == saved.id }?.sentence == expected,
                    "The connected row uses the supplied title: \(title)")
        if let renamed {
            let next = try NativeMCPServerConfiguration(id: server.id, name: renamed, endpoint: server.endpoint, readTools: [])
            try require(next.ruleTag == server.ruleTag && next.toolID(raw) == server.toolID(raw), "Renaming keeps the service and tool identity")
            await manager.replaceConfiguration([next])
            await manager.connect(server.id)
            try require(manager.servers.first?.connected == true && manager.servers.first?.configuration.name == renamed,
                        "The renamed service connects before disconnecting")
        }
        await manager.disconnect(server.id)
        try require(manager.servers.first?.connected == false && manager.servers.first?.tools.isEmpty == true,
                    "Disconnecting removes the live tool list")
        try require(store.serviceRuleRows(serviceID: server.id).first { $0.id == saved.id }?.sentence == expected,
                    "The supplied title survives rename and disconnect: \(title)")
        let reopened = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, nativeMCP: manager)
        reopened.prepareRuleRecords()
        try require(reopened.ruleRecords.first { $0.id == saved.id }?.serviceToolName == title
                    && reopened.serviceRuleRows(serviceID: server.id).first { $0.id == saved.id }?.sentence == expected,
                    "A fresh store reads the remembered title from the database: \(title)")
        try require(reopened.updateRuleRecord(id: saved.id) { $0.reason = "Keep this rule" }?.serviceToolName == title
                    && reopened.serviceRuleRows(serviceID: server.id).first { $0.id == saved.id }?.sentence == expected,
                    "Updating the rule preserves its remembered title")
        let encoded = try JSONEncoder().encode(saved)
        try require(try JSONDecoder().decode(NativeRuleRecord.self, from: encoded) == saved, "Remembered names survive record encoding")
        guard var object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
            throw NativeTaskFixture.Failure.assertion("The encoded rule is an object")
        }
        object.removeValue(forKey: "serviceToolName")
        let legacy = try JSONDecoder().decode(NativeRuleRecord.self, from: JSONSerialization.data(withJSONObject: object))
        var expectedLegacy = saved
        expectedLegacy.serviceToolName = nil
        try require(legacy == expectedLegacy, "Records encoded before remembered names still decode")
        let legacyRecord = record(server.toolID(raw), tag: server.ruleTag, statement: statement)
        guard let old = reopened.addRuleRecord(legacyRecord) else { throw NativeTaskFixture.Failure.assertion("The legacy rule saves offline") }
        try require(old.serviceToolName == nil
                    && reopened.serviceRuleRows(serviceID: server.id).first { $0.id == old.id }?.sentence == "Always allow \u{201C}\(legacyTitle ?? title)\u{201D}",
                    "An older rule strips a known service suffix or splits at the last in")
    }

    static func listKnown() throws {
        let missing = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, cleansRetiredKeys: false, writeConfiguration: { _ in })
        try require(!missing.nativeMCPServiceListKnown, "An unreadable or empty settings file doesn't count as no services")
        let absent = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { ["assistant_name": "Fixture"] },
                                 cleansRetiredKeys: false, writeConfiguration: { _ in })
        try require(absent.nativeMCPServiceListKnown, "A settings file with other settings and no services counts as no services")
        let empty = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { ["native_mcp_servers": [[String: Any]]()] },
                                cleansRetiredKeys: false, writeConfiguration: { _ in })
        try require(empty.nativeMCPServiceListKnown, "A settings file with an empty list of services counts as no services")
    }
}
