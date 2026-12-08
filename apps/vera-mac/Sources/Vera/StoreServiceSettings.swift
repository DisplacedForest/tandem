import Foundation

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

    nonisolated static func pluginsAllows(toolID: String, servers: [NativeMCPServerState]) -> Bool {
        servers.contains { server in
            let configuration = server.configuration
            guard !configuration.locked else { return false }
            if configuration.permissions.all, toolIDs(of: server).contains(toolID) { return true }
            return configuration.permissions.tools.contains { configuration.toolID($0) == toolID }
        }
    }

    func pluginsAllows(toolID: String) -> Bool { Self.pluginsAllows(toolID: toolID, servers: nativeMCP?.servers ?? []) }

    nonisolated static func offerAllows(toolID: String, tag: String?, servers: [NativeMCPServerState]) -> Bool {
        servers.contains { server in
            let configuration = server.configuration
            guard !configuration.locked else { return false }
            if configuration.permissions.tools.contains(where: { configuration.toolID($0) == toolID }) { return true }
            guard configuration.permissions.all else { return false }
            guard let tag else { return toolIDs(of: server).contains(toolID) }
            return configuration.ruleTag == tag
        }
    }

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
