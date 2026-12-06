import Combine
import Foundation
import OSLog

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
            MainActor.assumeIsolated {
                _ = self?.tagServiceRules(Self.serviceTags(servers))
                self?.sweepOwnerlessServiceRules(servers)
            }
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

    nonisolated static func departed(_ records: [NativeRuleRecord], _ departures: [NativeMCPDeparture]) -> [String] {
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
    func recoverDepartedServices() -> Int {
        guard let store = nativeRuleRecordStore else { return 0 }
        let revoked = serviceRuleRecovery.retry(store: store, source: nativeRuleSource, force: true)
        if revoked > 0 { announceRuleChange() }
        return revoked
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
        let recovery = serviceRuleRecovery
        let source = nativeRuleSource
        let store = nativeRuleRecordStore
        config.nativeMCPServicesLeft = { [weak self] departures in
            guard !departures.isEmpty else { return }
            let revoked = recovery.complete(store: store, source: source)
            if revoked > 0 { self?.announceRuleChange() }
        }
        config.nativeMCPServicesLeaving = { departures in
            try recovery.prepare(departures, store: store, source: source)
        }
        config.nativeMCPServicesStayed = { serviceIDs in
            recovery.cancel(serviceIDs, store: store, source: source)
        }
        if let serviceIDs = config.nativeMCPServiceIDs { sweepServiceRules(keeping: serviceIDs) }
        serviceListKnown = { [weak config] in config?.nativeMCPServiceListKnown ?? false }
        sweepOwnerlessServiceRules(nativeMCP?.servers ?? [])
    }

    nonisolated static func toolIDs(of server: NativeMCPServerState) -> Set<String> {
        server.configuration.declaredToolIDs.union(server.tools.map(\.id))
    }

    nonisolated static func inventoryKnown(_ server: NativeMCPServerState) -> Bool {
        guard !server.configuration.locked else { return false }
        return !server.configuration.reportsTools || (server.connected && !server.tools.isEmpty)
    }

    nonisolated static func ownerless(_ records: [NativeRuleRecord], servers: [NativeMCPServerState]) -> [String] {
        guard servers.allSatisfy(inventoryKnown) else { return [] }
        let known = servers.reduce(into: Set<String>()) { $0.formUnion(toolIDs(of: $1)) }
        return records.filter { record in
            guard record.status != .revoked, serviceToolRule(record), record.serviceTag == nil, let toolID = record.toolID else { return false }
            return !known.contains(toolID)
        }.map(\.id)
    }

    @discardableResult
    func sweepOwnerlessServiceRules(_ servers: [NativeMCPServerState]) -> Int {
        guard serviceListKnown?() == true, let store = nativeRuleRecordStore, let records = try? store.all() else { return 0 }
        return revokeServiceRules(Self.ownerless(records, servers: servers), store: store) ?? 0
    }
}

final class NativeServiceRuleRecovery: @unchecked Sendable {
    private let lock = NSLock()
    private var owed = false
    private var writing = false
    private var canceled: Set<String> = []

    private func recover(store: NativeRuleRecordStore?, source: NativeRuleSource) throws -> Int {
        guard owed, !writing else { return 0 }
        guard let store else { throw NativeRuleRecordError.notFound }
        try store.clearLeaving(Array(canceled))
        canceled.removeAll()
        let revoked = try store.finishLeaving()
        owed = false
        ChatStore.reloadRules(source, from: store)
        return revoked
    }

    private func failed(_ error: any Error, source: NativeRuleSource) {
        source.fail()
        ChatStore.rulesLog.error("service_rules_recovery_failed \(error.localizedDescription, privacy: .public)")
    }

    @discardableResult
    func retry(store: NativeRuleRecordStore?, source: NativeRuleSource, force: Bool = false) -> Int {
        lock.lock(); defer { lock.unlock() }
        owed = owed || force
        do { return try recover(store: store, source: source) }
        catch { failed(error, source: source); return 0 }
    }

    func prepare(_ departures: [NativeMCPDeparture], store: NativeRuleRecordStore?, source: NativeRuleSource) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        guard let store else {
            if departures.isEmpty { return [] }
            throw NativeRuleRecordError.notFound
        }
        do {
            owed = true
            _ = try recover(store: store, source: source)
            guard !departures.isEmpty else { return [] }
            let recorded = try store.markLeaving(departures)
            owed = !recorded.isEmpty
            writing = owed
            return recorded
        } catch {
            failed(error, source: source)
            if departures.isEmpty { return [] }
            throw error
        }
    }

    @discardableResult
    func complete(store: NativeRuleRecordStore?, source: NativeRuleSource) -> Int {
        lock.lock(); defer { lock.unlock() }
        writing = false
        owed = true
        do { return try recover(store: store, source: source) }
        catch { failed(error, source: source); return 0 }
    }

    func cancel(_ serviceIDs: [String], store: NativeRuleRecordStore?, source: NativeRuleSource) {
        guard !serviceIDs.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        writing = false
        owed = true
        canceled.formUnion(serviceIDs)
        do { _ = try recover(store: store, source: source) }
        catch { failed(error, source: source) }
    }
}
