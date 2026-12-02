import Combine
import Foundation

struct NativeMCPDeparture: Equatable, Sendable {
    let binding: String
    let toolIDs: Set<String>
}

struct NativeMCPDepartures: Equatable, Sendable {
    var services: [NativeMCPDeparture]
    var sweep: Bool

    var isEmpty: Bool { services.isEmpty && !sweep }
}

extension NativeMCPServerConfiguration {
    var binding: String { NativeMCPStandingPermission.binding(id: id, endpoint: endpoint) }
    var declaredToolIDs: Set<String> { Set(readTools.union(actTools).map(toolID)) }
}

extension ChatStore {
    static func serviceBindings(_ servers: [NativeMCPServerState]) -> [String: String] {
        var bindings: [String: String] = [:]
        for server in servers {
            let binding = server.configuration.binding
            for id in server.configuration.declaredToolIDs.union(server.tools.map(\.id)) { bindings[id] = binding }
        }
        return bindings
    }

    func ruleServiceBindings() -> [String: String] {
        Self.serviceBindings(nativeMCP?.servers ?? [])
    }

    func followServiceRuleTags() {
        serviceRuleTags = nativeMCP?.$servers.sink { [weak self] servers in
            MainActor.assumeIsolated { _ = self?.tagServiceRules(Self.serviceBindings(servers)) }
        }
    }

    @discardableResult
    func tagServiceRules(_ bindings: [String: String]) -> Int {
        guard let store = nativeRuleRecordStore, !bindings.isEmpty else { return 0 }
        let tagged: Int
        do { tagged = try store.tagServiceRules(bindings) } catch {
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
                if let binding = record.serviceBinding, binding == departure.binding { return true }
                return record.toolID.map(departure.toolIDs.contains) ?? false
            }
        }.map(\.id)
    }

    static func unbound(_ records: [NativeRuleRecord], keeping bindings: Set<String>) -> [String] {
        records.filter { record in
            guard record.status != .revoked, let binding = record.serviceBinding else { return false }
            return !bindings.contains(binding)
        }.map(\.id)
    }

    @discardableResult
    func forgetServiceRules(_ departures: [NativeMCPDeparture]) -> Int {
        guard let store = nativeRuleRecordStore, !departures.isEmpty, let records = try? store.all() else { return 0 }
        return revokeServiceRules(Self.departed(records, departures), store: store)
    }

    @discardableResult
    func sweepServiceRules(keeping bindings: Set<String>) -> Int {
        guard let store = nativeRuleRecordStore, let records = try? store.all() else { return 0 }
        return revokeServiceRules(Self.unbound(records, keeping: bindings), store: store)
    }

    private func revokeServiceRules(_ ids: [String], store: NativeRuleRecordStore) -> Int {
        guard !ids.isEmpty else { return 0 }
        let revoked: Int
        do { revoked = try store.revoke(ids: ids) } catch {
            Self.rulesLog.error("service_rules_revoke_failed \(error.localizedDescription, privacy: .public)")
            return 0
        }
        guard revoked > 0 else { return 0 }
        reloadRuleRecords()
        announceRuleChange()
        return revoked
    }
}

extension ChatStore {
    func followServiceRemovals(of config: ConfigStore) {
        config.nativeMCPServicesLeft = { [weak self, weak config] departures in
            self?.forgetServiceRules(departures.services)
            if departures.sweep, let bindings = config?.nativeMCPBindings { self?.sweepServiceRules(keeping: bindings) }
        }
        if let bindings = config.nativeMCPBindings { sweepServiceRules(keeping: bindings) }
    }
}
