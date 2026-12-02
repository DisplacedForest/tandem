import Combine
import Foundation

struct NativeMCPDeparture: Equatable, Sendable {
    let serviceID: String
    let toolIDs: Set<String>
}

enum NativeServiceRuleTag {
    static func make(id: String, endpoint: URL) -> String {
        id.lowercased() + ":" + NativeMCPStandingPermission.binding(id: id, endpoint: endpoint)
    }

    static func serviceID(_ tag: String) -> String? {
        guard let colon = tag.lastIndex(of: ":") else { return nil }
        let id = tag[..<colon]
        return id.isEmpty ? nil : id.lowercased()
    }
}

extension NativeMCPServerConfiguration {
    var ruleTag: String { NativeServiceRuleTag.make(id: id, endpoint: endpoint) }
    var declaredToolIDs: Set<String> { Set(readTools.union(actTools).map(toolID)) }
}

extension ChatStore {
    static func serviceTags(_ servers: [NativeMCPServerState]) -> [String: String] {
        var tags: [String: String] = [:]
        for server in servers {
            let tag = server.configuration.ruleTag
            for id in server.configuration.declaredToolIDs.union(server.tools.map(\.id)) { tags[id] = tag }
        }
        return tags
    }

    func ruleServiceTags() -> [String: String] {
        Self.serviceTags(nativeMCP?.servers ?? [])
    }

    func followServiceRuleTags() {
        serviceRuleTags = nativeMCP?.$servers.sink { [weak self] servers in
            MainActor.assumeIsolated { _ = self?.tagServiceRules(Self.serviceTags(servers)) }
        }
    }

    @discardableResult
    func tagServiceRules(_ tags: [String: String]) -> Int {
        guard let store = nativeRuleRecordStore, !tags.isEmpty else { return 0 }
        let tagged: Int
        do { tagged = try store.tagServiceRules(tags) } catch {
            Self.rulesLog.error("service_rules_tag_failed \(error.localizedDescription, privacy: .public)")
            return 0
        }
        guard tagged > 0 else { return 0 }
        reloadRuleRecords()
        announceRuleChange()
        return tagged
    }

    static func departed(_ records: [NativeRuleRecord], _ departures: [NativeMCPDeparture]) -> [String] {
        records.filter { record in
            guard record.status != .revoked, record.action == .serviceChanges || (record.action == nil && record.toolID != nil) else { return false }
            return departures.contains { departure in
                if let tag = record.serviceTag, let id = NativeServiceRuleTag.serviceID(tag) { return id == departure.serviceID }
                return record.toolID.map(departure.toolIDs.contains) ?? false
            }
        }.map(\.id)
    }

    static func unbound(_ records: [NativeRuleRecord], keeping serviceIDs: Set<String>) -> [String] {
        records.filter { record in
            guard record.status != .revoked, let tag = record.serviceTag, let id = NativeServiceRuleTag.serviceID(tag) else { return false }
            return !serviceIDs.contains(id)
        }.map(\.id)
    }

    @discardableResult
    func forgetServiceRules(_ departures: [NativeMCPDeparture]) -> Int {
        guard let store = nativeRuleRecordStore, !departures.isEmpty, let records = try? store.all() else { return 0 }
        guard let revoked = revokeServiceRules(Self.departed(records, departures), store: store) else { return 0 }
        clearLeaving(departures.map(\.serviceID), store: store)
        return revoked
    }

    @discardableResult
    func recoverDepartedServices() -> Int {
        guard let store = nativeRuleRecordStore else { return 0 }
        let pending: [String]
        do { pending = try store.leaving() } catch {
            Self.rulesLog.error("service_rules_recovery_failed \(error.localizedDescription, privacy: .public)")
            return 0
        }
        guard !pending.isEmpty, let records = try? store.all() else { return 0 }
        let departures = pending.map { NativeMCPDeparture(serviceID: $0, toolIDs: []) }
        guard let revoked = revokeServiceRules(Self.departed(records, departures), store: store) else { return 0 }
        clearLeaving(pending, store: store)
        return revoked
    }

    private func clearLeaving(_ serviceIDs: [String], store: NativeRuleRecordStore) {
        do { try store.clearLeaving(serviceIDs) } catch {
            Self.rulesLog.error("service_rules_clear_failed \(error.localizedDescription, privacy: .public)")
        }
    }

    @discardableResult
    func sweepServiceRules(keeping serviceIDs: Set<String>) -> Int {
        guard let store = nativeRuleRecordStore, let records = try? store.all() else { return 0 }
        return revokeServiceRules(Self.unbound(records, keeping: serviceIDs), store: store) ?? 0
    }

    private func revokeServiceRules(_ ids: [String], store: NativeRuleRecordStore) -> Int? {
        guard !ids.isEmpty else { return 0 }
        let revoked: Int
        do { revoked = try store.revoke(ids: ids) } catch {
            Self.rulesLog.error("service_rules_revoke_failed \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard revoked > 0 else { return 0 }
        reloadRuleRecords()
        announceRuleChange()
        return revoked
    }
}

extension ChatStore {
    func followServiceRemovals(of config: ConfigStore) {
        config.nativeMCPServicesLeft = { [weak self] departures in self?.forgetServiceRules(departures) }
        config.nativeMCPServicesLeaving = { [weak self] serviceIDs in
            guard let store = self?.nativeRuleRecordStore else { return [] }
            return try store.markLeaving(serviceIDs)
        }
        config.nativeMCPServicesStayed = { [weak self] serviceIDs in
            guard let store = self?.nativeRuleRecordStore else { return }
            self?.clearLeaving(serviceIDs, store: store)
        }
        if let serviceIDs = config.nativeMCPServiceIDs { sweepServiceRules(keeping: serviceIDs) }
    }
}
