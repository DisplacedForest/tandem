import SwiftUI

/// Reads and writes `~/.vera/config.json` — the single on-disk config the app and its clients
/// share. Values are flat string keys; unknown keys in the file are preserved on save.
/// Environment variables always win over file values at resolve time (the file is the editable
/// layer underneath).
enum ConfigFile {
    static var defaultURL: URL { AppLocations.current.configFile }

    static func read(at url: URL = defaultURL) -> [String: Any] {
        AppLocations.refuseRealSettings(url)
        AppLocations.refuseRealFile(url)
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    /// Atomic write, creating the parent directory if needed.
    static func write(_ raw: [String: Any], at url: URL = defaultURL) throws {
        AppLocations.refuseRealSettings(url)
        AppLocations.refuseRealFile(url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: raw, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .atomic)
    }
}

@MainActor
final class ConfigStore: ObservableObject {
    /// Raw file contents. String values are editable in Settings; unknown keys are preserved.
    @Published private(set) var raw: [String: Any]
    @Published var showOnboarding: Bool
    @Published var nativeSettings: NativeChatSettings {
        didSet {
            nativeMCP.setEnabled(nativeSettings.enabledToolIDs)
            if followsSavedProfiles { NativeSavedProfiles.follow(nativeSettings.profiles) }
        }
    }
    private var followsSavedProfiles = false

    func followSavedProfiles() {
        followsSavedProfiles = true
        NativeSavedProfiles.follow(nativeSettings.profiles)
    }
    let nativeMCP: NativeMCPManager
    private let nativeMCPAddresses: NativeMCPAddressBook
    private let nativeMCPAsking: NativeCredentialAsking
    @Published var nativeMCPConfigurationError: String?
    @Published var companionShortcutProblem: String?
    @Published var companionActiveShortcut: CompanionShortcut?
    private var nativeMCPReplacement: Task<Void, Never>?
    var nativeMCPServicesLeft: (@MainActor ([NativeMCPDeparture]) -> Void)?
    var nativeMCPServicesLeaving: (@MainActor ([NativeMCPDeparture]) throws -> [String])?
    var nativeMCPServicesStayed: (@MainActor ([String]) -> Void)?
    private var nativeMCPListRead = false
    private var nativeMCPListAbsent = false
    private var nativeMCPListWritten = false
    static let tokenLost = "The change couldn't be saved, and the service's token couldn't be put back in your keychain. The service needs its token again."
    @Published private var nativeAPIKeys: [String: String]
    @Published var visionBridgeAPIKey: String {
        didSet {
            if oldValue != visionBridgeAPIKey { queueCredential(visionBridgeAPIKey, for: Self.visionBridgeCredentialID) }
        }
    }
    @Published private(set) var credentialError: String?
    @Published private(set) var capabilityTools: NativeCapabilityToolCatalog
    private let credentialStore: any NativeCredentialStore
    private let writeConfiguration: ([String: Any]) throws -> Void
    private let readConfiguration: () -> [String: Any]
    private var savedCredentials: [String: String]
    private var piCommittedSettings: NativeChatSettings
    private var piCommittedCredentials: [String: String]
    private var piCredentialIdentities: [String: String]
    private var piCommitValid = true
    private var unavailableCredentials: Set<String>
    private var pendingCredentials: [String: String] = [:]
    private var legacyCredentials: [String: String] = [:]
    private var blockedLegacyMigrationID: String?
    private var entryProfileID: String?
    private var entryCredentialRemovalID: String?

    static let visionBridgeCredentialID = "vision-bridge"
    static let memoryCredentialID = "memory-endpoint"
    private var memoryCredentialLoaded = false
    private var memoryCredentialReadFailed = false
    private var memoryMigrationAwaitingCredential = false
    private var migratedMemoryEndpointSnapshot: NativeMemoryEndpointSettings?
    nonisolated(unsafe) static var memoryEnvironmentOverride: [String: String]?

    static var memoryEnvironment: [String: String] {
        memoryEnvironmentOverride ?? ProcessInfo.processInfo.environment
    }
    @Published var memoryEndpointAPIKey: String {
        didSet {
            if oldValue != memoryEndpointAPIKey { queueCredential(memoryEndpointAPIKey, for: Self.memoryCredentialID) }
        }
    }

    static let envNames: [String: String] = [
        "model_base": "VERA_MODEL_BASE", "model_api_key": "VERA_MODEL_API_KEY",
        "model": "VERA_MODEL", "completions_url": "VERA_COMPLETIONS_URL",
        "vera_api_base": "VERA_API_BASE",
        "owner_name": "VERA_OWNER_NAME", "assistant_name": "VERA_ASSISTANT_NAME",
        "chat_template_kwargs": "VERA_CHAT_TEMPLATE_KWARGS",
        NativeImageTools.configKey: NativeImageTools.envName,
        NativeWebSearch.configKey: NativeWebSearch.envName,
    ]

    static let retiredKeys = ["base", "api_key", "owui_email", "owui_password"]

    static func cleansRetiredKeys(_ mode: LaunchPlan.Mode, headless: Bool) -> Bool {
        mode == .app && !headless
    }

    static var cleansRetiredKeysInThisRun: Bool { cleansRetiredKeys(LaunchPlan.current, headless: AppLocations.isHeadless) }

    init(credentialStore: any NativeCredentialStore = AppLocations.credentialStore(),
         readConfiguration: @escaping () -> [String: Any] = { ConfigFile.read() },
         nativeMCP injectedMCP: NativeMCPManager? = nil,
         cleansRetiredKeys: Bool = ConfigStore.cleansRetiredKeysInThisRun,
         writeConfiguration: @escaping ([String: Any]) throws -> Void = { try ConfigFile.write($0) }) {
        let asking = injectedMCP?.asking ?? NativeCredentialAsking()
        nativeMCPAsking = asking
        let book = NativeMCPAddressBook(store: NativeAskingCredentialStore(base: credentialStore, asking: asking))
        nativeMCPAddresses = book
        self.readConfiguration = readConfiguration
        let loaded = readConfiguration()
        let settings = NativeChatSettings.load(from: loaded)
        var keys: [String: String] = [:]
        var unavailable: Set<String> = []
        let memoryEndpointWanted = settings.memoryEndpoint.isConfigured
            || Self.memoryEnvironment["VERA_MEMORY_BASE"]?.isEmpty == false
        let startupCredentialIDs = settings.profiles.map(\.id) + [Self.visionBridgeCredentialID]
            + (memoryEndpointWanted ? [Self.memoryCredentialID] : [])
        for id in Set(startupCredentialIDs) {
            do { if let value = try credentialStore.readForStartup(for: id) { keys[id] = value } }
            catch { unavailable.insert(id) }
        }
        var cleaned = loaded
        for key in Self.retiredKeys { cleaned.removeValue(forKey: key) }
        let migratedMemoryEndpoint = NativeChatSettings.needsMemoryEndpointMigration(loaded) && settings.memoryEndpoint.isConfigured
        if cleaned.count != loaded.count && cleansRetiredKeys { try? writeConfiguration(cleaned) }
        if let rows = cleaned["native_mcp_servers"] as? [[String: Any]] {
            let resolved = book.resolved(rows)
            cleaned["native_mcp_servers"] = resolved
            if cleansRetiredKeys {
                book.saveEach(resolved)
                let stripped = book.stripped(cleaned)
                if !NSDictionary(dictionary: stripped).isEqual(to: loaded) { try? writeConfiguration(stripped) }
                book.prune(resolved)
            }
        } else if cleansRetiredKeys, !loaded.isEmpty, loaded["native_mcp_servers"] == nil {
            book.prune([])
        }
        raw = cleaned
        nativeMCPListRead = loaded["native_mcp_servers"] is [[String: Any]]
        nativeMCPListAbsent = !loaded.isEmpty && loaded["native_mcp_servers"] == nil
        nativeMCP = injectedMCP ?? NativeMCPManager(raw: cleaned, enabled: settings.enabledToolIDs, tokens: credentialStore, asking: asking)
        nativeSettings = settings
        nativeAPIKeys = keys
        savedCredentials = keys
        piCommittedCredentials = keys
        piCredentialIdentities = keys.mapValues { piHash(Data($0.utf8)) }
        piCommittedSettings = settings
        unavailableCredentials = unavailable
        visionBridgeAPIKey = keys[Self.visionBridgeCredentialID] ?? ""
        memoryEndpointAPIKey = keys[Self.memoryCredentialID] ?? ""
        capabilityTools = NativeCapabilityTools.catalog(reservedNames: ChatStore.builtInToolNames)
        self.credentialStore = credentialStore
        self.writeConfiguration = { value in
            try writeConfiguration(book.checked(value, over: readConfiguration()))
        }
        credentialError = unavailable.isEmpty ? nil : NativeCredentialError.read.localizedDescription
        showOnboarding = !settings.hasValidConfiguration
            && settings.onboardingState != .skipped
            && settings.onboardingState != .complete
        if let profile = settings.activeProfile, keys[profile.id] == nil,
           let legacy = loaded["model_api_key"] as? String, !legacy.isEmpty {
            if unavailable.contains(profile.id) { blockedLegacyMigrationID = profile.id }
            else {
                nativeAPIKeys[profile.id] = legacy
                legacyCredentials[profile.id] = legacy
            }
        }
        if migratedMemoryEndpoint, keys[Self.memoryCredentialID] == nil {
            if let profile = settings.activeProfile, let chatKey = nativeAPIKeys[profile.id], !chatKey.isEmpty,
               !unavailable.contains(Self.memoryCredentialID) {
                nativeAPIKeys[Self.memoryCredentialID] = chatKey
                legacyCredentials[Self.memoryCredentialID] = chatKey
                memoryEndpointAPIKey = chatKey
            } else if let profile = settings.activeProfile, unavailable.contains(profile.id) || unavailable.contains(Self.memoryCredentialID) {
                memoryMigrationAwaitingCredential = true
                migratedMemoryEndpointSnapshot = settings.memoryEndpoint
            }
        }
        memoryCredentialLoaded = memoryEndpointWanted && !unavailable.contains(Self.memoryCredentialID)
        memoryCredentialReadFailed = memoryEndpointWanted && unavailable.contains(Self.memoryCredentialID)
        nativeMCPConfigurationError = nativeMCP.configurationError
        if cleansRetiredKeys { nativeMCP.unmovedAddresses = book.exposed(nativeMCPServerRows) }
        nativeMCP.unlock = { [weak self] id in self?.unlockNativeMCP(id) ?? false }
        nativeMCP.keepConnected()
        nativeMCP.keepsConnection = { [weak self] id, stays in self?.rememberNativeMCPConnection(id, stays) ?? false }
        nativeMCP.authority.access.keepMarked { [weak self] id, names in await self?.rememberNativeMCPAsks(id, names) ?? false }
    }

    var nativeMCPServerRows: [[String: Any]] { raw["native_mcp_servers"] as? [[String: Any]] ?? [] }

    func unlockNativeMCP(_ id: String) -> Bool {
        let rows = nativeMCPServerRows
        guard let index = rows.firstIndex(where: { NativeMCPAddressBook.identity($0) == id.lowercased() }), NativeMCPAddressBook.unresolved(rows[index]) else { return true }
        var resolved = rows
        resolved[index] = nativeMCPAddresses.resolved([rows[index]])[0]
        guard !NativeMCPAddressBook.unresolved(resolved[index]) else { return false }
        let (servers, failure) = NativeMCPServerConfiguration.load(["native_mcp_servers": resolved])
        guard failure == nil else { return false }
        raw["native_mcp_servers"] = resolved
        let retired = nativeMCP.applyConfigurationSynchronously(servers)
        let previous = nativeMCPReplacement
        let manager = nativeMCP
        nativeMCPReplacement = Task {
            await previous?.value
            await manager.retireConfiguration(retired)
        }
        return true
    }

    func replaceNativeMCPServers(_ rows: [[String: Any]]) throws {
        try nativeMCPAsking.during { try commitNativeMCPServers(rows, pruning: []) }
    }

    func addNativeMCPServer(_ row: [String: Any]) throws {
        let rows = nativeMCPServerRows
        try nativeMCPAsking.during { try commitNativeMCPServers(rows + [row], pruning: []) }
    }

    func updateNativeMCPServer(_ row: [String: Any]) throws {
        var rows = nativeMCPServerRows
        guard let id = (row["id"] as? String)?.lowercased(),
              let index = rows.firstIndex(where: { ($0["id"] as? String)?.lowercased() == id }) else {
            throw NativeToolError.failed("That service is no longer connected.")
        }
        let before = nativeMCPToolIDs(serverID: id)
        let after = Set(NativeMCPServerConfiguration.load(["native_mcp_servers": [row]]).0.flatMap { server in server.readTools.union(server.actTools).map(server.toolID) })
        var row = row
        if row["url"] as? String != rows[index]["url"] as? String || row["authentication"] as? String != rows[index]["authentication"] as? String {
            row.removeValue(forKey: "stays_connected")
        }
        if row["url"] as? String != rows[index]["url"] as? String { row.removeValue(forKey: "permissions") }
        rows[index] = row
        try nativeMCPAsking.during { try commitNativeMCPServers(rows, pruning: before.subtracting(after)) }
    }

    func rememberNativeMCPConnection(_ id: String, _ stays: Bool) -> Bool {
        var rows = nativeMCPServerRows
        guard let index = rows.firstIndex(where: { ($0["id"] as? String)?.lowercased() == id.lowercased() }) else { return false }
        guard (rows[index]["stays_connected"] as? Bool ?? false) != stays else { return true }
        guard NSDictionary(dictionary: readConfiguration()).isEqual(to: nativeMCPAddresses.stripped(raw)) else { return false }
        if stays { rows[index]["stays_connected"] = true } else { rows[index].removeValue(forKey: "stays_connected") }
        do { try commitNativeMCPServers(rows, pruning: []); return true } catch { return false }
    }

    func rememberNativeMCPAsks(_ id: String, _ names: Set<String>) -> Bool {
        var rows = nativeMCPServerRows
        guard let index = rows.firstIndex(where: { ($0["id"] as? String)?.lowercased() == id.lowercased() }) else { return false }
        let reads = Set(rows[index]["read_tools"] as? [String] ?? [])
        let asks = rows[index]["asks_tools"] as? [String] ?? []
        let added = names.intersection(reads).subtracting(asks).sorted()
        guard !added.isEmpty else { return true }
        guard NSDictionary(dictionary: readConfiguration()).isEqual(to: nativeMCPAddresses.stripped(raw)) else { return false }
        rows[index]["asks_tools"] = asks + added
        do { try commitNativeMCPServers(rows, pruning: []); return true } catch { return false }
    }

    func setNativeMCPPermission(_ setting: NativeServiceSetting) -> Bool {
        var rows = nativeMCPServerRows
        let servers = rows.map { NativeMCPServerConfiguration.load(["native_mcp_servers": [$0]]).0.first }
        guard let index = servers.firstIndex(where: { $0.map { !$0.locked && $0.ruleTag == setting.tag } ?? false }),
              let server = servers[index], !NativeMCPAddressBook.unresolved(rows[index]) else { return false }
        var name: String?
        if let toolID = setting.toolID {
            let known = Array(server.readTools) + Array(server.actTools) + server.permissions.tools
                + nativeMCP.servers.filter { $0.id == server.id }.flatMap { $0.tools.map(\.remoteName) }
            guard let found = known.first(where: { server.toolID($0) == toolID }) else { return false }
            name = found
        }
        let next = server.permissions.setting(name, allowed: setting.allowed)
        guard NSDictionary(dictionary: readConfiguration()).isEqual(to: nativeMCPAddresses.stripped(raw)) else { return false }
        guard next != server.permissions else { return true }
        rows[index] = next.applying(to: rows[index])
        do { try commitNativeMCPServers(rows, pruning: []); return true } catch { return false }
    }

    func setNativeMCPTool(_ record: NativeMCPToolRecord, enabled: Bool) throws {
        var rows = nativeMCPServerRows
        guard let index = rows.firstIndex(where: { ($0["id"] as? String)?.lowercased() == record.server.id }) else {
            throw NativeToolError.failed("That service is no longer connected.")
        }
        var off = Set(rows[index]["off_tools"] as? [String] ?? [])
        if enabled { off.remove(record.remoteName) } else { off.insert(record.remoteName) }
        if off.isEmpty { rows[index].removeValue(forKey: "off_tools") } else { rows[index]["off_tools"] = off.sorted() }
        try nativeMCPAsking.during { try commitNativeMCPServers(rows, pruning: []) }
    }

    func removeNativeMCPServer(id: String) throws {
        let id = id.lowercased()
        let rows = nativeMCPServerRows
        let remaining = rows.filter { ($0["id"] as? String)?.lowercased() != id }
        guard remaining.count < rows.count else { throw NativeToolError.failed("That service is no longer connected.") }
        try nativeMCPAsking.during { try commitNativeMCPServers(remaining, pruning: nativeMCPToolIDs(serverID: id)) }
    }

    private func commitNativeMCPServers(_ rows: [[String: Any]], pruning stale: Set<String>) throws {
        let rows = rows.map { row -> [String: Any] in
            guard let asks = row["asks_tools"] as? [String] else { return row }
            var row = row
            let reads = Set(row["read_tools"] as? [String] ?? [])
            let kept = asks.filter(reads.contains)
            if kept.isEmpty { row.removeValue(forKey: "asks_tools") } else { row["asks_tools"] = kept }
            return row
        }
        let (servers, failure) = NativeMCPServerConfiguration.load(["native_mcp_servers": rows])
        if let failure { throw NativeToolError.failed(failure) }
        let departing = nativeMCPDepartures(leaving: servers)
        var updated = raw
        if rows.isEmpty { updated.removeValue(forKey: "native_mcp_servers") } else { updated["native_mcp_servers"] = rows }
        if !stale.isEmpty, var nativeChat = updated["native_chat"] as? [String: Any],
           let saved = nativeChat["enabledToolIDs"] as? [String], !stale.isDisjoint(with: saved) {
            nativeChat["enabledToolIDs"] = saved.filter { !stale.contains($0) }
            updated["native_chat"] = nativeChat
        }
        let recorded: [String]
        do { recorded = try nativeMCPServicesLeaving?(departing) ?? [] }
        catch { throw NativeToolError.failed("The change couldn't be saved, so nothing was changed. Try again.") }
        do {
            let addresses: [String: String?]
            do { addresses = try nativeMCPAddresses.saveAddresses(rows) }
            catch { throw NativeToolError.failed("The service's address couldn't be saved in your keychain, so nothing was changed. Try again.") }
            let removed: [String: String]
            do { removed = try nativeMCP.tokens(leaving: servers) }
            catch {
                nativeMCPAddresses.undo(addresses)
                throw NativeToolError.failed("The saved token couldn't be read from your keychain, so nothing was changed. Disconnect the service first, then try again.")
            }
            do { try nativeMCP.forgetTokens(leaving: servers) }
            catch {
                nativeMCPAddresses.undo(addresses)
                guard nativeMCP.restoreTokens(removed) else { throw NativeToolError.failed(Self.tokenLost) }
                throw NativeToolError.failed("The saved token couldn't be removed from your keychain, so nothing was changed. Try again.")
            }
            do { try writeConfiguration(updated) }
            catch {
                nativeMCPAddresses.undo(addresses)
                guard nativeMCP.restoreTokens(removed) else { throw NativeToolError.failed(Self.tokenLost) }
                throw NativeToolError.failed("The connected services could not be saved. Try again.")
            }
        } catch {
            nativeMCPServicesStayed?(recorded)
            throw error
        }
        raw = updated
        nativeMCPListRead = true
        nativeMCPListWritten = true
        if !departing.isEmpty { nativeMCPServicesLeft?(departing) }
        nativeMCPAddresses.prune(rows)
        nativeMCP.unmovedAddresses = nativeMCPAddresses.exposed(rows)
        nativeMCPConfigurationError = nil
        let pruned = stale.intersection(nativeSettings.enabledToolIDs)
        if !pruned.isEmpty {
            var settings = nativeSettings
            settings.enabledToolIDs.subtract(pruned)
            nativeSettings = settings
        }
        let retired = nativeMCP.applyConfigurationSynchronously(servers)
        let previous = nativeMCPReplacement
        let manager = nativeMCP
        nativeMCPReplacement = Task {
            await previous?.value
            await manager.retireConfiguration(retired)
        }
    }

    func settleNativeMCP() async {
        await nativeMCPReplacement?.value
    }

    var nativeMCPServiceListKnown: Bool {
        guard nativeMCPConfigurationError == nil else { return false }
        return nativeMCPServiceIDs != nil || ((nativeMCPListAbsent || nativeMCPListRead) && nativeMCPServerRows.isEmpty)
    }

    var nativeMCPServiceIDs: Set<String>? {
        guard nativeMCPListRead, nativeMCPConfigurationError == nil else { return nil }
        let rows = nativeMCPServerRows
        if rows.isEmpty { return nativeMCPListWritten ? [] : nil }
        return Self.nativeMCPServiceIDs(rows)
    }

    static func nativeMCPServiceIDs(_ rows: [[String: Any]]) -> Set<String>? {
        guard !rows.isEmpty else { return nil }
        var ids: Set<String> = []
        for row in rows {
            guard let id = row["id"] as? String, UUID(uuidString: id) != nil else { return nil }
            ids.insert(id.lowercased())
        }
        return ids
    }

    private func nativeMCPDepartures(leaving next: [NativeMCPServerConfiguration]) -> [NativeMCPDeparture] {
        Self.nativeMCPDepartures(nativeMCPServerRows, leaving: next) { nativeMCPToolIDs(serverID: $0) }
    }

    static func nativeMCPDepartures(_ rows: [[String: Any]], leaving next: [NativeMCPServerConfiguration],
                                    toolIDs: (String) -> Set<String>) -> [NativeMCPDeparture] {
        NativeMCPServerConfiguration.load(["native_mcp_servers": rows]).0.compactMap { old in
            let identity = old.id.lowercased()
            let kept = next.first { $0.id.lowercased() == identity }
            if let kept {
                let departs = old.locked ? !kept.locked : !kept.locked && kept.endpoint != old.endpoint
                guard departs else { return nil }
            }
            let before = old.locked ? [] : toolIDs(old.id)
            let after = kept?.declaredToolIDs ?? []
            return NativeMCPDeparture(serviceID: identity, toolIDs: before.union(after))
        }
    }

    private func nativeMCPToolIDs(serverID: String) -> Set<String> {
        let configured = NativeMCPServerConfiguration.load(raw).0.filter { $0.id == serverID }
        let declared = configured.flatMap { server in server.readTools.union(server.actTools).map(server.toolID) }
        let discovered = nativeMCP.servers.filter { $0.id == serverID }.flatMap { $0.tools.map(\.id) }
        return Set(declared + discovered)
    }

    subscript(_ key: String) -> String {
        get { (raw[key] as? String) ?? "" }
        set {
            if newValue.isEmpty { raw.removeValue(forKey: key) } else { raw[key] = newValue }
        }
    }

    /// A SwiftUI binding onto one file key (edits are in-memory until `save()`).
    func binding(_ key: String) -> Binding<String> {
        Binding(get: { self[key] }, set: { self[key] = $0 })
    }

    /// The app-wide appearance override from the `appearance` key: `"light"`/`"dark"` pin a
    /// scheme, anything else follows the system (nil).
    var colorSchemeOverride: ColorScheme? {
        switch self["appearance"] {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    /// The active environment override for a key, if one is set (it wins over the file value).
    func envOverride(_ key: String) -> String? {
        guard let name = Self.envNames[key] else { return nil }
        let env = ProcessInfo.processInfo.environment
        if let v = env[name], !v.isEmpty { return name }
        return nil
    }

    /// Persist the current values to disk.
    private func queueCredential(_ value: String, for id: String) {
        if !unavailableCredentials.contains(id), value == (savedCredentials[id] ?? "") {
            pendingCredentials.removeValue(forKey: id)
        } else { pendingCredentials[id] = value }
        if id == entryCredentialRemovalID { entryCredentialRemovalID = nil }
        legacyCredentials.removeValue(forKey: id)
        if id == blockedLegacyMigrationID { blockedLegacyMigrationID = nil }
    }

    var onSaved: (() -> Void)?

    func save() throws {
        piCommitValid = false
        if let id = entryCredentialRemovalID, untouchedEntryProfileID != id,
           nativeSettings.profiles.contains(where: { $0.id == id }) {
            if pendingCredentials[id] == "" { pendingCredentials.removeValue(forKey: id) }
            entryCredentialRemovalID = nil
        }
        if let id = untouchedEntryProfileID { queueEntryCredentialRemoval(id) }
        let piCredentialsChanged = Set(pendingCredentials.keys).union(legacyCredentials.keys)
        do {
            if blockedLegacyMigrationID != nil { throw NativeCredentialError.read }
            for id in pendingCredentials.keys.sorted() {
                guard let value = pendingCredentials[id] else { continue }
                try credentialStore.set(value.isEmpty ? nil : value, for: id)
                savedCredentials[id] = value
                piCredentialIdentities[id] = value.isEmpty ? nil : piHash(Data(value.utf8))
                unavailableCredentials.remove(id)
                pendingCredentials.removeValue(forKey: id)
                if id == entryCredentialRemovalID { entryCredentialRemovalID = nil }
            }
            for id in legacyCredentials.keys.sorted() {
                guard let value = legacyCredentials[id] else { continue }
                try credentialStore.addIfAbsent(value, for: id)
                savedCredentials[id] = value
                piCredentialIdentities[id] = value.isEmpty ? nil : piHash(Data(value.utf8))
                legacyCredentials.removeValue(forKey: id)
            }
            credentialError = unavailableCredentials.isEmpty ? nil : NativeCredentialError.read.localizedDescription
        } catch {
            credentialError = (error as? NativeCredentialError)?.localizedDescription ?? NativeCredentialError.write.localizedDescription
            throw (error as? NativeCredentialError) ?? NativeCredentialError.write
        }
        let persisted = settingsWithoutUntouchedEntryProfile
        var merged = persisted.merging(into: raw)
        if memoryMigrationAwaitingCredential, savedCredentials[Self.memoryCredentialID] == nil,
           let snapshot = migratedMemoryEndpointSnapshot,
           nativeSettings.memoryEndpoint.baseURL == snapshot.baseURL,
           nativeSettings.memoryEndpoint.rerankModel == snapshot.rerankModel {
            if var nativeChat = merged["native_chat"] as? [String: Any] {
                nativeChat.removeValue(forKey: "memoryEndpoint")
                merged["native_chat"] = nativeChat
            }
        } else {
            memoryMigrationAwaitingCredential = false
            migratedMemoryEndpointSnapshot = nil
        }
        var revisions = raw["pi_profile_revisions"] as? [String: String] ?? [:]
        for profile in persisted.profiles {
            let previous = piCommittedSettings.profiles.first { $0.id == profile.id }
            if revisions[profile.id] == nil || previous?.baseURL != profile.baseURL || previous?.selectedModel != profile.selectedModel || piCredentialsChanged.contains(profile.id) || piCommittedCredentials[profile.id] != savedCredentials[profile.id] {
                revisions[profile.id] = UUID().uuidString.lowercased()
            }
        }
        merged["pi_profile_revisions"] = revisions
        try writeConfiguration(merged)
        nativeMCP.unmovedAddresses = nativeMCPAddresses.exposed(merged["native_mcp_servers"] as? [[String: Any]] ?? [])
        piCommittedSettings = persisted
        piCommittedCredentials = savedCredentials
        piCommitValid = true
        raw = merged
        capabilityTools = NativeCapabilityTools.catalog(reservedNames: ChatStore.builtInToolNames)
        onSaved?()
    }

    enum PiConnectionError: Error, Equatable {
        case profile, credentialAccess, credentialMissing, credentialFormat, credentialChanged
    }

    func piConnectSelectedProfile() throws -> PiSelectedProfileBinding {
        let binding: PiSelectedProfileBinding
        do { binding = try piSelectedProfileConfiguration() }
        catch { throw PiConnectionError.profile }
        let id = binding.profileID
        let credential: String?
        do { credential = try credentialStore.readForStartup(for: id) }
        catch NativeCredentialError.format {
            piClearCachedCredential(id, unavailable: true)
            throw PiConnectionError.credentialFormat
        } catch {
            piClearCachedCredential(id, unavailable: true)
            throw PiConnectionError.credentialAccess
        }
        guard let credential, !credential.isEmpty else {
            piClearCachedCredential(id, unavailable: false)
            throw PiConnectionError.credentialMissing
        }
        guard credential.utf8.count <= 4096, !credential.contains("\r"), !credential.contains("\n") else {
            piClearCachedCredential(id, unavailable: true)
            throw PiConnectionError.credentialFormat
        }
        let identity = piHash(Data(credential.utf8))
        if let expected = piCredentialIdentities[id], expected != identity {
            piClearCachedCredential(id, unavailable: true)
            throw PiConnectionError.credentialChanged
        }
        piCredentialIdentities[id] = identity
        nativeAPIKeys[id] = credential
        savedCredentials[id] = credential
        piCommittedCredentials[id] = credential
        unavailableCredentials.remove(id)
        credentialError = unavailableCredentials.isEmpty ? nil : NativeCredentialError.read.localizedDescription
        return binding
    }

    private func piClearCachedCredential(_ id: String, unavailable: Bool) {
        nativeAPIKeys.removeValue(forKey: id)
        savedCredentials.removeValue(forKey: id)
        piCommittedCredentials.removeValue(forKey: id)
        if unavailable { unavailableCredentials.insert(id) }
        else { unavailableCredentials.remove(id) }
        credentialError = unavailableCredentials.isEmpty ? nil : NativeCredentialError.read.localizedDescription
    }

    private func piSelectedProfileConfiguration() throws -> PiSelectedProfileBinding {
        guard piCommitValid, let committed = piCommittedSettings.activeProfile,
              let current = nativeSettings.activeProfile,
              committed.id == current.id, committed.baseURL == current.baseURL,
              piCommittedSettings.profiles.filter({ $0.id == committed.id }).count == 1,
              nativeSettings.profiles.filter({ $0.id == current.id }).count == 1,
              committed.selectedModel == current.selectedModel,
              pendingCredentials[committed.id] == nil, legacyCredentials[committed.id] == nil,
              blockedLegacyMigrationID != committed.id else { throw PiBrokerError.unauthorized }
        let initial = Array(piHash(Data([committed.id, committed.baseURL, committed.selectedModel].joined(separator: "\n").utf8)).prefix(32))
        let derived = [String(initial[0..<8]), String(initial[8..<12]), String(initial[12..<16]), String(initial[16..<20]), String(initial[20..<32])].joined(separator: "-")
        let revision = (raw["pi_profile_revisions"] as? [String: String])?[committed.id] ?? derived
        return try PiSelectedProfileBinding(profileID: committed.id, revision: revision, endpoint: committed.baseURL, model: committed.selectedModel)
    }

    func piSelectedProfileBinding() throws -> PiSelectedProfileBinding {
        let binding = try piSelectedProfileConfiguration()
        let id = binding.profileID
        guard !unavailableCredentials.contains(id),
              let key = piCommittedCredentials[id], !key.isEmpty,
              key == savedCredentials[id], key == nativeAPIKeys[id],
              key.utf8.count <= 4096, !key.contains("\r"), !key.contains("\n") else { throw PiBrokerError.unauthorized }
        return binding
    }

    func piSelectedProfileOperation(binding: PiSelectedProfileBinding, admission: NativeInferenceAdmission,
                                    accounting: PiSharedAccounting, transport: @escaping PiProviderSend) throws -> PiSelectedProfileOperation {
        try piCheck(try piSelectedProfileBinding() == binding, .unauthorized)
        return PiSelectedProfileOperation(binding: binding, admission: admission, accounting: accounting, validate: { [weak self] in
            guard let self else { throw PiBrokerError.unavailable }
            try await self.piValidate(binding)
        }) { [weak self] request, body in
            guard let self else { throw PiNoSpendRejection(error: PiBrokerError.unavailable) }
            return try await self.piSend(binding: binding, request: request, body: body, transport: transport)
        }
    }

    private func piValidate(_ binding: PiSelectedProfileBinding) throws {
        try piCheck(try piSelectedProfileBinding() == binding, .unauthorized)
    }

    private func piSend(binding: PiSelectedProfileBinding, request: PiModelRequest, body: Data,
                        transport: @escaping PiProviderSend) async throws -> (Data, Int) {
        try await request.validateHostTools()
        let key: String
        do {
            try piCheck(try piSelectedProfileBinding() == binding, .unauthorized)
            guard let committed = piCommittedCredentials[binding.profileID] else { throw PiBrokerError.unauthorized }
            key = committed
            try piCheck(!piContainsCredential(body, key: key), .unauthorized)
        } catch { throw PiNoSpendRejection(error: error) }
        var outgoing = URLRequest(url: binding.endpoint.appendingPathComponent("chat/completions"))
        outgoing.httpMethod = "POST"
        outgoing.httpBody = body
        outgoing.timeoutInterval = 30
        outgoing.setValue("application/json", forHTTPHeaderField: "Content-Type")
        outgoing.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        do { try await request.memoryAuthority?.validate(request) } catch where !(error is CancellationError) { throw PiNoSpendRejection(error: error) }
        try Task.checkCancellation()
        let response = try await transport(outgoing, request)
        try piCheck(try piSelectedProfileBinding() == binding, .unauthorized)
        try piCheck(!piContainsCredential(response.0, key: key), .unauthorized)
        if response.1 == 200 {
            let typed = try PiProviderCodec.reply(PiValue.piRead(response.0), request: request, model: binding.model)
            try piCheck(!piContainsCredential(typed.piData(), key: key), .unauthorized)
        }
        return response
    }

    private func piContainsCredential(_ data: Data, key: String) -> Bool {
        if data.range(of: Data(key.utf8)) != nil { return true }
        func contains(_ value: Any, depth: Int = 0) -> Bool {
            if let text = value as? String {
                if text.contains(key) { return true }
                if depth < 4, let nested = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) { return contains(nested, depth: depth + 1) }
            }
            if let list = value as? [Any] { return list.contains { contains($0, depth: depth) } }
            if let object = value as? [String: Any] { return object.contains { $0.key.contains(key) || contains($0.value, depth: depth) } }
            return false
        }
        guard let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return false }
        return contains(value)
    }

    func piProviderMetadata(binding: PiSelectedProfileBinding, path: String, http: PiProviderHTTP) async throws -> Data {
        try piValidate(binding)
        try piCheck(["models", "key"].contains(path), .unauthorized)
        guard let key = piCommittedCredentials[binding.profileID] else { throw PiBrokerError.unauthorized }
        var outgoing = URLRequest(url: binding.endpoint.appendingPathComponent(path))
        outgoing.httpMethod = "GET"
        outgoing.timeoutInterval = 30
        outgoing.setValue("application/json", forHTTPHeaderField: "Accept")
        outgoing.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let (data, _) = try await http.send(outgoing)
        try piValidate(binding)
        try piCheck(!piContainsCredential(data, key: key), .unauthorized)
        return data
    }

    func reloadCapabilityTools() {
        capabilityTools = NativeCapabilityTools.catalog(reservedNames: ChatStore.builtInToolNames)
    }

    var nativeResolved: NativeChatConfig? {
        let env = ProcessInfo.processInfo.environment
        let profile = nativeSettings.activeProfile
        let rawBase = env["VERA_MODEL_BASE"]?.nilIfBlank ?? profile?.baseURL.nilIfBlank
        let model = env["VERA_MODEL"]?.nilIfBlank ?? profile?.selectedModel.nilIfBlank
        guard let rawBase,
              let base = URL(string: rawBase),
              base.scheme == "http" || base.scheme == "https",
              base.lastPathComponent == "v1",
              let model else { return nil }
        let apiKey = env["VERA_MODEL_API_KEY"]?.nilIfBlank
            ?? profile.flatMap { nativeAPIKeys[$0.id]?.nilIfBlank }
        let kwargs = env["VERA_CHAT_TEMPLATE_KWARGS"]?.nilIfBlank
            ?? self["chat_template_kwargs"].nilIfBlank
        let capability = nativeSettings.resolveCapabilities(model: model).profile
        let options = NativeChatRequestOptions.resolve(
            overrides: nativeSettings.parameterOverrides(profileID: profile?.id, model: model),
            profile: capability,
            savedTemplateKwargs: self["chat_template_kwargs"].nilIfBlank,
            environmentTemplateKwargs: env["VERA_CHAT_TEMPLATE_KWARGS"]?.nilIfBlank)
        return NativeChatConfig(
            baseURL: base, apiKey: apiKey, model: model, chatTemplateKwargs: kwargs,
            streaming: capability.supportsStreaming && (options.streamingOverride ?? true),
            options: options)
    }

    var activeNativeProfile: NativeEndpointProfile? { nativeSettings.activeProfile }
    var activeNativeAPIKey: String {
        guard let id = nativeSettings.activeProfileID else { return "" }
        return nativeAPIKeys[id] ?? ""
    }
    var nativeDiscoveryConfiguration: NativeDiscoveryConfiguration {
        NativeChatConfigurationResolver.discovery(
            profile: activeNativeProfile,
            apiKey: activeNativeAPIKey,
            environment: ProcessInfo.processInfo.environment)
    }

    var visionBridgeResolved: VisionBridgeConfig? {
        VisionBridgeConfig.resolve(
            settings: nativeSettings.visionBridge,
            apiKey: visionBridgeAPIKey,
            environment: ProcessInfo.processInfo.environment)
    }

    var memoryEndpointResolved: NativeMemoryEndpointConfig? {
        loadMemoryCredentialIfNeeded()
        return NativeMemoryEndpointConfig.resolve(
            endpoint: nativeSettings.memoryEndpoint, memory: nativeSettings.memory,
            apiKey: memoryEndpointAPIKey, environment: Self.memoryEnvironment)
    }

    private var memoryEndpointEffectivelyConfigured: Bool {
        nativeSettings.memoryEndpoint.isConfigured
            || NativeMemoryEndpointSettings.validBaseURL(Self.memoryEnvironment["VERA_MEMORY_BASE"]) != nil
    }

    var nativeMemoryService: NativeMemoryService? {
        guard let config = memoryEndpointResolved else { return nil }
        return NativeMemoryService(configuration: NativeMemoryServiceConfiguration(
            baseURL: config.baseURL, apiKey: config.apiKey,
            embeddingsModel: config.embeddingsModel,
            extractionModel: config.extractionModel,
            rerankModel: config.rerankModel), admission: .configured())
    }

    func memoryEndpointBinding(_ keyPath: WritableKeyPath<NativeMemoryEndpointSettings, String>) -> Binding<String> {
        Binding(
            get: { self.nativeSettings.memoryEndpoint[keyPath: keyPath] },
            set: { value in
                self.nativeSettings.memoryEndpoint[keyPath: keyPath] = value
                self.loadMemoryCredentialIfNeeded()
            })
    }

    func loadMemoryCredentialIfNeeded(retry: Bool = false) {
        guard !memoryCredentialLoaded, memoryEndpointEffectivelyConfigured,
              pendingCredentials[Self.memoryCredentialID] == nil, memoryEndpointAPIKey.isEmpty,
              retry || !memoryCredentialReadFailed else { return }
        do {
            let stored = try credentialStore.read(for: Self.memoryCredentialID)
            memoryCredentialLoaded = true
            memoryCredentialReadFailed = false
            unavailableCredentials.remove(Self.memoryCredentialID)
            credentialError = unavailableCredentials.isEmpty ? nil : NativeCredentialError.read.localizedDescription
            guard let stored, !stored.isEmpty else { return }
            nativeAPIKeys[Self.memoryCredentialID] = stored
            savedCredentials[Self.memoryCredentialID] = stored
            memoryEndpointAPIKey = stored
        } catch {
            memoryCredentialReadFailed = true
            unavailableCredentials.insert(Self.memoryCredentialID)
            credentialError = NativeCredentialError.read.localizedDescription
        }
    }

    var memoryCredentialNeedsRetry: Bool { memoryCredentialReadFailed && !memoryCredentialLoaded }

    func cacheMemoryModels(_ models: [String]) {
        nativeSettings.memoryEndpoint.discoveredModels = Array(Set(models)).sorted()
        nativeSettings.memoryEndpoint.lastDiscoveryAt = Date()
    }

    var memoryEndpointEnvironmentOverride: String? {
        (Self.memoryEnvironment["VERA_MEMORY_BASE"]?.isEmpty == false) ? "VERA_MEMORY_BASE" : nil
    }

    func activeProfileBinding(_ keyPath: WritableKeyPath<NativeEndpointProfile, String>) -> Binding<String> {
        Binding(
            get: { self.activeNativeProfile?[keyPath: keyPath] ?? "" },
            set: { value in self.updateActiveNativeProfile { $0[keyPath: keyPath] = value } })
    }

    func selectProfile(_ id: String) {
        var updated = nativeSettings
        updated.activeProfileID = id
        nativeSettings = updated
    }

    func addNativeProfile() {
        var updated = nativeSettings
        updated.addProfile()
        nativeSettings = updated
    }

    func addNativeProfileOnEntry() {
        guard nativeSettings.profiles.isEmpty else { return }
        addNativeProfile()
        entryProfileID = nativeSettings.activeProfileID
    }

    private var untouchedEntryProfileID: String? {
        guard let id = entryProfileID,
              let profile = nativeSettings.profiles.first(where: { $0.id == id }),
              profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              profile.name == NativeEndpointProfile.empty().name,
              (nativeAPIKeys[id] ?? "").isEmpty else { return nil }
        return id
    }

    private var settingsWithoutUntouchedEntryProfile: NativeChatSettings {
        guard let id = untouchedEntryProfileID else { return nativeSettings }
        var updated = nativeSettings
        updated.profiles.removeAll { $0.id == id }
        if updated.activeProfileID == id { updated.activeProfileID = updated.profiles.first?.id }
        return updated
    }

    func discardUntouchedEntryProfile() {
        guard let id = untouchedEntryProfileID else {
            entryProfileID = nil
            return
        }
        nativeSettings = settingsWithoutUntouchedEntryProfile
        entryProfileID = nil
        queueEntryCredentialRemoval(id)
    }

    private func queueEntryCredentialRemoval(_ id: String) {
        if (savedCredentials[id] ?? "").isEmpty, !unavailableCredentials.contains(id) {
            pendingCredentials.removeValue(forKey: id)
        } else {
            if pendingCredentials[id] == nil { entryCredentialRemovalID = id }
            pendingCredentials[id] = ""
        }
    }

    func updateActiveNativeProfile(_ update: (inout NativeEndpointProfile) -> Void) {
        var updated = nativeSettings
        updated.updateActiveProfile(update)
        nativeSettings = updated
    }

    func cacheDiscoveredModels(_ models: [String]) {
        var updated = nativeSettings
        updated.cacheModels(models)
        nativeSettings = updated
    }

    func selectNativeModel(_ model: String) {
        var updated = nativeSettings
        updated.selectModel(model, basis: .user)
        nativeSettings = updated
    }

    func apiKeyBinding() -> Binding<String> {
        Binding(
            get: {
                guard let id = self.nativeSettings.activeProfileID else { return "" }
                return self.nativeAPIKeys[id] ?? ""
            },
            set: { value in
                guard let id = self.nativeSettings.activeProfileID else { return }
                guard value != (self.nativeAPIKeys[id] ?? "") else { return }
                self.nativeAPIKeys[id] = value
                self.queueCredential(value, for: id)
            })
    }

    func systemPromptBinding() -> Binding<String> {
        Binding(
            get: { self.nativeSettings.systemPrompt },
            set: { value in
                var updated = self.nativeSettings
                updated.systemPrompt = value
                self.nativeSettings = updated
            })
    }

    func resetSystemPrompt() {
        var updated = nativeSettings
        updated.resetSystemPrompt()
        nativeSettings = updated
    }

    func setNativeTool(_ id: String, enabled: Bool) {
        var updated = nativeSettings
        if enabled { updated.enabledToolIDs.insert(id) } else { updated.enabledToolIDs.remove(id) }
        nativeSettings = updated
        if enabled, id == "apple-reminders" {
            Task { _ = await RemindersBridge.shared.nativeRequestAccess() }
        }
    }

    func enableFileTools() {
        guard !nativeSettings.enabledToolIDs.contains(NativeFolderTools.toolID) else { return }
        setNativeTool(NativeFolderTools.toolID, enabled: true)
        try? save()
    }

    func visionBridgeBinding(_ keyPath: WritableKeyPath<VisionBridgeSettings, String>) -> Binding<String> {
        Binding(
            get: { self.nativeSettings.visionBridge[keyPath: keyPath] },
            set: { value in
                var updated = self.nativeSettings
                updated.visionBridge[keyPath: keyPath] = value
                self.nativeSettings = updated
            })
    }

    func updateCapability(model: String, _ update: (inout ModelCapabilityProfile) -> Void) {
        var updated = nativeSettings
        var profile = updated.resolveCapabilities(model: model).profile
        update(&profile)
        updated.setCapabilityOverride(model: model, profile: profile)
        nativeSettings = updated
    }

    func clearCapabilityOverride(model: String) {
        var updated = nativeSettings
        updated.clearCapabilityOverride(model: model)
        nativeSettings = updated
    }

    func activeParameterOverrides(model: String) -> ModelParameterOverrides {
        nativeSettings.parameterOverrides(
            profileID: nativeSettings.activeProfileID, model: model)
    }

    func updateParameterOverrides(
        model: String, _ update: (inout ModelParameterOverrides) -> Void
    ) {
        guard let profileID = nativeSettings.activeProfileID else { return }
        var updated = nativeSettings
        updated.updateParameterOverrides(profileID: profileID, model: model, update)
        nativeSettings = updated
    }

    func setParameter(model: String, id: ModelParameterID, value: ModelParameterValue) {
        updateParameterOverrides(model: model) { $0.values[id] = value }
    }

    func clearParameter(model: String, id: ModelParameterID) {
        updateParameterOverrides(model: model) { $0.values.removeValue(forKey: id) }
    }

    func clearParameterGroup(model: String, group: ModelParameterGroup) {
        let ids = ModelParameterCatalog.all.filter { $0.group == group }.map(\.id)
        updateParameterOverrides(model: model) { overrides in
            for id in ids { overrides.values.removeValue(forKey: id) }
            if group == .provider { overrides.custom = [] }
        }
    }

    func clearRejectedParameter(model: String, rejection: ModelParameterRejection) {
        updateParameterOverrides(model: model) { overrides in
            if let id = rejection.parameterID {
                overrides.values.removeValue(forKey: id)
            }
            if rejection.isCustom {
                overrides.custom.removeAll { $0.trimmedKey == rejection.key }
            }
        }
    }

    func updateMemory(_ update: (inout NativeMemorySettings) -> Void) {
        var settings = nativeSettings
        update(&settings.memory)
        nativeSettings = settings
    }

    func memoryStringBinding(_ keyPath: WritableKeyPath<NativeMemorySettings, String>) -> Binding<String> {
        Binding(
            get: { self.nativeSettings.memory[keyPath: keyPath] },
            set: { value in self.updateMemory { $0[keyPath: keyPath] = value } })
    }

    func memoryBinding<Value>(_ keyPath: WritableKeyPath<NativeMemorySettings, Value>) -> Binding<Value> {
        Binding(
            get: { self.nativeSettings.memory[keyPath: keyPath] },
            set: { value in self.updateMemory { $0[keyPath: keyPath] = value } })
    }

    func liveMemoryBinding<Value>(_ keyPath: WritableKeyPath<NativeMemorySettings, Value>, store: ChatStore) -> Binding<Value> {
        Binding(
            get: { self.nativeSettings.memory[keyPath: keyPath] },
            set: { value in self.applyMemorySetting(to: store) { $0[keyPath: keyPath] = value } })
    }

    @discardableResult
    func applyRule(_ choice: NativeRuleChoice, for action: NativeActionClass, store: ChatStore) -> Bool {
        changeRules(store: store) { $0.set(choice, for: action) }
    }

    func letThrough(_ item: NativeFloorItem, store: ChatStore) {
        guard item.isLiftable, !nativeSettings.rules.isLifted(item) else { return }
        changeRules(store: store) { $0.lift(item) }
    }

    func leaveToMe(_ item: NativeFloorItem, store: ChatStore) {
        guard nativeSettings.rules.isLifted(item) else { return }
        changeRules(store: store) { $0.restore(item) }
    }

    func setChoice(_ choice: NativeRuleChoice, for item: NativeFloorItem, store: ChatStore) {
        guard let action = item.actionClass, nativeSettings.rules.isLifted(item) else { return }
        guard choice != .handOff else { leaveToMe(item, store: store); return }
        guard nativeSettings.rules.choice(for: action) != choice else { return }
        changeRules(store: store) { $0.set(choice, for: action) }
    }

    func setCompactAt(_ tokens: Int?, store: ChatStore) {
        var settings = nativeSettings
        settings.compactAt = tokens.flatMap { $0 > 0 ? $0 : nil }
        nativeSettings = settings
        try? save()
        store.compactAt = settings.compactAt
    }

    @discardableResult
    private func changeRules(store: ChatStore, _ update: (inout NativeRules) -> Void) -> Bool {
        var settings = nativeSettings
        update(&settings.rules)
        nativeSettings = settings
        let saved = (try? save()) != nil
        store.updateNativeRules(settings.rules)
        store.rulesNotice = saved ? nil : "This change applies now, but it couldn't be saved for the next launch."
        return saved
    }

    func applyMemorySetting(to store: ChatStore, _ update: (inout NativeMemorySettings) -> Void) {
        updateMemory(update)
        let saved = (try? save()) != nil
        store.updateNativeMemory(settings: nativeSettings.memory, service: nativeMemoryService)
        store.memorySettingsNotice = saved ? nil : MemorySettingsCopy.notSaved
    }

    var memoryEndpointLocation: String? {
        guard let host = memoryEndpointResolved?.baseURL.host, !host.isEmpty else { return nil }
        return "Memory endpoint: \(host), \(Self.isLoopbackHost(host) ? "on this Mac" : "remote")."
    }

    static func isLoopbackHost(_ host: String) -> Bool {
        let normalized = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return normalized == "localhost" || normalized.hasSuffix(".localhost")
            || normalized == "::1" || normalized.hasPrefix("127.")
    }

    func memoryBoolBinding(_ keyPath: WritableKeyPath<NativeMemorySettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { self.nativeSettings.memory[keyPath: keyPath] },
            set: { value in self.updateMemory { $0[keyPath: keyPath] = value } })
    }

    func beginOnboarding(at step: Int? = nil) {
        var updated = nativeSettings
        let target = step ?? updated.onboardingStep
        updated.onboardingState = .inProgress
        updated.onboardingStep = target
        nativeSettings = updated
        showOnboarding = true
        try? save()
    }

    func updateOnboarding(step: Int) {
        var updated = nativeSettings
        updated.onboardingState = .inProgress
        updated.onboardingStep = step
        nativeSettings = updated
        try? save()
    }

    func skipOnboarding() {
        discardUntouchedEntryProfile()
        var updated = nativeSettings
        updated.onboardingState = .skipped
        nativeSettings = updated
        showOnboarding = false
        try? save()
    }

    func completeOnboarding() {
        var updated = nativeSettings
        updated.onboardingState = .complete
        updated.onboardingStep = 0
        nativeSettings = updated
        showOnboarding = false
        try? save()
    }

    var veraAPIBase: URL? {
        VeraAPIClient.resolvedBase()
    }

    var imageBase: URL? {
        NativeImageTools.resolvedBase()
    }

    var searchBase: URL? {
        NativeWebSearch.resolvedBase()
    }

    static let menuBarKey = "menu_bar_keep_running"

    var menuBarKeepRunning: Bool? {
        switch self[Self.menuBarKey] {
        case "on": return true
        case "off": return false
        default: return nil
        }
    }

    func setMenuBarKeepRunning(_ value: Bool) {
        self[Self.menuBarKey] = value ? "on" : "off"
    }

    static let companionShapeKey = "companion_shape"
    static let companionColorKey = "companion_color"

    var companionAppearance: CompanionAppearance {
        CompanionAppearance(
            shape: CompanionShape(rawValue: self[Self.companionShapeKey]) ?? CompanionAppearance.default.shape,
            color: CompanionColor(rawValue: self[Self.companionColorKey]) ?? CompanionAppearance.default.color)
    }

    func setCompanionAppearance(_ appearance: CompanionAppearance) {
        self[Self.companionShapeKey] = appearance.shape.rawValue
        self[Self.companionColorKey] = appearance.color.rawValue
    }

    var companionShortcut: CompanionShortcut {
        let stored = self[CompanionShortcut.configKey]
        return stored.isEmpty ? .default : (CompanionShortcut(configValue: stored) ?? .default)
    }

    func setCompanionShortcut(_ shortcut: CompanionShortcut?) {
        self[CompanionShortcut.configKey] = shortcut?.configValue ?? ""
    }

    /// The person's name — drives the greeting and the sidebar chip. Nil when unset.
    var ownerName: String? {
        let env = ProcessInfo.processInfo.environment["VERA_OWNER_NAME"]
        let v = (env?.isEmpty == false ? env : nil) ?? (raw["owner_name"] as? String)
        let trimmed = v?.trimmingCharacters(in: .whitespaces)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }

    var suppliedAssistantName: String? {
        let env = ProcessInfo.processInfo.environment["VERA_ASSISTANT_NAME"]
        let v = (env?.isEmpty == false ? env : nil) ?? (raw["assistant_name"] as? String)
        let trimmed = v?.trimmingCharacters(in: .whitespaces) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// One-shot connectivity checks used by Settings and onboarding. Each returns a short
/// human-readable success line or throws with a human-readable failure.
enum ConnectionTest {
    enum TestError: Error, LocalizedError {
        case message(String)
        var errorDescription: String? { switch self { case .message(let m): return m } }
    }

    static func models(base: String, apiKey: String) async throws -> [String] {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme == "http" || url.scheme == "https",
              url.lastPathComponent == "v1" else {
            throw TestError.message("Enter a valid model endpoint ending in /v1")
        }
        let config = NativeChatConfig(
            baseURL: url,
            apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            model: "discovery",
            chatTemplateKwargs: nil)
        return try await NativeChatClient(config: config).discoverModels()
    }

    static func http(base: String, path: String, label: String) async throws -> String {
        guard let url = URL(string: base)?.appendingPathComponent(path), url.scheme != nil else {
            throw TestError.message("Enter a valid address for \(label) first")
        }
        let lead = label.prefix(1).uppercased() + label.dropFirst()
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        let (_, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw TestError.message("\(lead) answered HTTP \(code)")
        }
        return "\(lead) is reachable"
    }

    static func search(base: String) async throws -> String {
        guard let url = NativeWebSearch.base(from: base) else {
            throw TestError.message("Enter a valid search URL first")
        }
        let results: [NativeWebSearchResult]
        do {
            results = try await NativeWebSearch.search(base: url, query: "weather today", maximum: 3)
        } catch {
            throw TestError.message(error.localizedDescription)
        }
        guard !results.isEmpty else {
            throw TestError.message("Search answered but returned no results. Check that the JSON format is enabled on the server.")
        }
        return "Search is working"
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
    var nilIfBlank: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
