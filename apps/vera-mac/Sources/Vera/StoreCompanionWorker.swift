import Foundation
import GRDB

final class NativeCompanionWorkerRelay: @unchecked Sendable {
    private let lock = NSLock()
    private weak var store: ChatStore?
    private var rules: NativeRuleSource?
    private var grants: NativeFolderGrantSource?
    private var sink: NativePermissionCheckSink?
    private var extra: [NativeToolDefinition] = []
    private var observer: (@Sendable ([NativeTaskGenerationMessage], NativeTaskGenerationCompletion) -> Void)?
    private var requested: (@Sendable ([NativeTaskGenerationMessage]) -> Void)?

    var modelObserved: (@Sendable ([NativeTaskGenerationMessage], NativeTaskGenerationCompletion) -> Void)? {
        get { lock.withLock { observer } }
        set { lock.withLock { observer = newValue } }
    }

    var modelRequested: (@Sendable ([NativeTaskGenerationMessage]) -> Void)? {
        get { lock.withLock { requested } }
        set { lock.withLock { requested = newValue } }
    }

    var extraTools: [NativeToolDefinition] {
        get { lock.withLock { extra } }
        set { lock.withLock { extra = newValue } }
    }

    @MainActor
    func attach(_ store: ChatStore) {
        lock.withLock {
            self.store = store
            sink = store.permissionCheckSink
            rules = store.nativeRuleSource
            grants = store.nativeGrantSource
        }
    }

    func environment(database: DatabaseQueue) -> NativeCompanionWorkerEnvironment {
        var environment = NativeCompanionWorkerEnvironment(
            context: { [weak self] _ in
                guard let store = self?.lock.withLock({ self?.store }) else { return nil }
                return await MainActor.run { store.companionWorkerContext() }
            },
            unattendedHeld: { [weak self] in
                guard let store = self?.lock.withLock({ self?.store }) else { return true }
                return await MainActor.run { !store.dotProfileReady }
            },
            authority: { [weak self] conversation, request in
                let sources = self?.lock.withLock { (self?.rules, self?.grants) }
                guard let rules = sources?.0, let grants = sources?.1 else {
                    let closed = NativeRules(choices: Dictionary(uniqueKeysWithValues: NativeActionClass.allCases.map { ($0, NativeRuleChoice.handOff) }))
                    return NativeCompanionWorkerAuthority(resolver: NativeRuleResolver(global: closed, conversation: NativeConversationRules(),
                                                                                       requestText: request, revision: -1), grantsRevision: -1)
                }
                return NativeCompanionWorkerAuthority(resolver: rules.resolver(for: conversation, requestText: request,
                                                                               typed: NativeTypedWords(typed: request.isEmpty ? nil : request)),
                                                      grantsRevision: grants.revision)
            },
            ledger: NativeEffectLedgerStore(database: database),
            tasks: NativeTaskStore(database: database))
        environment.instructionUses = NativeInstructionUseStore(database: database)
        environment.modelObserved = { [weak self] messages, completion in self?.modelObserved?(messages, completion) }
        environment.modelRequested = { [weak self] messages in self?.modelRequested?(messages) }
        environment.checkObserved = { [weak self] source in
            guard let store = self?.lock.withLock({ self?.store }) else { return }
            await store.notePermissionCheck(source)
        }
        environment.checkRecorded = { [weak self] record in
            let sink: NativePermissionCheckSink? = self?.lock.withLock { self?.sink }
            sink?.note(record)
        }
        environment.typedMessage = { [weak self] conversation, message in
            guard let store = self?.lock.withLock({ self?.store }) else { return nil }
            return await MainActor.run { store.typedMessageText(conversationID: conversation, messageID: message) }
        }
        environment.preferences = { NativePreferenceStore(database: database).activeStatements() }
        environment.outputRules = { NativePreferenceStore(database: database).outputRules() }
        environment.saveRules = { [weak self] records in
            let chat = self?.lock.withLock { self?.store }
            let named: [NativeRuleRecord] = if let chat { await MainActor.run { records.map { chat.namedRuleRecord($0) } } } else { records }
            let store = NativeRuleRecordStore(database: database)
            var saved = true
            for record in named where (try? store.add(record)) == nil { saved = false }
            if let rules = self?.lock.withLock({ self?.rules }) { ChatStore.reloadRules(rules, from: store) }
            DispatchQueue.main.async { NotificationCenter.default.post(name: .ruleRecordsChanged, object: nil) }
            return saved
        }
        environment.writeSetting = { [weak self] setting in
            guard let store = self?.lock.withLock({ self?.store }) else { return false }
            return await MainActor.run { store.writeServiceSetting(setting) }
        }
        environment.recordsChanged = { [weak self] in
            guard let rules = self?.lock.withLock({ self?.rules }) else { return }
            ChatStore.reloadRules(rules, from: NativeRuleRecordStore(database: database))
        }
        return environment
    }
}

extension ChatStore {
    nonisolated static func companionCommandDefinitions(grants: @escaping @Sendable () -> [FolderGrant],
                                                        placeName: @escaping @Sendable (FolderGrant) -> String = { NativeFolderTools.location($0) }) -> [NativeToolDefinition] {
        NativeFolderTools.commandsAskingWhereShared(NativeCommandTools.definitions(grants: grants, decision: .ask, reason: { _ in .rule }, record: { _ in }),
                                                    grants: grants, placeName: placeName)
    }

    var allProjectFolders: [FolderGrant] {
        var grants: [FolderGrant] = []
        for record in projects {
            for grant in record.grants where !grants.contains(where: { $0.path == grant.path }) { grants.append(grant) }
            if !record.files.isEmpty, let projectRepository, let grant = try? FolderGrant.make(url: projectRepository.projectFilesDirectory(record.id)) {
                var readOnly = grant
                readOnly.readOnly = true
                readOnly.name = "\(record.name) files"
                grants.removeAll { $0.path == readOnly.path }
                grants.append(readOnly)
            }
        }
        return grants
    }

    nonisolated static func workGrants(_ own: [FolderGrant], projects: [FolderGrant]) -> [FolderGrant] {
        let kept = own.map { grant -> FolderGrant in
            guard projects.contains(where: { $0.path == grant.path && $0.readOnly }) else { return grant }
            var readOnly = grant
            readOnly.readOnly = true
            return readOnly
        }
        return kept + projects.filter { grant in !own.contains { $0.path == grant.path } }
    }

    func companionWorkerTools() -> (tools: [NativeToolDefinition], enabled: Set<String>)? {
        guard let threadID = veraThreadID else { return nil }
        var definitions = nativeSharedToolDefinitions
        let mcp = nativeMCP?.authority.definitions(scope: "worker") ?? []
        definitions.append(contentsOf: mcp)
        let rules = nativeRuleSource
        let source = nativeGrantSource
        let folders: @Sendable () -> [FolderGrant] = { Self.workGrants(source.grants(for: threadID), projects: source.projectFolders) }
        let names = folderPlaceNames
        definitions.append(contentsOf: NativeFolderTools.definitions(grants: folders, ledger: NativeFileChangeLedger(),
                                                                     edits: .ask, trash: .ask, live: { action in
            rules.resolver(for: threadID, requestText: "").decision(for: action)
        }, placeName: { names[$0.path] ?? NativeFolderTools.location($0) }))
        definitions.append(contentsOf: Self.companionCommandDefinitions(grants: folders, placeName: { names[$0.path] ?? NativeFolderTools.location($0) }))
        var enabled = enabledNativeToolIDs
        for server in nativeMCP?.servers ?? [] {
            for tool in server.tools where nativeMCP?.authority.access.allowed(tool, scope: "worker") == true { enabled.insert(tool.id) }
        }
        let extra = companionWorkerRelay.extraTools
        definitions.append(contentsOf: extra)
        enabled.formUnion(extra.map(\.id))
        return (NativeToolRegistry(definitions: definitions).active(enabledIDs: enabled), enabled)
    }

    func companionReach(said typed: String) -> NativeCompanionReach? {
        guard let reachable = companionWorkerTools() else { return nil }
        let tools = reachable.tools.filter { NativeCompanionWorker.allowsTool($0.id, unattended: false, typedRequest: typed) }
        var memberships: [String: NativeCompanionReach.Member] = [:]
        if let nativeMCP {
            for record in nativeMCP.servers.flatMap(\.tools) {
                memberships[record.id] = NativeCompanionReach.Member(group: record.server.id, service: record.server.name,
                                                                    tool: nativeMCP.authority.serviceTool(record).tool)
            }
        }
        let catalog = NativeChatToolCatalog.tools(veraAPIConfigured: false, imageConfigured: NativeImageTools.resolvedBase() != nil,
                                                  searchConfigured: NativeWebSearch.resolvedBase() != nil, declarations: [])
        return NativeCompanionReach.build(tools: tools, memberships: memberships, catalog: catalog)
    }

    func companionWorkerContext() -> NativeCompanionWorkerContext? {
        guard let threadID = veraThreadID, let reachable = companionWorkerTools() else { return nil }
        let source = nativeGrantSource
        let tools = reachable.tools
        var context = NativeCompanionWorkerContext(assistantName: companionName, threadID: threadID, tools: tools)
        if !tools.contains(where: { $0.id == NativeWebTools.searchToolID }) {
            context.searchNote = nativeSearchAvailable() ? NativeCompanionWorkerContext.searchNotOn : NativeCompanionWorkerContext.noSearchURL
        }
        let folders = Self.workGrants(source.grants(for: threadID), projects: allProjectFolders)
        context.localAccessNotes = NativeFolderTools.accessNotes(enabledIDs: enabledNativeToolIDs, grants: folders, namingNoFolder: false)
        context.sharedFolders = folders
        return context
    }
}
