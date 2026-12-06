import Foundation

struct ServiceSettingRow: Equatable, Hashable, Sendable {
    let tag: String
    let service: String
    let toolID: String?
    let name: String?

    var setting: NativeServiceSetting { NativeServiceSetting(tag: tag, toolID: toolID, allowed: false) }
}

struct ServiceRuleMove: Equatable, Sendable {
    let recordID: String
    let setting: NativeServiceSetting
}

extension ChatStore {
    func followServiceSettings(of config: ConfigStore) {
        serviceSettingWriter = { setting in config.setNativeMCPPermission(setting) }
        moveWholeToolRules(nativeMCP?.servers ?? [])
    }

    func writeServiceSetting(_ setting: NativeServiceSetting) -> Bool {
        guard let serviceSettingWriter, serviceSettingWriter(setting) else { return false }
        announceRuleChange()
        return true
    }

    nonisolated static func toolIDs(of server: NativeMCPServerState) -> Set<String> {
        server.configuration.declaredToolIDs.union(server.tools.map(\.id))
    }

    nonisolated static func settingRows(_ servers: [NativeMCPServerState]) -> [ServiceSettingRow] {
        servers.filter { !$0.configuration.locked }.flatMap { server -> [ServiceSettingRow] in
            let configuration = server.configuration
            let service = NativeToolRepair.plain(configuration.name)
            var rows: [ServiceSettingRow] = []
            if configuration.permissions.all {
                rows.append(ServiceSettingRow(tag: configuration.ruleTag, service: service, toolID: nil, name: nil))
            }
            for name in configuration.permissions.tools.sorted() {
                rows.append(ServiceSettingRow(tag: configuration.ruleTag, service: service, toolID: configuration.toolID(name), name: name))
            }
            return rows
        }
    }

    func serviceSettingRows() -> [ServiceSettingRow] { Self.settingRows(nativeMCP?.servers ?? []) }

    nonisolated static func pluginsAllows(toolID: String, servers: [NativeMCPServerState]) -> Bool {
        servers.contains { server in
            let configuration = server.configuration
            guard !configuration.locked else { return false }
            if configuration.permissions.all, toolIDs(of: server).contains(toolID) { return true }
            return configuration.permissions.tools.contains { configuration.toolID($0) == toolID }
        }
    }

    func pluginsAllows(toolID: String) -> Bool { Self.pluginsAllows(toolID: toolID, servers: nativeMCP?.servers ?? []) }

    nonisolated static func movable(_ record: NativeRuleRecord) -> Bool {
        record.status == .active && record.effect == .allow && record.action == .serviceChanges && record.scope == .everywhere
            && record.wholeTool && record.remainingUses == nil && record.expiresAt == nil
    }

    nonisolated static func wholeToolMoves(_ records: [NativeRuleRecord], servers: [NativeMCPServerState]) -> [ServiceRuleMove] {
        records.filter(movable).compactMap { record in
            guard let toolID = record.toolID else { return nil }
            let server = servers.first { server in
                !server.configuration.locked && server.connected && server.tools.contains { $0.id == toolID }
                    && (record.serviceTag == nil || record.serviceTag == server.configuration.ruleTag)
            }
            guard let server else { return nil }
            return ServiceRuleMove(recordID: record.id, setting: NativeServiceSetting(tag: server.configuration.ruleTag, toolID: toolID, allowed: true))
        }
    }

    @discardableResult
    func moveWholeToolRules(_ servers: [NativeMCPServerState]) -> Int {
        guard !movingServiceRules, let serviceSettingWriter, let store = nativeRuleRecordStore, let records = try? store.all() else { return 0 }
        let moves = Self.wholeToolMoves(records, servers: servers)
        guard !moves.isEmpty else { return 0 }
        movingServiceRules = true
        defer { movingServiceRules = false }
        var moved = 0
        var changed = false
        for move in moves {
            guard let record = records.first(where: { $0.id == move.recordID }), (try? store.revoke(id: move.recordID)) == true else { continue }
            changed = true
            if serviceSettingWriter(move.setting) {
                moved += 1
            } else {
                var kept = record
                kept.id = UUID().uuidString.lowercased()
                kept.originMessageID = nil
                kept.originToolCallID = nil
                _ = try? store.add(kept)
            }
        }
        guard changed else { return 0 }
        reloadRuleRecords()
        announceRuleChange()
        return moved
    }
}
