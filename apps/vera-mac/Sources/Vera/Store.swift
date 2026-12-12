import Combine
import OSLog
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ChatStore: ObservableObject {
    @Published var conversations: [Conversation] = []
    @Published var selectedID: String? {
        didSet {
            if pendingSourceNotice?.conversationID != selectedID { pendingSourceNotice = nil }
            if selectedID != oldValue, let id = selectedScheduleID,
               schedules.first(where: { $0.id == id })?.conversationID != selectedID { selectedScheduleID = nil }
            if selectedID != oldValue, suggestionChatID != nil, suggestionChatID != selectedID { suggestionChatID = nil }
        }
    }
    @Published var pendingSourceNotice: NativeMemorySourceNotice?
    @Published var memorySettingsNotice: String?
    @Published var classicChatRequest = 0
    @Published var draft: String = ""
    @Published private(set) var veraThreadID: String?
    var lastFocusedConversationID: String?
    var drafts: [String: String] = [:]
    nonisolated static let veraThreadOriginType = "assistant"
    nonisolated static let veraThreadOriginID = "vera"
    @Published var section: AppSection = .chat {
        didSet {
            if oldValue == .vera, section != .vera { markCompanionSeen() }
            if section != .scheduled { suggestionChatID = nil }
        }
    }
    @Published var settingsTab: SettingsTab = .connection  // selected Settings tab; deep links set it before opening Settings
    @Published var agenticPane: AgenticPane = .canvas   // which Agentic surface the sidebar shows
    @Published var agenticFlowID: String?
    @Published var pulseCards: [PulseCard] = []
    @Published var pulseVeins: [PulseVein] = []   // pinned ambient veins, populated from vera-api
    @Published var memoryRecords: [NativeMemoryRecord] = []
    @Published var projectError: String?
    @Published var memoryLibraryRevision = 0
    var nativeMemoryNow: () -> Date = { Date() }
    var nativeMemorySelectionTransform: (([NativeMemoryRanked]) -> [NativeMemoryRanked])?
    var nativeTurnToolTransform: ((NativeToolDefinition) -> NativeToolDefinition)?
    private var reloadingNativeMemory = false
    @Published var memoryProposals: [NativeMemoryProposal] = []
    @Published var inspectedMemoryRevision: Int?
    @Published var inspectedMemory: NativeMemoryRecord?
    @Published var memoryServiceState: NativeMemoryServiceState = .off
    @Published var memoryEndpointStatus: NativeMemoryEndpointStatus = .notConfigured
    @Published var memoryIndexingProgress: NativeMemoryIndexingProgress?
    @Published var memoryVectorStatus: NativeMemoryVectorStatus?
    var memoryBackfillPending = false
    @Published var memoryRetrievalTraces: [String: NativeMemoryRetrievalTrace] = [:]
    @Published var inspectedMemoryTrace: NativeMemoryRetrievalTrace?
    @Published private(set) var queuedMemoryTurns: [NativeMemoryQueuedTurn] = []
    var memoryAddressFailures: [NativeMemoryOperation: Bool] = [:]
    var memoryServiceKey = ""
    private var drainingMemoryQueue = false
    private(set) var memoryProbeGeneration = 0
    static let queuedMemoryTurnLimit = 20
    @Published var pendingHighlightMessageID: UUID? {
        didSet {
            if pendingDocumentMessageID != pendingHighlightMessageID { pendingDocumentMessageID = nil }
            revealPane = nil
        }
    }
    private(set) var pendingDocumentMessageID: UUID?
    private(set) var revealPane: UUID?
    @Published private(set) var revealRequest = 0

    func revealBelongs(to pane: UUID?) -> Bool { revealPane == nil || revealPane == pane }

    func ownReveal(_ pane: UUID?) {
        revealPane = pane
        revealRequest &+= 1
    }

    func releaseReveal(from pane: UUID) {
        guard revealPane == pane else { return }
        ownReveal(nil)
    }
    @Published var memoryGroomOutcome: NativeMemoryGroomOutcome?
    @Published var generating = false        // true for the whole turn (drives the living flame mark)
    @Published var groundingStatus: [String: KnowledgeGroundingStatus] = [:]
    @Published var pulseRatings: [String: String] = [:]   // Pulse cardID → "up"/"down"
    @Published var messageRatings: [UUID: String] = [:]   // chat messageID → "up"/"down"
    @Published var companionMarks = CompanionMessageMarks()
    @Published var bookmarkedPulseIDs: Set<String> = []
    @Published var readPulseIDs: Set<String> = []         // cards whose detail this person has opened
    @Published var restoreState: [String: String] = [:]   // "<cardID>:<opIndex>" → running/done/failed
    @Published var actionState: [String: String] = [:]    // Pulse cardID → running/done/dismissed/failed
    @Published var digestItemState: [String: String] = [:] // "<cardID>:<itemID>" → pending/running/approved/skipped/failed
    @Published var pulseContinuation: [String: PulseContinuationState] = [:]
    @Published var pulseDetail: PulseCard? = nil    // open card detail (lifted here so the sidebar can dismiss it)
    @Published var pulseVeinDetail: PulseVein? = nil // open vein overlay (ditto)
    @Published var focusTick: Int = 0         // bump to move the cursor into the composer
    @Published var attachments: [Attachment] = []   // pending composer attachments (images/docs)
    @Published var attachmentError: String?
    @Published var companionDraft = ""
    @Published var companionAttachments: [Attachment] = []
    @Published var companionError: String? {
        didSet {
            if let error = companionPanelError, error.plain(name: companionName) != companionError { companionPanelError = nil }
        }
    }
    @Published private(set) var companionPanelError: CompanionConfigurationError?
    var companionArtifactKeeper: ((String) throws -> Void)?
    @Published var companionFocusTick = 0
    static let companionSeenKey = "companion_last_seen_reply"
    var companionDefaults: UserDefaults = AppLocations.preferences
    private var companionSeenStorage: String??
    @Published var pendingSendDecision: PendingSendDecision?
    @Published var activeArtifact: Artifact?  // the artifact shown in the Canvas panel
    @Published var showCanvas: Bool = false
    @Published var artifactLibrary: [Artifact] = []   // persisted across sessions
    @Published var nativeTaskStopFailures: Set<String> = []
    @Published var chatConfigurationError: String? {
        didSet {
            if let error = companionConfigurationError, error.plain(name: companionName) != chatConfigurationError {
                companionConfigurationError = nil
            }
        }
    }
    @Published private(set) var companionConfigurationError: CompanionConfigurationError?

    var chatConfigurationErrorLine: CompanionLine? {
        guard let chatConfigurationError else { return nil }
        return companionConfigurationError?.line ?? .literal(chatConfigurationError)
    }

    var focusedChatConfigurationError: String? {
        companionConfigurationError == nil ? chatConfigurationError : nil
    }

    var companionErrorLine: CompanionLine? {
        guard let companionError else { return nil }
        return companionPanelError?.line ?? .literal(companionError)
    }

    func resolveCompanionConfigurationError(_ lead: String) {
        if companionConfigurationError?.lead == lead { chatConfigurationError = nil }
        if companionPanelError?.lead == lead { companionError = nil }
    }

    private func reportCompanionPanelError(fallback: String) {
        guard chatConfigurationError != nil, let error = companionConfigurationError else {
            companionError = chatConfigurationError ?? fallback
            return
        }
        companionPanelError = error
        companionError = error.plain(name: companionName)
    }

    func reportCompanionConfigurationError(_ lead: String, cause: any Error) {
        Self.companionLog.error("\(lead, privacy: .public) \(String(describing: cause), privacy: .public)")
        let error = CompanionConfigurationError(lead: lead)
        companionConfigurationError = error
        chatConfigurationError = error.plain(name: companionName)
    }

    private func renameCompanionConfigurationError(from old: String?) {
        guard old != companionName else { return }
        if let error = companionConfigurationError, chatConfigurationError == error.plain(name: old) {
            chatConfigurationError = error.plain(name: companionName)
        }
        if let error = companionPanelError, companionError == error.plain(name: old) {
            companionError = error.plain(name: companionName)
        }
    }
    @Published var lastRequestTrace: NativeRequestTrace?
    @Published var parameterRejection: NativeParameterRejectionPrompt?
    @Published var pendingToolConfirmation: NativeToolConfirmationRequest?
    @Published var artifactRecords: [ArtifactRecord] = []
    @Published var pendingConversationDeletion: PendingConversationDeletion?
    var recordedArtifactSourceKeys: Set<String> = []
    var taskPieceIDs: [String: String] = [:]
    @Published var projects: [ProjectRecord] = [] {
        didSet { nativeGrantSource.setProjectFolders(allProjectFolders) }
    }
    @Published var requestedArtifactID: String?
    @Published var pendingLibraryConversationID: String?

    private var client: VeraAPIClient?
    private var nativeConfig: NativeChatConfig?

    func prepareModelContext() async {
        await NativeModelContext.shared.prepare(nativeConfig, transport: nativeTransport)
    }

    func askedWorkProfile() -> (profile: NativeTaskProfileBinding?, usable: Bool) {
        let profile = nativeTaskEnrollment ?? nativeConfig.flatMap { config in try? nativeTaskConfiguration?.enroll(config: config) }
        return (profile, nativeTaskConfiguration == nil || profile != nil)
    }
    private var nativeTransport: (any NativeChatTransport)?
    func compactionModel() -> (transport: any NativeChatTransport, name: String)? {
        guard let nativeTransport, let name = nativeConfig?.model, !name.isEmpty else { return nil }
        return (nativeTransport, name)
    }
    private var titleGenerationInFlight: Set<String> = []
    private var titleGenerationAttempted: Set<String> = []
    var titleGenerationTimeout: Duration = .seconds(20)
    var generatesConversationTitles = false
    var capturesPreferences = false
    @Published var preferencesRevision = 0
    @Published var preferenceMarkers: [String: [UUID: TranscriptMarker]] = [:]
    var preferenceClassifier: (@Sendable (String) async -> String?)?
    var preferenceClassifierTimeout: Duration = .seconds(30)
    var instructionCheckTimeout: Duration = NativeRequestAuthorizer.standardDeadline
    var requestAuthorization: NativeRequestAuthorizer.Transport?
    var companionChangeSettled: (@MainActor (NativeConversationTurn, String?) -> Void)?
    let requestRestrictionCache = NativeRequestRestrictionCache()
    @Published var permissionCheckFailures = 0
    nonisolated let permissionCheckSink = NativePermissionCheckSink()
    @Published var answersWithUnreadMessage: Set<UUID> = []
    private let nativeTransportFactory: (NativeChatConfig) -> (any NativeChatTransport)?
    private var nativeSystemPrompt: String
    private var nativePersonaID: String?
    private var nativeOwnerName: String?
    @Published private(set) var companionName: String? {
        didSet { renameCompanionConfigurationError(from: oldValue) }
    }
    var companion: CompanionSubject { CompanionSubject(companionName) }
    private var nativeEnabledToolIDs: Set<String>
    private var nativeCapabilityOverrides: [String: ModelCapabilityProfile]
    private var visionBridgeConfig: VisionBridgeConfig?
    private let visionBridgeTransportFactory: ((VisionBridgeConfig) -> any NativeChatTransport)?
    private var turnMemorySelections: [UUID: [NativeMemoryRanked]] = [:]
    private(set) var nativeMemorySettings: NativeMemorySettings
    private(set) var nativeRules: NativeRules
    let compactPoint = NativeCompactPoint()
    @Published var compactAt: Int? {
        didSet {
            compactPoint.value = compactAt
            guard compactAt != oldValue else { return }
            chatBudgets = chatBudgets.mapValues { $0.choosing(compactAt) }
            lastChatBudgets = lastChatBudgets.mapValues { $0.choosing(compactAt) }
        }
    }
    @Published var chatBudgets: [String: NativeChatBudget] = [:]
    var chatBudgetTimes: [String: Date] = [:]

    var contextReading: ChatContextReading? {
        guard let id = selectedID, !isVeraThread(id), let budget = chatBudgets[id] else { return nil }
        if let summarized = chatCheckpoints[id]?.createdAt, let measured = chatBudgetTimes[id], summarized > measured { return nil }
        return ChatContextReading(budget.choosing(compactAt), chosen: compactAt)
    }
    @Published var rulesNotice: String?
    @Published var folderStates: [String: FolderAvailability] = [:]
    var folderRefreshGeneration = 0
    let turnCommandReasonSource = NativeCommandReasonSource()
    var turnInstructionUseSources: [UUID: NativeInstructionUses] = [:]
    var chatStaleAnswers = NativeChatEffects.staleAnswers
    var chatEffectClock: @Sendable () -> Date = { Date() }
    let nativeRuleSource = NativeRuleSource()
    let companionWorkerRelay: NativeCompanionWorkerRelay
    let turnDeclineSource = NativeDeclineSource()
    private(set) var nativeMemoryService: (any NativeMemoryServing)?
    let nativeMCP: NativeMCPManager?
    let serviceRuleRecovery = NativeServiceRuleRecovery()
    var serviceRuleTags: AnyCancellable?
    var serviceListKnown: (() -> Bool)?
    private var nativeToolRegistry: NativeToolRegistry
    private var askedSystemAccess: Set<String> = []
    var asksForSystemAccess = false
    var nativeSharedToolDefinitions: [NativeToolDefinition] { nativeToolRegistry.definitions }
    private let usesInjectedToolRegistry: Bool
    private(set) var capabilityDeclarations: [NativeToolDeclaration]
    private var toolConfirmationContinuation: CheckedContinuation<Bool, Never>?
    let repository: (any ChatRepository)?
    private let repositoryInitializationError: String?
    let nativeTaskRepository: (any NativeTaskRepository)?
    let nativeTaskService: NativeTaskHandoffService?
    let nativeTaskBroker: NativeTaskGenerationBroker?
    var nativeTaskStopPresses: NativeTaskStopPresses
    let nativeTaskEngine: NativeTaskEngineSelection
    let nativeTaskLocalEngine: NativeTaskLocalEngine?
    let nativeWorkerIdentity: NativeWorkerIdentitySource
    let nativeSearchAvailable: @Sendable () -> Bool
    let nativeTaskConfiguration: NativeTaskConfiguration?
    let nativeTaskEnrollment: NativeTaskProfileBinding?
    var nativeTaskRecoveryLoop: Task<Void, Never>?
    var nativeTaskGenerationLoop: Task<Void, Never>?
    var nativeTaskTrackingLoop: Task<Void, Never>?
    var nativeTaskTracker: NativeTaskTracker?
    let nativeTaskTrackingClient: NativeTaskClient
    @Published var nativeTaskReferences: [NativeTaskReference] = []
    nonisolated static let researchReplyRule = "Start longer research when the current request calls for it, and answer a quick question directly. When you start it, reply with one short first-person sentence that says what you'll do in the person's terms, without identifiers, implementation details, or saying where or how the result will arrive; it arrives in this conversation by itself. Report real blockers when relevant. Never wait for its report or claim it is complete."
    var nativeTaskResultDeliveries: [UUID: UUID?] = [:]
    @Published var highlightedTaskID: String?
    @Published var pendingTaskReveal: String? {
        didSet { revealPane = nil }
    }
    @Published private(set) var composerSend = ComposerSend()
    var taskRevealGeneration = 0
    var revealedCompanionWorkDecisionIDs: Set<String> = []
    var composerSentTurns: [UUID: CompanionTalkCapture] = [:]
    var changesStarting: Set<UUID> = []
    @Published var grantError: String?
    @Published var grantConsentTick = 0
    @Published var openWorkDocument: OpenWorkDocument?
    var workDocumentCache: WorkDocumentCache?
    var knownTaskReferences: Set<UUID>?
    var closedWindows: Set<UUID> = []
    var activeWindow: UUID?
    let nativeGrantSource = NativeFolderGrantSource()
    var rulesRevision: Int { nativeRuleSource.revision }
    var grantsRevision: Int { nativeGrantSource.revision }
    @Published var schedules: [NativeSchedule] = [] {
        didSet { refreshRunningScheduleRuns() }
    }
    @Published var selectedScheduleID: String?
    @Published var pendingScrollMessageID: UUID?
    @Published var scheduleNotice: String?
    @Published var suggestionChatID: String?
    @Published var scheduleRuns: [String: [NativeScheduleRun]] = [:] {
        didSet { refreshRunningScheduleRuns() }
    }
    var runningScheduleRuns: [NativeScheduleRun] = []
    @Published var scheduleRunStarts: [String: Date] = [:]
    @Published var scheduleRunEnds: [String: Date] = [:]
    @Published var scheduleError: String?
    @Published var menuBarPreference: Bool?
    var nativeScheduleStore: NativeScheduleStore?
    @Published var dotProfile = NativeDotProfile()
    @Published var dotProfileLoaded = false
    @Published var dotProfileReady = true
    var dotResetGeneration = 0
    var companionNameWriter: ((String) throws -> Void)?
    var serviceSettingWriter: ((NativeServiceSetting) -> Bool)?
    var movingServiceRules = false
    var companionNameResolver: (() -> String?)?
    @Published var companionNameAsk: CompanionNameAsk?
    var asksForCompanionName = false
    var companionHasSavedName: Bool { companionName != nil }
    var companionDisplayName: String? { companionName }
    var discardedConversationIDs: Set<String> = []
    var nativeDotProfileStore: NativeDotProfileStore?
    var nativeScheduler: NativeScheduler?
    var nativeSchedulerLoop: Task<Void, Never>?
    let attachmentStore: NativeAttachmentStore
    private let artifactPersistenceEnabled: Bool
    var nativeKnowledgeQuery: @Sendable (URL, String, [String]) async -> KnowledgeClient.QueryResult = { base, query, collections in
        await KnowledgeClient(base: base).query(query, collections: collections)
    }
    private let pulseFeedProvider: (any PulseFeedProviding)?
    var isLive: Bool { nativeTransport != nil && repository != nil }
    var canSubmitChat: Bool { repository != nil }
    @Published var conversationTurns: [NativeConversationTurn] = []
    @Published var turnStatuses: [UUID: String] = [:]
    @Published var chatCheckpoints: [String: NativeChatCheckpoint] = [:] {
        didSet { lookBackOpen.set(Set(chatCheckpoints.keys).union(chatClearedResults.keys)) }
    }
    let lookBackOpen = NativeChatLookBackGate()
    @Published var compactingChats: Set<String> = []
    @Published var compactionFailures: Set<String> = []
    var chatClearedResults: [String: String] = [:] {
        didSet { lookBackOpen.set(Set(chatCheckpoints.keys).union(chatClearedResults.keys)) }
    }
    var compactionPolicy = NativeChatCompactionPolicy.standard
    var compactionContexts: [UUID: NativeChatCompactionContext] = [:]
    var lastChatBudgets: [String: NativeChatBudget] = [:]
    var chatIdleLoop: Task<Void, Never>?
    @Published var turnConfirmations: [UUID: NativeToolConfirmationRequest] = [:]
    var turnConfirmationTokens: [UUID: UUID] = [:]
    var turnExecutions: [UUID: NativeTurnExecution] = [:]
    let ruleOfferSession = RuleOfferSession()
    static let turnProcessIdentity = UUID().uuidString
    var suspendsTurnScheduling = false
    var isSchedulingTurns = false
    var turnSchedulingRerun = false
    var conversationTurnLoop: Task<Void, Never>?
    var conversationTurnToken: [Int64]?
    var dirtyTurnConversations: Set<String> = []
    var conversationTurnHeaders: [UUID: NativeConversationTurnHeader] = [:]
    var isPulseConfigured: Bool { client != nil }
    var mediaBase: String? { client?.base.absoluteString }
    var currentNativeConfig: NativeChatConfig? { nativeConfig }
    var hasChatTransport: Bool { nativeTransport != nil }

    init(veraAPI: VeraAPIClient? = nil,
         nativeConfig: NativeChatConfig?, nativeTransport: (any NativeChatTransport)?,
         repository: (any ChatRepository)?, repositoryError: String? = nil,
         nativeTransportFactory: @escaping (NativeChatConfig) -> (any NativeChatTransport)? = { NativeChatClient.foreground(config: $0) },
         nativeSystemPrompt: String = NativeChatSettings.defaultSystemPrompt,
         nativePersonaID: String? = nil,
         nativeOwnerName: String? = nil,
         nativeAssistantName: String? = nil,
         nativeEnabledToolIDs: Set<String> = [],
         nativeCapabilityOverrides: [String: ModelCapabilityProfile] = [:],
         visionBridgeConfig: VisionBridgeConfig? = nil,
         visionBridgeTransportFactory: ((VisionBridgeConfig) -> any NativeChatTransport)? = nil,
         nativeMemorySettings: NativeMemorySettings = .fresh,
         nativeMemoryService: (any NativeMemoryServing)? = nil,
         nativeRules: NativeRules = .defaults,
         nativeToolRegistry: NativeToolRegistry? = nil,
         nativeMCP: NativeMCPManager? = nil,
         capabilityDeclarations: [NativeToolDeclaration] = [],
         pulseFeed: (any PulseFeedProviding)? = nil,
         attachmentStore: NativeAttachmentStore = NativeAttachmentStore(),
         startupCleanup: StartupCleanup? = nil,
         nativeTaskConfiguration: NativeTaskConfiguration? = nil,
         nativeTaskClient: NativeTaskClient? = nil,
         nativeResearchOptions: NativeTaskResearchOptions = .standard,
         nativeTaskEnrollment: NativeTaskProfileBinding? = nil,
         nativeSearchAvailable: @escaping @Sendable () -> Bool = { NativeWebSearch.resolvedBase() != nil },
         artifactPersistenceEnabled: Bool = true) {
        self.nativeSearchAvailable = nativeSearchAvailable
        self.artifactPersistenceEnabled = artifactPersistenceEnabled
        let localEngine: NativeTaskLocalEngine?
        let companionRelay = NativeCompanionWorkerRelay()
        companionWorkerRelay = companionRelay
        let identity = NativeWorkerIdentitySource()
        identity.update(assistantName: CompanionSubject(nativeAssistantName).name, ownerName: nativeOwnerName)
        nativeWorkerIdentity = identity
        if nativeTaskClient == nil, let local = repository as? LocalChatRepository {
            localEngine = NativeTaskLocalEngine.workers(database: local.database,
                search: .live(base: { NativeWebSearch.resolvedBase() }),
                identity: NativeWorkerOrigin.resolver(identity, database: local.database),
                companion: companionRelay)
        } else {
            localEngine = nil
        }
        nativeTaskLocalEngine = localEngine
        let nativeTaskClient = nativeTaskClient ?? localEngine?.client ?? .live
        let taskEngine = NativeTaskEngineSelection(localEngine != nil ? NativeTaskLocalEngine.identity.base : veraAPI?.base)
        self.nativeTaskEngine = taskEngine
        self.nativeTaskTrackingClient = nativeTaskClient
        self.nativeTaskConfiguration = nativeTaskConfiguration
        self.nativeTaskEnrollment = nativeTaskEnrollment
        self.nativeTaskRepository = repository as? any NativeTaskRepository
        if let taskRepository = repository as? any NativeTaskRepository {
            nativeTaskService = NativeTaskHandoffService(repository: taskRepository, client: nativeTaskClient,
                                                       researchOptions: nativeResearchOptions, configuredBase: { taskEngine.base })
        } else {
            nativeTaskService = nil
        }
        let presses = NativeTaskStopPresses()
        nativeTaskStopPresses = presses
        if let taskRepository = repository as? any NativeTaskGenerationRepository, let nativeTaskConfiguration {
            nativeTaskBroker = NativeTaskGenerationBroker(repository: taskRepository, client: nativeTaskClient,
                configuredBase: { taskEngine.base },
                isProfileAvailable: { await nativeTaskConfiguration.isAvailable($0) },
                unavailableCode: { await nativeTaskConfiguration.unavailableCode($0) },
                profileState: { await nativeTaskConfiguration.state($0) },
                stopPressed: { presses.contains($0) },
                complete: { profile, job in
                    let config = try await nativeTaskConfiguration.load(profile)
                    return try await NativeTaskProvider.completion(config: config, binding: profile, job: job)
                })
        } else {
            nativeTaskBroker = nil
        }
        self.client = veraAPI
        self.nativeConfig = nativeConfig
        self.nativeTransport = nativeTransport
        self.nativeTransportFactory = nativeTransportFactory
        self.nativeSystemPrompt = nativeSystemPrompt
        self.nativePersonaID = nativePersonaID
        self.nativeOwnerName = nativeOwnerName
        self.companionName = CompanionSubject(nativeAssistantName).name
        self.nativeEnabledToolIDs = nativeEnabledToolIDs
        self.nativeCapabilityOverrides = nativeCapabilityOverrides
        self.visionBridgeConfig = visionBridgeConfig
        self.visionBridgeTransportFactory = visionBridgeTransportFactory
        self.nativeMemorySettings = nativeMemorySettings
        self.nativeMemoryService = nativeMemoryService
        self.memoryServiceKey = Self.memoryServiceKey(nativeMemoryService)
        self.nativeRules = nativeRules
        nativeRuleSource.setGlobal(nativeRules)
        nativeWorkerIdentity.attach(rules: nativeRuleSource)
        self.capabilityDeclarations = capabilityDeclarations
        self.nativeMCP = nativeMCP
        self.nativeToolRegistry = nativeToolRegistry
            ?? ChatStore.buildToolRegistry(capabilityDeclarations, attachments: attachmentStore)
        usesInjectedToolRegistry = nativeToolRegistry != nil
        self.repository = repository
        self.repositoryInitializationError = repositoryError
        self.pulseFeedProvider = pulseFeed
        self.attachmentStore = attachmentStore
        chatConfigurationError = repositoryError
        selectedID = conversations.first?.id
        prepareRuleRecords()
        loadChatCheckpoints()
        startChatIdleLoop()
        recoverDepartedServices()
        loadArtifacts()
        if artifactPersistenceEnabled, let artifactRepository, let local = repository as? LocalChatRepository,
           local.database.path == LocalChatRepository.defaultURL.path,
           Self.legacyImportAllowed(databaseCreatedThisLaunch: local.createdThisLaunch, headless: AppLocations.isHeadless,
                                    locations: AppLocations.current, index: Self.artifactsURL) {
            do { try Self.importLegacyCanvasLibrary(from: Self.artifactsURL, into: artifactRepository) }
            catch {
                chatConfigurationError = Self.libraryMoveLead + error.localizedDescription
            }
        }
        reloadArtifacts()
        reloadProjects()
        sweepRuleRecords()
        followServiceRuleTags()
        for conversation in conversations where !conversation.messages.isEmpty {
            reconcileTaskArtifacts(conversationID: conversation.id)
        }

        if let startupCleanup, let local = repository as? LocalChatRepository,
           startupCleanup.allows(database: URL(fileURLWithPath: local.database.path)),
           let referenced = try? local.strictReferencedAttachmentFileNames() {
            let store = attachmentStore
            let candidates = store.orphanCandidates(keeping: referenced)
            let mentionsNothing = referenced.isEmpty
            if !candidates.isEmpty && !mentionsNothing {
                Task.detached(priority: .utility) { store.removeOrphans(candidates, permit: startupCleanup) }
            }
        }
    }

    // MARK: - Canvas / artifacts

    static var artifactsURL: URL {
        let index = AppLocations.current.artifactsIndex
        AppLocations.refuseRealData(index)
        try? FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        return index
    }

    func loadArtifacts() {
        guard artifactPersistenceEnabled else { return }
        AppLocations.refuseRealFile(Self.artifactsURL)
        if let d = try? Data(contentsOf: Self.artifactsURL),
           let arr = try? JSONDecoder().decode([Artifact].self, from: d) {
            artifactLibrary = arr
        }
    }

    func openArtifact(_ a: Artifact) {
        openWorkDocument = nil
        activeArtifact = a
        showCanvas = true
    }

    func closeCanvas() { showCanvas = false }

    deinit {
        conversationTurnLoop?.cancel()
        nativeSchedulerLoop?.cancel()
        nativeTaskRecoveryLoop?.cancel()
        nativeTaskGenerationLoop?.cancel()
        nativeTaskTrackingLoop?.cancel()
        if let nativeTaskTracker { Task { await nativeTaskTracker.stop() } }
        if let engine = nativeTaskLocalEngine { Task { await engine.stop() } }
    }

    /// Standalone constructor (screenshots / `Shot`): loads config and builds its own deps.
    convenience init() {
        let configStore = ConfigStore()
        let native = AppLocations.isHeadless ? nil : configStore.nativeResolved
        self.init(
            veraAPI: VeraAPIClient.resolved(model: native?.model ?? ""),
            nativeConfig: native,
            nativeTransport: native.map { NativeChatClient.foreground(config: $0) },
            repository: try? LocalChatRepository(inMemory: true),
            nativeOwnerName: configStore.ownerName,
            nativeAssistantName: configStore.suppliedAssistantName,
            nativeMemorySettings: .fresh)
    }

    static let libraryMoveLead = "Earlier canvas pieces couldn't move into your Library: "

    static func buildToolRegistry(
        _ declarations: [NativeToolDeclaration],
        attachments: NativeAttachmentStore = NativeAttachmentStore()
    ) -> NativeToolRegistry {
        let base: @Sendable () -> URL? = { VeraAPIClient.resolvedBase() }
        let imageBase: @Sendable () -> URL? = { NativeImageTools.resolvedBase() }
        return NativeToolRegistry(
            definitions: NativeRemindersTools.definitions(service: RemindersBridge.shared)
                + NativeWebTools.definitions(searchBase: { NativeWebSearch.resolvedBase() })
                + NativeWeatherTools.definitions()
                + NativeImageTools.definitions(base: imageBase, attachments: attachments)
                + NativeCapabilityTools.definitions(declarations, base: base))
    }

    static var builtInToolNames: Set<String> {
        Set(buildToolRegistry([]).definitions.map(\.name)).union([NativeTaskTools.toolName]).union(NativeFolderTools.toolNames).union(NativeCommandTools.toolNames)
            .union([NativeScheduleTools.toolName, NativeCompanionProfileTools.name]).union(CompanionTalkTools.names)
    }

    func reloadCapabilityTools(_ declarations: [NativeToolDeclaration]) {
        capabilityDeclarations = declarations
        guard !usesInjectedToolRegistry else { return }
        nativeToolRegistry = ChatStore.buildToolRegistry(declarations, attachments: attachmentStore)
    }

    func awaitToolConfirmation(_ activity: NativeToolActivity) async -> Bool {
        resolveToolConfirmation(false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: false)
                    return
                }
                toolConfirmationContinuation = continuation
                pendingToolConfirmation = NativeToolConfirmationRequest(activity: activity)
            }
        } onCancel: {
            Task { @MainActor in self.resolveToolConfirmation(false) }
        }
    }

    func resolveToolConfirmation(_ approved: Bool) {
        if let pending = pendingToolConfirmation,
           let messageID = turnConfirmations.first(where: { $0.value == pending })?.key {
            resolveTurnConfirmation(messageID, approved: approved, requestID: pending.id)
            return
        }
        guard let continuation = toolConfirmationContinuation else { return }
        toolConfirmationContinuation = nil
        pendingToolConfirmation = nil
        continuation.resume(returning: approved)
    }

    func adoptNative(
        _ cfg: NativeChatConfig,
        systemPrompt: String = NativeChatSettings.defaultSystemPrompt,
        activePersonaID: String? = nil,
        ownerName: String? = nil,
        companion: CompanionSubject? = nil,
        enabledToolIDs: Set<String>? = nil,
        capabilityOverrides: [String: ModelCapabilityProfile]? = nil,
        visionBridge: VisionBridgeConfig? = nil,
        memorySettings: NativeMemorySettings? = nil,
        memoryService: (any NativeMemoryServing)? = nil,
        rules: NativeRules? = nil,
        capabilityDeclarations: [NativeToolDeclaration]? = nil
    ) {
        nativeConfig = cfg
        nativeTransport = nativeTransportFactory(cfg)
        nativeSystemPrompt = systemPrompt
        nativePersonaID = activePersonaID
        nativeOwnerName = ownerName
        if let companion { adoptAssistantName(companion.name) }
        if let enabledToolIDs { updateNativeToolConsent(enabledToolIDs) }
        if let capabilityOverrides { nativeCapabilityOverrides = capabilityOverrides }
        visionBridgeConfig = visionBridge
        if let memorySettings { nativeMemorySettings = memorySettings }
        nativeMemoryService = memoryService
        if let rules { updateNativeRules(rules) }
        if let capabilityDeclarations { reloadCapabilityTools(capabilityDeclarations) }
        client = VeraAPIClient.resolved(model: cfg.model)
        if nativeTaskLocalEngine == nil { nativeTaskEngine.set(client?.base) }
        chatConfigurationError = nil
        Task { await connect() }
    }

    func connect() async {
        stashDraft()
        let previousSelected = selectedID
        let previousSection = section
        let unsaved = conversations.filter { !$0.isPersisted && $0.messages.isEmpty }
        if let repository {
            do {
                conversations = try repository.listConversations()
                chatConfigurationError = nil
                loadChatCheckpoints()
            } catch {
                conversations = []
                chatConfigurationError = "Local history couldn't open: \(error.localizedDescription)"
            }
        } else {
            conversations = []
            chatConfigurationError = repositoryInitializationError ?? "Local history couldn't open"
        }
        for convo in unsaved.reversed() where !conversations.contains(where: { $0.id == convo.id }) {
            conversations.insert(convo, at: 0)
        }
        ensureVeraThread()
        loadDotProfile()
        syncGrantSource()
        syncRuleSource()
        if let previousSelected, conversations.contains(where: { $0.id == previousSelected }) {
            select(previousSelected)
            section = previousSection
        } else {
            newConversation()
        }
        resumeConversationTurns()
        for conversation in conversations where !conversation.messages.isEmpty {
            reconcileTaskArtifacts(conversationID: conversation.id)
        }
        startNativeTaskRecovery()
        startNativeScheduler()
        await refreshPulse()
        reloadNativeMemory()
        runMemoryGroom()
        runNativeMemoryMaintenance()
        indexApprovedMemoryIfNeeded()
        startReconcileLoop()
        startMemoryGroomLoop()
    }

    /// Re-fetch the Pulse feed from vera-api (its standalone store). Reflects adds/deletes,
    /// and restores persisted bookmark state.
    func refreshPulse() async {
        guard let client else { return }
        async let cardsTask = client.fetchPulseCards()
        async let veinsTask = client.fetchPulseVeins()
        let (cards, veins) = await (cardsTask, veinsTask)
        pulseCards = cards
        pulseVeins = veins   // empty when vera-api is unconfigured or returns none
        bookmarkedPulseIDs = Set(cards.filter { $0.status == "bookmarked" }.map { $0.id })
        readPulseIDs = Set(cards.filter { $0.read }.map { $0.id })   // per-row read state
    }

    /// Mark a card read the moment its detail opens. Optimistic (insert + decrement the
    /// chip's unread now), then persist to vera-api and reconcile the counts on refresh. Idempotent.
    func markPulseRead(_ card: PulseCard) {
        guard !readPulseIDs.contains(card.id) else { return }
        readPulseIDs.insert(card.id)
        if let i = pulseVeins.firstIndex(where: { $0.kind == card.kind }), pulseVeins[i].unread > 0 {
            pulseVeins[i].unread -= 1
        }
        guard let client else { return }
        Task {
            await client.markPulseRead(id: card.id)
            await refreshPulse()   // reconcile unread counts + max severity from the server
        }
    }

    // MARK: - Pulse tiers: pinned ambient veins vs the research feed

    /// Kinds that have a pinned vein — every other kind falls into the research feed.
    private var veinedKinds: Set<String> { Set(pulseVeins.map { $0.kind }) }

    /// The research feed: cards whose kind has no pinned vein (research + any unknown kind).
    var feedCards: [PulseCard] { pulseCards.filter { !veinedKinds.contains($0.kind) } }

    /// Active cards for one vein (matched by kind), newest first as the store returns them.
    func veinCards(_ kind: String) -> [PulseCard] { pulseCards.filter { $0.kind == kind } }

    /// A vein's cards grouped by category in fixed order (Vera/Infra/Health/Updates),
    /// newest-first within each group (store order is preserved). Empty groups are dropped.
    func veinCardsByCategory(_ kind: String) -> [(PulseCategory, [PulseCard])] {
        let cards = veinCards(kind)
        return PulseCategory.allCases.compactMap { cat in
            let group = cards.filter { PulseCategory.of($0) == cat }
            return group.isEmpty ? nil : (cat, group)
        }
    }

    /// Restore or reject one grooming op, routed to the correct store by `op.store`.
    /// Restore = one-time undo; Reject = undo + don't-redo (suppressed next run). Optimistic state,
    /// then reconcile the feed. A "stale" result means a later run already changed the target.
    func restoreMemoryOp(_ card: PulseCard, _ op: GroomOp) { decideGroomOp(card, op, mode: "restore") }
    func rejectOp(_ card: PulseCard, _ op: GroomOp) { decideGroomOp(card, op, mode: "reject") }

    private func decideGroomOp(_ card: PulseCard, _ op: GroomOp, mode: String) {
        guard let client else { return }
        let key = "\(card.id):\(op.index)"
        restoreState[key] = "running"
        Task {
            let state = await client.decideGroomOp(store: op.store, mode: mode,
                                                   cardID: card.id, opIndex: op.index)
            restoreState[key] = (state == "done") ? (mode == "reject" ? "rejected" : "done") : state
            await refreshPulse()
        }
    }

    /// Approve/Reject a flagged-for-review proposal (a digest item) inline — reuses the
    /// digest decision path; Approve commits the staged action, Reject suppresses it.
    func decideProposal(_ card: PulseCard, _ item: PulseDigestItem, approve: Bool) {
        decideDigestItem(card, item, approve: approve)
    }

    private var reconcileStarted = false
    private func startReconcileLoop() {
        guard !reconcileStarted else { return }
        reconcileStarted = true
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.reconcile() }
        }
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30 * 1_000_000_000)
                guard let self else { return }
                await self.reconcile()
            }
        }
    }

    private func reconcile() async {
        await refreshPulse()
    }

    // MARK: - Bookmark + feedback

    func bookmarkPulse(_ card: PulseCard) {
        let turningOn = !bookmarkedPulseIDs.contains(card.id)
        if turningOn { bookmarkedPulseIDs.insert(card.id) } else { bookmarkedPulseIDs.remove(card.id) }
        guard let client else { return }
        Task { await client.setPulseBookmark(id: card.id, on: turningOn) }
    }

    /// Thumbs-up/down a Pulse card. Tapping the active thumb again clears it (no record on clear).
    func ratePulse(_ card: PulseCard, _ sentiment: String) {
        if pulseRatings[card.id] == sentiment { pulseRatings[card.id] = nil; return }
        pulseRatings[card.id] = sentiment
        guard let client else { return }
        Task {
            await client.postFeedback([
                "kind": "pulse", "sentiment": sentiment, "topic": card.title, "title": card.title,
                "content": card.body, "chat_id": card.id, "model": nativeConfig?.model ?? "",
            ])
        }
    }

    /// Confirm a Pulse action card → execute it server-side, then reflect the outcome.
    func confirmAction(_ card: PulseCard) {
        guard let action = card.action, let client else { return }
        actionState[card.id] = "running"
        Task {
            let out = await client.commitAction(token: action.token)
            if let out, (out["ok"] as? Bool) == true {
                actionState[card.id] = "done"
            } else {
                actionState[card.id] = "failed: " + ((out?["error"] as? String) ?? "error")
            }
        }
    }

    /// Dismiss a Pulse action card → drop the staged action; nothing runs.
    func dismissAction(_ card: PulseCard) {
        actionState[card.id] = "dismissed"
        guard let action = card.action, let client else { return }
        Task { await client.dismissAction(token: action.token) }
    }

    /// The live state of one digest item (local optimistic state overrides the stored state).
    func digestState(_ card: PulseCard, _ item: PulseDigestItem) -> String {
        digestItemState["\(card.id):\(item.itemID)"] ?? item.state
    }

    /// Approve (request) or skip one item of a digest card.
    func decideDigestItem(_ card: PulseCard, _ item: PulseDigestItem, approve: Bool) {
        guard let client else { return }
        let key = "\(card.id):\(item.itemID)"
        digestItemState[key] = "running"
        Task {
            let ok = await client.decideDigestItem(cardID: card.id, itemID: item.itemID, approve: approve)
            digestItemState[key] = ok ? (approve ? "approved" : "skipped") : "failed"
            // A successful apply changes the system: re-check so the card reflects reality
            // (the pending count drops) without waiting for the daily scheduled check.
            if ok, approve, card.category == "update" {
                await client.checkUpdatesNow()
                await refreshPulse()
            }
        }
    }

    /// Force a fresh stack-updates check, then refresh the feed (the updates card's "Check now").
    func checkUpdatesNow() {
        guard let client else { return }
        Task {
            await client.checkUpdatesNow()
            await refreshPulse()
        }
    }

    /// Go to the Pulse feed, dismissing any open card/vein detail. Lets the sidebar Pulse
    /// button act as a "back to feed" from anywhere inside Pulse.
    func goToPulse() {
        section = .pulse
        pulseDetail = nil
        pulseVeinDetail = nil
    }

    /// Approve-all / skip-all the still-pending items of a digest card.
    func decideDigestAll(_ card: PulseCard, approve: Bool) {
        guard let client else { return }
        for item in card.items where digestState(card, item) == "pending" {
            digestItemState["\(card.id):\(item.itemID)"] = "running"
        }
        Task {
            await client.decideDigestAll(cardID: card.id, approve: approve)
            for item in card.items where digestItemState["\(card.id):\(item.itemID)"] == "running" {
                digestItemState["\(card.id):\(item.itemID)"] = approve ? "approved" : "skipped"
            }
        }
    }

    /// Thumbs-up/down a chat response → preference data for later post-training (RLHF/DPO).
    func rateMessage(_ message: Message, in convo: Conversation, _ sentiment: String) {
        if messageRatings[message.id] == sentiment { messageRatings[message.id] = nil; return }
        messageRatings[message.id] = sentiment
    }

    func isVeraThread(_ id: String?) -> Bool { id != nil && id == veraThreadID }

    func followSavedCompanionName(of config: ConfigStore) {
        config.onSaved = { [weak self, weak config] in
            guard let self, let config else { return }
            self.refreshCompanionName(from: config)
        }
        refreshCompanionName(from: config)
    }

    func refreshCompanionName(from config: ConfigStore) {
        adoptAssistantName(config.suppliedAssistantName)
    }

    func adoptAssistantName(_ name: String?) {
        let next = CompanionSubject(name).name
        if companionName != next { companionName = next }
        nativeWorkerIdentity.update(assistantName: next, ownerName: nativeOwnerName)
        retitleVeraThread()
    }

    private func retitleVeraThread() {
        guard let veraThreadID, let index = conversations.firstIndex(where: { $0.id == veraThreadID }),
              conversations[index].title != companion.threadTitle else { return }
        conversations[index].title = companion.threadTitle
        try? repository?.saveConversation(conversations[index])
    }

    func ensureVeraThread() {
        if let existing = conversations.first(where: { $0.originType == Self.veraThreadOriginType && $0.originID == Self.veraThreadOriginID }) {
            veraThreadID = existing.id
            retitleVeraThread()
            return
        }
        guard let repository else { veraThreadID = nil; return }
        var thread = Conversation(id: UUID().uuidString, title: companion.threadTitle, messages: [], updatedAt: Date(),
                                  originType: Self.veraThreadOriginType, originID: Self.veraThreadOriginID)
        do {
            try repository.saveConversation(thread)
            thread.isPersisted = true
            conversations.append(thread)
            veraThreadID = thread.id
            resolveCompanionConfigurationError(CompanionErrorCopy.threadLead)
        } catch {
            veraThreadID = nil
            reportCompanionConfigurationError(CompanionErrorCopy.threadLead, cause: error)
        }
    }

    func openVeraThread() {
        markCompanionSeen()
        guard let veraThreadID else { section = .vera; return }
        stashDraft()
        section = .vera
        selectedID = veraThreadID
        draft = drafts[veraThreadID] ?? ""
        loadMessagesIfNeeded(veraThreadID)
        prepareCompanionOpening()
        focusTick &+= 1
        revealWaitingCompanionWorkOnce()
    }

    private func stashDraft() {
        guard let selectedID else { return }
        if draft.isEmpty { drafts.removeValue(forKey: selectedID) } else { drafts[selectedID] = draft }
    }

    func loadMessagesIfNeeded(_ id: String) {
        if isVeraThread(id) { loadCompanionMarks() }
        guard let repository,
              let idx = conversations.firstIndex(where: { $0.id == id }),
              conversations[idx].messages.isEmpty else { return }
        do {
            let msgs = try repository.messages(conversationID: id)
            conversations[idx].messages = msgs
            refreshPreferenceMarkers(conversationID: id)
        } catch {
            chatConfigurationError = "Messages couldn't load: \(error.localizedDescription)"
        }
    }

    func select(_ id: String) {
        selectedScheduleID = nil
        pendingScrollMessageID = nil
        if let current = selectedID, isVeraThread(current), !isVeraThread(id), section == .vera { markCompanionSeen() }
        if isVeraThread(id) { markCompanionSeen() }
        stashDraft()
        if selectedID != id { pendingDocumentMessageID = nil }
        section = isVeraThread(id) ? .vera : .chat
        selectedID = id
        if !isVeraThread(id) { lastFocusedConversationID = id }
        draft = drafts[id] ?? ""
        loadMessagesIfNeeded(id)
        reconcileTaskArtifacts(conversationID: id)
        if isVeraThread(id) { revealWaitingCompanionWorkOnce() }
    }

    func openSchedule(_ id: String) {
        scheduleNotice = nil
        suggestionChatID = nil
        selectedScheduleID = id
        guard let schedule = schedules.first(where: { $0.id == id }), schedule.owner != .dot, let conversationID = schedule.conversationID else { return }
        if !conversations.contains(where: { $0.id == conversationID }), let repository,
           let stored = try? repository.listConversations().first(where: { $0.id == conversationID }) {
            conversations.insert(stored, at: 0)
        }
        guard conversations.contains(where: { $0.id == conversationID }) else {
            scheduleNotice = "The chat that held this run is gone."
            return
        }
        stashDraft()
        if selectedID != conversationID { pendingDocumentMessageID = nil }
        selectedID = conversationID
        draft = drafts[conversationID] ?? ""
        loadMessagesIfNeeded(conversationID)
        reconcileTaskArtifacts(conversationID: conversationID)
    }

    func startSuggestion(_ prompt: String) {
        stashDraft()
        let convo = Conversation(id: UUID().uuidString, title: "New chat", messages: [], updatedAt: Date())
        conversations.insert(convo, at: 0)
        section = .scheduled
        selectedID = convo.id
        suggestionChatID = convo.id
        draft = ""
        lastFocusedConversationID = convo.id
        if !sendText(prompt, conversationID: convo.id) {
            draft = prompt
            focusTick &+= 1
        }
    }

    func openCompanionSchedule(_ id: String) {
        scheduleNotice = nil
        ensureVeraThread()
        guard let thread = veraThreadID else { return }
        select(thread)
        pendingScrollMessageID = latestScheduleMessage(id, in: thread)
    }

    func latestScheduleMessage(_ scheduleID: String, in conversationID: String) -> UUID? {
        let runs = scheduleRuns[scheduleID] ?? []
        let references = Set(runs.compactMap { $0.taskReferenceID?.lowercased() })
        let replies = Set(runs.compactMap { $0.messageID?.lowercased() })
        guard let conversation = conversations.first(where: { $0.id == conversationID }) else { return nil }
        return conversation.messages.last { message in
            let triggered = message.delivery.map { references.contains($0.referenceID.lowercased()) } ?? false
            return (triggered || replies.contains(message.id.uuidString.lowercased())) && TranscriptVisibility.shows(message, in: conversation)
        }?.id
    }

    func openChats() {
        if let id = lastFocusedConversationID, conversations.contains(where: { $0.id == id }) {
            select(id)
        } else {
            newConversation()
        }
    }

    var selected: Conversation? {
        guard let id = selectedID else { return nil }
        return conversations.first { $0.id == id }
    }

    // MARK: - Memory actions

    func inspectMemoryCitation(_ url: String) {
        guard let id = NativeMemoryCitation.recordID(url), let local = repository as? LocalChatRepository else { return }
        do {
            guard let record = try local.allMemories().first(where: { $0.id == id && $0.status != .deleted }) else {
                throw NativeMemoryEvidenceError.removed
            }
            let revision = NativeMemoryCitation.revision(url)
            if let revision, !(try local.memoryEvidence(id)).contains(where: { $0.revision == revision }) {
                throw NativeMemoryEvidenceError.unavailable
            }
            inspectedMemoryRevision = revision
            inspectedMemoryTrace = selectedID.flatMap { memoryRetrievalTraces[$0] }
            inspectedMemory = record
        } catch {
            memoryServiceState = .failed(memoryProblem(error, "memory_open_failed"))
            section = .memory
        }
    }

    func memoryEvidence(_ id: String) throws -> [NativeMemoryEvidence] {
        guard let local = repository as? LocalChatRepository else { throw NativeMemoryEvidenceError.unavailable }
        return try local.memoryEvidence(id)
    }

    func loadMemoryLibrary(now: Date? = nil) {
        reloadNativeMemory(now: now)
    }

    func reloadNativeMemory(now: Date? = nil) {
        guard !reloadingNativeMemory, let memoryRepository = repository as? any NativeMemoryRepository else { return }
        reloadingNativeMemory = true
        defer { reloadingNativeMemory = false }
        var refreshError: Error?
        if nativeMemorySettings.enabled, let local = repository as? LocalChatRepository {
            do { try local.refreshDomainProjections(now: now ?? nativeMemoryNow()) } catch { refreshError = error }
        }
        defer { if let refreshError { memoryServiceState = .retrievalUnavailable(memoryProblem(refreshError, "memory_refresh_failed")) } }
        memoryLibraryRevision += 1
        do {
            memoryRecords = try memoryRepository.allMemories().filter { $0.status != .deleted }
            memoryProposals = try memoryRepository.pendingProposals()
            memoryServiceState = settledMemoryState()
        } catch {
            memoryServiceState = .failed(memoryProblem(error, "memory_library_failed", lead: MemoryScreenCopy.libraryCouldntOpen))
        }
    }

    func settledMemoryState() -> NativeMemoryServiceState {
        guard nativeMemorySettings.enabled else { return .off }
        if !memoryAddressFailures.isEmpty, nativeMemoryService != nil { return .unreachable(queuedMemoryTurns.count) }
        if let service = nativeMemoryService, !service.suggestionsConfigured { return .setupRequired }
        if !memoryProposals.isEmpty { return .pendingReview(memoryProposals.count) }
        return .ready
    }

    func memoryAnswered(_ operation: NativeMemoryOperation) {
        memoryAddressFailures[operation] = nil
    }

    func memoryAddressFailed(_ error: NativeMemoryServiceError?, _ operation: NativeMemoryOperation) {
        guard let error, error.isUnreachable else { return }
        memoryAddressFailures[operation] = error.isServerError || memoryAddressFailures[operation] == true
    }

    nonisolated static func memoryServiceKey(_ service: (any NativeMemoryServing)?) -> String {
        guard let service else { return "" }
        if let real = service as? NativeMemoryService {
            let configuration = real.configuration
            return [configuration.baseURL.absoluteString, configuration.embeddingsModel, configuration.extractionModel,
                    configuration.rerankModel].joined(separator: "|")
        }
        return String(describing: ObjectIdentifier(service as AnyObject))
    }

    func updateNativeRules(_ rules: NativeRules) {
        nativeRules = rules
        nativeRuleSource.setGlobal(rules)
    }

    func updateNativeMemory(
        settings: NativeMemorySettings, service: (any NativeMemoryServing)?
    ) {
        memoryProbeGeneration += 1
        nativeMemorySettings = settings
        nativeMemoryService = service
        let key = Self.memoryServiceKey(service)
        if key != memoryServiceKey {
            memoryServiceKey = key
            memoryAddressFailures = [:]
        }
        reloadNativeMemory()
        runMemoryGroom()
        runNativeMemoryMaintenance()
        if service == nil { memoryEndpointStatus = .notConfigured }
        else if case .checking = memoryEndpointStatus { Task { await probeMemoryEndpoint() } }
        indexApprovedMemoryIfNeeded()
    }

    @discardableResult
    func probeMemoryEndpoint() async -> NativeMemoryEndpointStatus {
        memoryProbeGeneration += 1
        let generation = memoryProbeGeneration
        guard let service = nativeMemoryService else {
            memoryEndpointStatus = .notConfigured
            return memoryEndpointStatus
        }
        memoryEndpointStatus = .checking
        do {
            let models = try await service.probe()
            guard generation == memoryProbeGeneration else { return memoryEndpointStatus }
            memoryEndpointStatus = .connected(models: models.count)
            memoryAddressFailures = memoryAddressFailures.filter { $0.value && $0.key != .probe }
            indexApprovedMemoryIfNeeded()
            await drainQueuedMemoryTurns()
            if case .unreachable = memoryServiceState, queuedMemoryTurns.isEmpty { reloadNativeMemory() }
        } catch {
            Self.logMemoryProblem(error, "memory_probe_failed")
            guard generation == memoryProbeGeneration else { return memoryEndpointStatus }
            memoryEndpointStatus = .unreachable(NativeMemoryServiceError.settingsDetail(error))
            let failure = error as? NativeMemoryServiceError
            memoryAddressFailed(failure, .probe)
            if failure?.isUnreachable == true, memoryServiceState.isSettled {
                memoryServiceState = .unreachable(queuedMemoryTurns.count)
            }
        }
        return memoryEndpointStatus
    }

    nonisolated static func logMemoryProblem(_ error: Error, _ event: String) {
        if case .unreachable(let detail)? = error as? NativeMemoryServiceError {
            memoryLog.error("memory_unreachable \(event, privacy: .public) \(detail, privacy: .public)")
        } else if case .serverError(let status)? = error as? NativeMemoryServiceError {
            memoryLog.error("memory_server_error \(event, privacy: .public) HTTP \(status, privacy: .public)")
        } else {
            memoryLog.error("\(event, privacy: .public) \(error.localizedDescription, privacy: .public)")
        }
    }

    func memoryProblem(_ error: Error, _ event: String, lead: String? = nil) -> String {
        Self.logMemoryProblem(error, event)
        return MemoryScreenCopy.problem(error, lead: lead)
    }

    func memoryFailureState(_ error: Error, _ operation: NativeMemoryOperation) -> NativeMemoryServiceState {
        Self.logMemoryProblem(error, "memory_failed")
        let failure = error as? NativeMemoryServiceError
        if failure == .notConfigured { return settledMemoryState() }
        memoryAddressFailed(failure, operation)
        if failure?.isUnreachable == true { return .unreachable(queuedMemoryTurns.count) }
        return .retrievalUnavailable(MemoryScreenCopy.problem(error))
    }

    var memoryRecallDescription: String {
        guard nativeMemorySettings.enabled else { return "" }
        guard let service = nativeMemoryService else { return "Recall uses local search only until a memory endpoint is set." }
        if !semanticRecallAvailable(service, settings: nativeMemorySettings) { return "Recall uses local search only until an embeddings model is chosen." }
        switch memoryEndpointStatus {
        case .unreachable: return "The memory endpoint is unreachable, so recall uses local search for now."
        default:
            if let status = memoryVectorStatus, !status.complete { return "Recall uses local search until memory vectors finish preparing." }
            return "Recall combines local search with semantic search through the memory endpoint."
        }
    }

    private func semanticRecallAvailable(_ service: any NativeMemoryServing, settings: NativeMemorySettings) -> Bool {
        !settings.embeddingsModel.trimmingCharacters(in: .whitespaces).isEmpty || service.supportsSemanticRecall
    }

    private func enqueueMemoryTurn(_ turn: NativeMemoryQueuedTurn) {
        queuedMemoryTurns.removeAll { $0.turnKey == turn.turnKey }
        queuedMemoryTurns.append(turn)
        if queuedMemoryTurns.count > Self.queuedMemoryTurnLimit {
            queuedMemoryTurns.removeFirst(queuedMemoryTurns.count - Self.queuedMemoryTurnLimit)
        }
        memoryServiceState = .unreachable(queuedMemoryTurns.count)
    }

    func drainQueuedMemoryTurns() async {
        guard !queuedMemoryTurns.isEmpty, nativeMemoryService != nil, !drainingMemoryQueue else { return }
        drainingMemoryQueue = true
        defer { drainingMemoryQueue = false }
        let pending = queuedMemoryTurns
        queuedMemoryTurns = []
        for (offset, turn) in pending.enumerated() {
            guard nativeMemorySettings.enabled, nativeMemorySettings.generateFromChats, nativeMemoryService != nil else {
                for rest in pending[offset...] { enqueueMemoryTurn(rest) }
                return
            }
            guard queuedTurnStillAllowed(turn) else { continue }
            await learnFromCompletedTurn(
                user: turn.user, assistant: turn.assistant, source: turn.source,
                turnKey: turn.turnKey, conversationExcluded: turn.conversationExcluded,
                projectID: turn.projectID, resolveProject: false)
            if queuedMemoryTurns.contains(where: { $0.turnKey == turn.turnKey }) {
                for rest in pending[(offset + 1)...] { enqueueMemoryTurn(rest) }
                return
            }
        }
        if queuedMemoryTurns.isEmpty, case .unreachable(let waiting) = memoryServiceState, waiting > 0 {
            reloadNativeMemory()
        }
    }

    private func queuedTurnStillAllowed(_ turn: NativeMemoryQueuedTurn) -> Bool {
        guard let source = turn.source else { return !turn.conversationExcluded }
        guard let conversation = conversations.first(where: { $0.id == source.conversationID }) else { return false }
        return !conversation.memoryExcluded
    }

    func requestMemoryChange(_ request: String) {
        let trimmed = request.trimmingCharacters(in: .whitespacesAndNewlines)
        let sensitiveHandling = nativeMemorySettings.sensitiveHandling
        guard sensitiveHandling.allows(trimmed) else {
            memoryServiceState = .failed(MemoryScreenCopy.skippedSecret)
            return
        }
        guard nativeMemorySettings.enabled, !trimmed.isEmpty,
              let service = nativeMemoryService,
              let memoryRepository = repository as? any NativeMemoryRepository else {
            memoryServiceState = nativeMemorySettings.enabled ? .setupRequired : .off
            return
        }
        memoryServiceState = .indexing
        Task {
            do {
                let proposals = try await service.proposal(
                    request: trimmed, sensitiveHandling: sensitiveHandling,
                    existing: { try memoryRepository.extractionMemories() }, now: Date())
                try await saveMemoryProposals(
                    proposals, service: service, repository: memoryRepository,
                    flagged: NativeMemorySensitiveHandling.needsReview(trimmed),
                    allowed: { self.nativeMemorySettings.enabled })
                memoryAnswered(.suggest)
                reloadNativeMemory()
            } catch {
                memoryServiceState = memoryFailureState(error, .suggest)
            }
        }
    }

    func scanPastChatsIfAllowed() {
        guard nativeMemorySettings.enabled else {
            memoryServiceState = .off
            return
        }
        guard nativeMemorySettings.searchPastChats else {
            memoryServiceState = .notice(MemoryScreenCopy.scanIsOff)
            return
        }
        searchPastChatsForMemory()
    }

    private var pastChatScanAllowed: Bool {
        nativeMemorySettings.enabled && nativeMemorySettings.searchPastChats
    }

    nonisolated static func memoryScanMessages(_ messages: [Message]) -> [Message] {
        messages.filter { $0.contentType != .runOrigin && $0.delivery == nil }
    }

    func searchPastChatsForMemory() {
        guard nativeMemorySettings.enabled, nativeMemorySettings.searchPastChats,
              let service = nativeMemoryService,
              let memoryRepository = repository as? any NativeMemoryRepository else {
            memoryServiceState = nativeMemorySettings.enabled ? .setupRequired : .off
            return
        }
        let candidates = Array(conversations.lazy.filter { !$0.memoryExcluded }.prefix(12))
        memoryServiceState = .indexing
        Task {
            do {
                var reviewedTurns = 0
                var reviewedBytes = 0
                search: for conversation in candidates where reviewedTurns < 12 {
                    let messages = Self.memoryScanMessages(conversation.messages.isEmpty
                        ? try repository?.recentMessages(conversationID: conversation.id, limit: 48) ?? []
                        : Array(conversation.messages.suffix(48)))
                    for index in messages.indices where reviewedTurns < 12 {
                        guard pastChatScanAllowed else { break search }
                        let sensitiveHandling = nativeMemorySettings.sensitiveHandling
                        guard messages[index].role == .user,
                              messages.indices.contains(index + 1),
                              messages[index + 1].role == .assistant,
                              NativeMemoryExtractionPolicy.disposition(
                                user: messages[index].text, assistant: messages[index + 1],
                                conversationExcluded: conversation.memoryExcluded,
                                sensitiveHandling: sensitiveHandling) == .eligible else { continue }
                        let turnBytes = NativeMemorySafety.boundedUTF8(
                            messages[index].text, maximumBytes: 4_000).utf8.count
                            + NativeMemorySafety.boundedUTF8(
                                messages[index + 1].text, maximumBytes: 4_000).utf8.count
                        guard reviewedBytes + turnBytes <= 48_000 else { break search }
                        let extraction = try await service.extraction(
                            user: messages[index].text, assistant: messages[index + 1].text,
                            sourceConversationID: conversation.id,
                            sourceMessageID: messages[index].id.uuidString,
                            projectID: conversation.projectID.flatMap { project($0)?.id },
                            sensitiveHandling: sensitiveHandling,
                            existing: { try memoryRepository.extractionMemories() }, now: Date())
                        guard pastChatScanAllowed else { break search }
                        let flagged = NativeMemorySensitiveHandling.needsReview(
                            messages[index].text, messages[index + 1].text)
                        try await saveMemoryProposals(
                            extraction.proposals, service: service, repository: memoryRepository,
                            flagged: flagged,
                            sourceText: messages[index].text,
                            allowed: { self.pastChatScanAllowed })
                        stageDomainCandidates(
                            extraction,
                            source: NativeMemoryTurnSource(conversationID: conversation.id,
                                messageID: messages[index].id.uuidString, date: messages[index].createdAt),
                            sourceText: messages[index].text,
                            turnKey: conversation.id + "|" + messages[index].id.uuidString,
                            flagged: flagged, projectID: conversation.projectID.flatMap { project($0)?.id },
                            allowed: { self.pastChatScanAllowed })
                        reviewedTurns += 1
                        reviewedBytes += turnBytes
                    }
                }
                if reviewedTurns > 0 { memoryAnswered(.suggest) }
                reloadNativeMemory()
            } catch {
                memoryServiceState = memoryFailureState(error, .suggest)
            }
        }
    }

    func openMemorySource(conversationID: String?) {
        openMemorySource(conversationID: conversationID, messageID: nil)
    }

    func openMemorySource(conversationID: String?, messageID: String?, expectedText: String? = nil) {
        openMemorySource(conversationID: conversationID, messageID: messageID,
                         snapshot: expectedText.map(NativeMemorySourceSnapshot.text) ?? .untracked)
    }

    func openMemorySource(conversationID: String?, messageID: String?, snapshot: NativeMemorySourceSnapshot) {
        guard let conversationID,
              let conversation = conversations.first(where: { $0.id == conversationID }) else {
            memoryServiceState = .failed("The source conversation is no longer available on this Mac.")
            return
        }
        pendingHighlightMessageID = nil
        pendingSourceNotice = nil
        NativePiNativeContext.presentation.isSelected = false
        classicChatRequest += 1
        select(conversationID)
        let loaded = conversations.first(where: { $0.id == conversationID })?.messages ?? []
        let message = messageID.flatMap(UUID.init(uuidString:)).flatMap { id in
            loaded.first(where: { $0.id == id && $0.failure == nil })
        }
        if let message { pendingHighlightMessageID = message.id }
        let state: NativeMemorySourceState
        if conversation.memoryExcluded {
            state = .excluded
        } else if messageID != nil, message == nil {
            state = .deleted
        } else if message != nil, snapshot == .missing {
            state = .edited
        } else if let message, case .text(let text) = snapshot, text != message.text {
            state = .edited
        } else {
            state = .ok
        }
        guard state != .ok else { return }
        pendingSourceNotice = NativeMemorySourceNotice(
            conversationID: conversationID, state: state, message: state.message)
    }

    func dismissSourceNotice() {
        pendingSourceNotice = nil
    }

    func memorySource(_ record: NativeMemoryRecord) -> (conversationID: String?, messageID: String?, snapshot: NativeMemorySourceSnapshot) {
        if let latest = try? memoryEvidence(record.id).max(by: { $0.revision < $1.revision }) {
            return (latest.record.sourceConversationID ?? record.sourceConversationID,
                    latest.record.sourceMessageID ?? record.sourceMessageID,
                    latest.sourceText.map(NativeMemorySourceSnapshot.text) ?? .missing)
        }
        return (record.sourceConversationID, record.sourceMessageID, .missing)
    }

    func openMemorySource(_ record: NativeMemoryRecord) {
        let source = memorySource(record)
        openMemorySource(conversationID: source.conversationID, messageID: source.messageID, snapshot: source.snapshot)
    }

    var currentMemorySettings: NativeMemorySettings { nativeMemorySettings }

    func clearPendingHighlight(_ id: UUID) {
        if pendingHighlightMessageID == id { pendingHighlightMessageID = nil }
    }

    func openDocumentWhenShown(_ messageID: UUID) {
        pendingDocumentMessageID = pendingHighlightMessageID == messageID ? messageID : nil
    }

    func takePendingDocument(_ messageID: UUID, in messages: [Message]) -> NativeResearchArtifact? {
        guard pendingDocumentMessageID == messageID, pendingHighlightMessageID == messageID,
              let message = messages.first(where: { $0.id == messageID }) else { return nil }
        pendingDocumentMessageID = nil
        return message.displayBlocks.lazy.compactMap { block -> NativeResearchArtifact? in
            if case .artifact(let artifact) = block { return artifact }
            return nil
        }.first
    }

    func proposeDomainRecord(_ entry: NativeDomainEntry, label: String) throws {
        guard nativeMemorySettings.enabled, let local = repository as? LocalChatRepository else { throw NativeDomainError.changed }
        _ = try local.stageDomainProposal(entry, label: label)
        reloadNativeMemory()
    }

    private func boundConsent(_ record: NativeMemoryRecord, grant: Bool) throws -> NativeMemoryRecord {
        var result = record
        var current: String?
        if let conversation = record.sourceConversationID, let message = record.sourceMessageID {
            guard let local = repository as? LocalChatRepository else { throw NativeMemoryEvidenceError.unavailable }
            current = try local.memorySourceVersion(conversationID: conversation, messageID: message)
            if grant, current == nil { throw NativeMemorySourceConsentError.sourceChanged }
        }
        if grant {
            result.sensitiveConsent = true
            result.sensitiveConsentVersion = current
        } else if result.sensitiveConsent == true, result.sourceMessageID != nil,
                  current == nil || current != result.sensitiveConsentVersion {
            result.sensitiveConsent = nil
            result.sensitiveConsentVersion = nil
        }
        return result
    }

    @discardableResult
    func acceptMemoryProposal(_ proposal: NativeMemoryProposal, editedDetails: [String]? = nil) -> Bool {
        guard let memoryRepository = repository as? any NativeMemoryRepository else { return false }
        do {
            if proposal.domain != nil {
                guard editedDetails == nil, let local = repository as? LocalChatRepository else { throw NativeDomainError.invalid }
                try local.approveDomainProposal(proposal)
                memoryLibraryRevision += 1
                reloadNativeMemory()
                indexApprovedMemoryIfNeeded()
                return true
            }
            let sensitive = proposal.sensitiveReview == true
            if sensitive, nativeMemorySettings.sensitiveHandling != .reviewOnly {
                memoryServiceState = .failed("This suggestion contains sensitive text. Set Sensitive information to Suggest for review only in Settings to accept it.")
                return false
            }
            if let conversation = proposal.sourceConversationID, let message = proposal.sourceMessageID,
               sensitive || proposal.sourceVersion != nil {
                if conversations.first(where: { $0.id == conversation })?.memoryExcluded == true {
                    memoryServiceState = .failed("This conversation is excluded from memory suggestions.")
                    return false
                }
                let current = (repository as? LocalChatRepository).flatMap {
                    try? $0.memorySourceVersion(conversationID: conversation, messageID: message)
                }
                guard let expected = proposal.sourceVersion, current == expected else {
                    memoryServiceState = .failed("The source message changed since this was suggested. Review it again.")
                    return false
                }
            }
            switch proposal.kind {
            case .create:
                var memory = NativeMemoryRecord(
                    id: UUID().uuidString, title: proposal.title,
                    summary: NativeMemorySensitiveHandling.unflagged(proposal.summary),
                    details: editedDetails ?? proposal.details, group: proposal.group,
                    category: proposal.category, bank: proposal.bank,
                    durability: proposal.durability, expiry: proposal.expiry, status: .approved,
                    embedding: nil, sourceConversationID: proposal.sourceConversationID,
                    sourceMessageID: proposal.sourceMessageID, createdAt: Date(), updatedAt: Date())
                memory.projectID = proposal.projectID
                memory = try boundConsent(memory, grant: sensitive)
                try memoryRepository.saveMemory(
                    memory, decision: editedDetails == nil ? .accepted : .edited,
                    note: "Approved memory proposal")
            case .update, .merge, .consolidate:
                guard var target = memoryRecords.first(where: { proposal.targetIDs.contains($0.id) }) else { return false }
                let expected = target
                target.title = proposal.title
                target.summary = NativeMemorySensitiveHandling.unflagged(proposal.summary)
                target.details = editedDetails ?? proposal.details
                target.group = proposal.group
                target.category = proposal.category
                target.bank = proposal.bank
                target.durability = proposal.durability
                target.expiry = proposal.expiry
                target.embedding = nil
                if let source = proposal.sourceConversationID, let message = proposal.sourceMessageID {
                    target.sourceConversationID = source
                    target.sourceMessageID = message
                }
                if let projectID = proposal.projectID { target.projectID = projectID }
                target = try boundConsent(target, grant: sensitive)
                target.updatedAt = Date()
                try memoryRepository.saveMemory(
                    target, decision: proposal.kind == .update ? .edited : .merged,
                    note: "Approved memory proposal", expected: expected)
                if proposal.kind == .merge || proposal.kind == .consolidate {
                    for id in proposal.targetIDs where id != target.id { try memoryRepository.deleteMemory(id) }
                }
            case .suppress:
                guard var target = memoryRecords.first(where: { proposal.targetIDs.contains($0.id) }) else { return false }
                let expected = target
                target.status = .suppressed
                target.embedding = nil
                target.updatedAt = Date()
                try memoryRepository.saveMemory(target, decision: .suppressed, note: "Approved suppression", expected: expected)
            case .expire, .delete, .cleanup:
                for id in proposal.targetIDs { try memoryRepository.deleteMemory(id) }
            }
            try memoryRepository.decideProposal(proposal.id, status: .accepted)
            reloadNativeMemory()
            indexApprovedMemoryIfNeeded()
            return true
        } catch {
            memoryServiceState = .failed(memoryProblem(error, "memory_approve_failed", lead: MemoryScreenCopy.couldntApprove))
            return false
        }
    }

    func dismissMemoryProposal(_ proposal: NativeMemoryProposal) {
        guard let memoryRepository = repository as? any NativeMemoryRepository else { return }
        do {
            try memoryRepository.decideProposal(proposal.id, status: .dismissed)
            reloadNativeMemory()
        } catch {
            memoryServiceState = .failed(memoryProblem(error, "memory_dismiss_failed", lead: MemoryScreenCopy.couldntDismiss))
        }
    }

    func deleteNativeMemory(_ memory: NativeMemoryRecord) {
        guard let memoryRepository = repository as? any NativeMemoryRepository else { return }
        do {
            try memoryRepository.deleteMemory(memory.id)
            reloadNativeMemory()
        } catch {
            memoryServiceState = .failed(memoryProblem(error, "memory_delete_failed", lead: MemoryScreenCopy.couldntDelete))
        }
    }

    @discardableResult
    func editNativeMemory(
        _ memory: NativeMemoryRecord, title: String, summary: String, details: [String]
    ) -> Bool {
        guard let memoryRepository = repository as? any NativeMemoryRepository else { return false }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDetails = details.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanTitle.isEmpty, cleanTitle.count <= 80,
              !cleanSummary.isEmpty, cleanSummary.count <= 180,
              !cleanDetails.isEmpty, cleanDetails.count <= 8,
              cleanDetails.allSatisfy({ $0.count <= 600 }) else {
            memoryServiceState = .failed("Keep the name, summary, and details concise before saving.")
            return false
        }
        do {
            var updated = memory
            updated.title = cleanTitle
            updated.summary = cleanSummary
            updated.details = cleanDetails
            updated.embedding = nil
            updated.updatedAt = Date()
            updated = try boundConsent(updated, grant: false)
            try memoryRepository.saveMemory(updated, decision: .edited, note: "Edited by the user", expected: memory)
            reloadNativeMemory()
            indexApprovedMemoryIfNeeded()
            return true
        } catch {
            memoryServiceState = .failed(memoryProblem(error, "memory_save_failed", lead: MemoryScreenCopy.couldntSave))
            return false
        }
    }

    func clearNativeMemory() {
        guard let memoryRepository = repository as? any NativeMemoryRepository else { return }
        do {
            for memory in try memoryRepository.approvedMemories() {
                try memoryRepository.deleteMemory(memory.id)
            }
            if let local = repository as? LocalChatRepository { try local.revokeUnprojectedDomainStreams() }
            memoryLibraryRevision += 1
            reloadNativeMemory()
        } catch {
            memoryServiceState = .failed(memoryProblem(error, "memory_clear_failed", lead: MemoryScreenCopy.couldntClear))
        }
    }

    var memoryGroomOutcomeDisplaySeconds: Double = 900
    @discardableResult
    func runMemoryGroom(
        dryRun: Bool = false, now: Date = Date(), calendar: Calendar = .current
    ) -> NativeMemoryGroomOutcome? {
        guard nativeMemorySettings.enabled,
              let memoryRepository = repository as? any NativeMemoryRepository else { return nil }
        do {
            let records = try memoryRepository.allMemories()
            let expired = NativeMemoryGroom.expired(records: records, now: now, calendar: calendar)
            if dryRun {
                let outcome = NativeMemoryGroomOutcome(
                    removedIDs: expired.map(\.id), invalidatedProposalCount: 0,
                    dryRun: true, error: nil, finishedAt: now)
                memoryGroomOutcome = outcome
                scheduleMemoryGroomOutcomeClear(outcome)
                return outcome
            }
            let liveIDs = Set(records.filter { $0.status != .deleted }.map(\.id))
                .subtracting(expired.map(\.id))
            let dangling = NativeMemoryGroom.danglingProposals(
                pending: try memoryRepository.pendingProposals(), liveRecordIDs: liveIDs)
            guard !expired.isEmpty || !dangling.isEmpty else {
                memoryGroomOutcome = nil
                return nil
            }
            var removedIDs: [String] = []
            for record in expired {
                try memoryRepository.deleteMemory(record.id, note: "Removed by the expiry groom")
                removedIDs.append(record.id)
            }
            for proposal in dangling {
                try memoryRepository.decideProposal(
                    proposal.id, status: .dismissed,
                    note: "Invalidated by the expiry groom: the target memory is gone",
                    memoryID: NativeMemoryGroom.missingTarget(of: proposal, liveRecordIDs: liveIDs))
            }
            let outcome = NativeMemoryGroomOutcome(
                removedIDs: removedIDs, invalidatedProposalCount: dangling.count,
                dryRun: false, error: nil, finishedAt: now)
            memoryGroomOutcome = outcome
            scheduleMemoryGroomOutcomeClear(outcome)
            reloadNativeMemory()
            return outcome
        } catch {
            Self.logMemoryProblem(error, "memory_groom_failed")
            let outcome = NativeMemoryGroomOutcome(
                removedIDs: [], invalidatedProposalCount: 0, dryRun: dryRun,
                error: error.localizedDescription, finishedAt: now)
            memoryGroomOutcome = outcome
            return outcome
        }
    }

    private func scheduleMemoryGroomOutcomeClear(_ outcome: NativeMemoryGroomOutcome) {
        let delay = UInt64(max(0, memoryGroomOutcomeDisplaySeconds) * 1_000_000_000)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, self.memoryGroomOutcome == outcome else { return }
            self.memoryGroomOutcome = nil
        }
    }

    private var memoryGroomLoopStarted = false
    private func startMemoryGroomLoop() {
        guard !memoryGroomLoopStarted else { return }
        memoryGroomLoopStarted = true
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 24 * 60 * 60 * 1_000_000_000)
                guard let self else { return }
                self.runMemoryGroom()
                self.runNativeMemoryMaintenance()
            }
        }
    }

    private func runNativeMemoryMaintenance() {
        guard nativeMemorySettings.enabled,
              let memoryRepository = repository as? any NativeMemoryRepository else { return }
        do {
            let records = try memoryRepository.allMemories()
            let pending = try memoryRepository.pendingProposals()
            for proposal in NativeMemoryMaintenance.proposals(records: records, existing: pending) {
                try memoryRepository.saveProposal(proposal)
            }
            reloadNativeMemory()
        } catch {
            memoryServiceState = .failed(memoryProblem(error, "memory_maintenance_failed", lead: MemoryScreenCopy.maintenanceFailed))
        }
    }

    func indexApprovedMemoryIfNeeded() {
        guard nativeMemorySettings.enabled, let service = nativeMemoryService, semanticRecallAvailable(service, settings: nativeMemorySettings) else {
            refreshMemoryVectorStatus()
            return
        }
        backfillMemoryVectorsIfNeeded()
    }

    func learnFromCompletedTurn(
        user: String, assistant: Message, source: NativeMemoryTurnSource?, turnKey: String, conversationExcluded: Bool,
        projectID: String? = nil, resolveProject: Bool = true
    ) async {
        let live = nativeMemorySettings
        guard live.enabled, live.generateFromChats,
              let memoryService = nativeMemoryService,
              let memoryRepository = repository as? any NativeMemoryRepository,
              NativeMemoryExtractionPolicy.disposition(
                user: user, assistant: assistant, conversationExcluded: conversationExcluded,
                sensitiveHandling: live.sensitiveHandling) == .eligible else { return }
        let generation = dotResetGeneration
        let wasVeraThread = source.map { isVeraThread($0.conversationID) } ?? false
        let allowed = {
            self.nativeMemorySettings.enabled && self.nativeMemorySettings.generateFromChats
                && self.memorySourceIsLive(source, generation: generation, wasVeraThread: wasVeraThread)
        }
        let projectID = resolveProject ? projectID ?? source.flatMap { projectForConversation($0.conversationID)?.id } : projectID
        do {
            let extraction = try await memoryService.extraction(
                user: user, assistant: assistant.text,
                sourceConversationID: source?.conversationID, sourceMessageID: source?.messageID,
                projectID: projectID, sensitiveHandling: live.sensitiveHandling,
                existing: { try memoryRepository.extractionMemories() }, now: Date())
            let flagged = NativeMemorySensitiveHandling.needsReview(user, assistant.text)
            try await saveMemoryProposals(
                extraction.proposals, service: memoryService, repository: memoryRepository,
                flagged: flagged, sourceText: source == nil ? nil : user, allowed: allowed)
            stageDomainCandidates(extraction, source: source, sourceText: user, turnKey: turnKey,
                                  flagged: flagged, projectID: projectID, allowed: allowed)
            memoryAnswered(.suggest)
            reloadNativeMemory()
        } catch let error as NativeMemoryServiceError where error.isEndpointOutage {
            Self.logMemoryProblem(error, "memory_extraction_failed")
            memoryAddressFailed(error, .suggest)
            memoryEndpointStatus = .unreachable(NativeMemoryServiceError.settingsDetail(error))
            enqueueMemoryTurn(NativeMemoryQueuedTurn(
                user: user, assistant: assistant, source: source, turnKey: turnKey,
                conversationExcluded: conversationExcluded, projectID: projectID))
        } catch {
            memoryServiceState = memoryFailureState(error, .suggest)
        }
    }

    private func stageDomainCandidates(
        _ extraction: NativeMemoryExtraction, source: NativeMemoryTurnSource?, sourceText: String,
        turnKey: String, flagged: Bool, projectID: String? = nil, allowed: () -> Bool
    ) {
        guard let local = repository as? LocalChatRepository, !flagged else { return }
        func skip(_ reason: String, _ index: Int) {
            try? local.recordDomainExtractionSkip(reason, key: turnKey + "|" + String(index))
        }
        for (index, reason) in extraction.skippedDomainEntries.enumerated() {
            guard nativeMemorySettings.enabled, allowed() else { return }
            skip(reason, -1 - index)
        }
        for (index, candidate) in extraction.domainEntries.prefix(NativeDomainCandidateParser.limit).enumerated() {
            guard nativeMemorySettings.enabled, allowed() else { return }
            guard let source else {
                skip("source is not saved on this Mac", index)
                continue
            }
            do {
                _ = try local.stageExtractedDomainEntry(
                    candidate, conversationID: source.conversationID, messageID: source.messageID,
                    sourceText: sourceText, fallbackDate: source.date, projectID: projectID)
            } catch let error as NativeDomainExtractionSkip {
                skip(error.reason, index)
            } catch {
                skip("the entry could not be staged", index)
            }
        }
    }

    private func saveMemoryProposals(
        _ proposals: [NativeMemoryProposal], service: any NativeMemoryServing,
        repository: any NativeMemoryRepository, flagged: Bool = false, sourceText: String? = nil,
        allowed: () -> Bool
    ) async throws {
        guard nativeMemorySettings.enabled, allowed() else { return }
        let existing = try repository.approvedMemories()
        let pending = try repository.pendingProposals().filter { $0.domain == nil && $0.sourceMessageID != nil }
        for proposal in proposals where NativeMemorySafety.proposalIsSafe(proposal) {
            guard nativeMemorySettings.enabled, allowed() else { return }
            var reconciled = proposal
            if proposal.kind == .create, existing.contains(where: { $0.embedding != nil }) {
                var embedding: [Double]?
                do {
                    embedding = try await service.embed(proposal.details.joined(separator: "\n"))
                    memoryAnswered(.embed)
                } catch {
                    memoryAddressFailed(error as? NativeMemoryServiceError, .embed)
                }
                if let embedding {
                    guard nativeMemorySettings.enabled, allowed() else { return }
                    reconciled = NativeMemoryReconciliation.reconcile(
                        proposal, candidateEmbedding: embedding, existing: existing)
                }
            }
            if flagged { reconciled = NativeMemorySensitiveHandling.flagged(reconciled) }
            if reconciled.sourceMessageID != nil, let sourceText {
                reconciled.sourceVersion = LocalChatRepository.memorySourceVersion(sourceText)
            }
            guard nativeMemorySettings.enabled, allowed() else { return }
            if reconciled.sourceMessageID != nil, let match = pending.first(where: {
                $0.kind == reconciled.kind && $0.title == reconciled.title && $0.summary == reconciled.summary
                    && $0.details == reconciled.details && $0.group == reconciled.group && $0.category == reconciled.category
                    && $0.bank == reconciled.bank && $0.durability == reconciled.durability && $0.expiry == reconciled.expiry
                    && $0.targetIDs == reconciled.targetIDs && $0.sensitiveReview == reconciled.sensitiveReview
                    && $0.sourceConversationID == reconciled.sourceConversationID && $0.sourceMessageID == reconciled.sourceMessageID
                    && $0.projectID == reconciled.projectID
            }) {
                if match.sourceVersion == reconciled.sourceVersion { continue }
                reconciled.id = match.id
                reconciled.createdAt = match.createdAt
                guard let local = repository as? LocalChatRepository else { continue }
                _ = try local.refreshPendingProposal(reconciled, replacing: match.sourceVersion)
                continue
            }
            try repository.saveProposal(reconciled)
        }
    }

    func newConversation() {
        stashDraft()
        section = .chat
        if let existing = conversations.first(where: {
            $0.title == "New chat" && $0.messages.isEmpty && $0.projectID == nil && !isVeraThread($0.id)
        }) {
            selectedID = existing.id
            draft = drafts[existing.id] ?? ""
        } else {
            let convo = Conversation(id: UUID().uuidString, title: "New chat", messages: [], updatedAt: Date())
            conversations.insert(convo, at: 0)
            selectedID = convo.id
            draft = ""
        }
        lastFocusedConversationID = selectedID
        focusTick &+= 1
    }

    func togglePin(_ id: String) {
        guard let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[i].pinned.toggle()
        conversations[i].updatedAt = Date()
        do { try repository?.saveConversation(conversations[i]) }
        catch { chatConfigurationError = "Pin state couldn't save: \(error.localizedDescription)" }
    }

    func renameConversation(_ id: String, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[i].title = trimmed
        conversations[i].titleSource = .user
        do { try repository?.saveConversation(conversations[i]) }
        catch { chatConfigurationError = "The new name couldn't save: \(error.localizedDescription)" }
        syncArtifactOrigin(conversationID: id, title: trimmed)
    }

    func generateTitleIfNeeded(conversationID: String) {
        guard generatesConversationTitles, !titleGenerationInFlight.contains(conversationID),
              !titleGenerationAttempted.contains(conversationID),
              let conversation = conversations.first(where: { $0.id == conversationID }),
              ConversationTitleGenerator.shouldGenerate(for: conversation, isAssistantThread: isVeraThread(conversationID)),
              let transport = nativeTransport, let model = nativeConfig?.model, !model.isEmpty,
              let user = conversation.messages.first(where: { $0.role == .user && $0.contentType != .runOrigin }),
              let reply = conversation.messages.first(where: { $0.role == .assistant && $0.delivery == nil && $0.contentType != .runOrigin }) else { return }
        titleGenerationInFlight.insert(conversationID)
        titleGenerationAttempted.insert(conversationID)
        let userID = user.id
        let timeout = titleGenerationTimeout
        Task {
            let title = await ConversationTitleGenerator.generate(
                transport: transport, model: model, user: user.text, assistant: reply.text, timeout: timeout)
            self.titleGenerationInFlight.remove(conversationID)
            guard let title,
                  let i = self.conversations.firstIndex(where: { $0.id == conversationID }),
                  self.conversations[i].titleSource == .fallback,
                  self.conversations[i].messages.first(where: { $0.role == .user && $0.contentType != .runOrigin })?.id == userID else { return }
            self.conversations[i].title = title
            self.conversations[i].titleSource = .generated
            try? self.repository?.saveConversation(self.conversations[i])
            self.syncArtifactOrigin(conversationID: conversationID, title: title)
        }
    }

    func nameSchedule(_ id: String) {
        guard generatesConversationTitles, let transport = nativeTransport, let model = nativeConfig?.model, !model.isEmpty,
              let store = nativeScheduleStore, let schedule = try? store.get(id) else { return }
        let first = schedule.title
        guard first == ScheduleEditor.name(from: schedule.instruction) else { return }
        let timeout = titleGenerationTimeout
        Task {
            guard let title = await ConversationTitleGenerator.generate(transport: transport, model: model, user: schedule.instruction, assistant: "", timeout: timeout),
                  var current = try? store.get(id), current.title == first else { return }
            current.title = title
            guard (try? store.save(current)) != nil else { return }
            self.reloadSchedules()
        }
    }

    func toggleMemoryExclusion(_ id: String) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[index].memoryExcluded.toggle()
        conversations[index].updatedAt = Date()
        do { try repository?.saveConversation(conversations[index]) }
        catch { chatConfigurationError = "The conversation memory setting could not save: \(error.localizedDescription)" }
        reloadNativeMemory()
    }

    var promptLibrary: (any NativePromptLibraryRepository)? {
        repository as? any NativePromptLibraryRepository
    }

    var activePersonaID: String? { nativePersonaID }

    var promptOwnerName: String? { nativeOwnerName }

    struct ResolvedPromptScopes: Equatable {
        var persona: String
        var userScope: String
        var instructions: String
        var projectName: String?
    }

    func resolvePromptScopes(conversationID: String?) -> ResolvedPromptScopes {
        var persona = nativeSystemPrompt
        var userScope = ""
        if let library = promptLibrary, let profiles = try? library.promptProfiles() {
            if let id = nativePersonaID,
               let active = profiles.first(where: { $0.id == id && $0.scope == .persona }) {
                persona = active.content
            } else if let first = profiles.first(where: { $0.scope == .persona }) {
                persona = first.content
            }
            userScope = profiles.filter { $0.scope == .user }
                .map(\.content).joined(separator: "\n\n")
        }
        let own = conversationID
            .flatMap { id in conversations.first(where: { $0.id == id })?.instructions } ?? ""
        let project = conversationID.flatMap(projectForConversation)
        let shared = project?.instructions
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let instructions = [shared, own].filter { !$0.isEmpty }.joined(separator: "\n\n")
        return ResolvedPromptScopes(persona: persona, userScope: userScope, instructions: instructions, projectName: project?.name)
    }

    func setConversationInstructions(_ id: String, _ text: String) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try NativePromptValidation.validateInstructions(trimmed)
        } catch {
            chatConfigurationError = error.localizedDescription
            return
        }
        conversations[index].instructions = trimmed.isEmpty ? nil : trimmed
        conversations[index].updatedAt = Date()
        do { try repository?.saveConversation(conversations[index]) }
        catch { chatConfigurationError = "The conversation instructions could not save: \(error.localizedDescription)" }
    }

    func setConversationGrounding(_ id: String, _ collectionIDs: [String]) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[index].grounding = collectionIDs
        conversations[index].updatedAt = Date()
        do { try repository?.saveConversation(conversations[index]) }
        catch { chatConfigurationError = "The grounding selection could not save: \(error.localizedDescription)" }
    }

    func adoptPersona(_ id: String?) {
        nativePersonaID = id
    }

    // id must be STABLE across renders (title is) — a fresh UUID each compute breaks SwiftUI's
    // LazyVStack identity and leaks the selected-row background onto a recycled slot.
    struct SidebarGroup: Identifiable { var id: String { title }; let title: String; let convos: [Conversation] }

    /// Conversations grouped for the sidebar: Pinned, then Recents bucketed by recency.
    func sidebarGroups(search: String) -> [SidebarGroup] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var seenIDs = Set<String>()
        let visible = conversations.filter {
            guard seenIDs.insert($0.id).inserted else { return false }
            guard $0.id != veraThreadID else { return false }
            return (!$0.messages.isEmpty || $0.isPersisted) && (q.isEmpty || $0.title.lowercased().contains(q))
        }
        let pinned = visible.filter { $0.pinned }.sorted { $0.updatedAt > $1.updatedAt }
        let rest = visible.filter { !$0.pinned }.sorted { $0.updatedAt > $1.updatedAt }
        var groups: [SidebarGroup] = []
        if !pinned.isEmpty { groups.append(.init(title: "Pinned", convos: pinned)) }
        let cal = Calendar.current, now = Date()
        func bucket(_ d: Date) -> String {
            if cal.isDateInToday(d) { return "Today" }
            if cal.isDateInYesterday(d) { return "Yesterday" }
            let days = cal.dateComponents([.day], from: d, to: now).day ?? 0
            return days < 7 ? "Previous 7 days" : (days < 30 ? "Previous 30 days" : "Older")
        }
        var byBucket: [String: [Conversation]] = [:]
        for c in rest { byBucket[bucket(c.updatedAt), default: []].append(c) }
        for b in ["Today", "Yesterday", "Previous 7 days", "Previous 30 days", "Older"] {
            if let cs = byBucket[b], !cs.isEmpty { groups.append(.init(title: b, convos: cs)) }
        }
        return groups
    }

    func deleteConversation(_ id: String, confirmed: Bool = false) {
        guard !isVeraThread(id) else { return }
        if !confirmed, !((try? artifactRepository?.artifactIDs(conversationID: id)) ?? []).isEmpty {
            requestDeleteConversation(id)
            return
        }
        suspendsTurnScheduling = true
        defer { suspendsTurnScheduling = false; scheduleConversationTurns() }
        for turn in conversationTurns where turn.conversationID == id {
            stopAnswer(turn.assistantMessageID)
        }
        do {
            try purgeConversation(id)
        } catch {
            discardedConversationIDs.remove(id)
            chatConfigurationError = "The conversation couldn't be deleted: \(error.localizedDescription)"
            return
        }
        let idx = conversations.firstIndex { $0.id == id }
        conversations.removeAll { $0.id == id }
        drafts.removeValue(forKey: id)
        if lastFocusedConversationID == id { lastFocusedConversationID = nil }
        if selectedID == id {
            let candidates = conversations.filter { !isVeraThread($0.id) }
            let next = idx.flatMap { candidates.indices.contains($0) ? candidates[$0] : candidates.last }
            selectedID = nil
            draft = ""
            if let next { select(next.id) }
        }
        reloadNativeMemory()
        if selectedID == nil { newConversation() }
    }

    func purgeConversation(_ id: String) throws {
        discardedConversationIDs.insert(id)
        let stored = (try? repository?.messages(conversationID: id)) ?? []
        let mirrored = (try? (repository as? LocalChatRepository)?.mirroredCardMessageIDs(originConversationID: id)) ?? []
        try repository?.deleteConversation(id)
        if !mirrored.isEmpty {
            for index in conversations.indices { conversations[index].messages.removeAll { mirrored.contains($0.id) } }
        }
        removeRules(for: .conversation(id))
        for message in stored {
            for attachment in message.attachments { attachmentStore.remove(attachment) }
        }
    }

    func discardVeraThread() {
        guard let id = veraThreadID else { return }
        do {
            try purgeConversation(id)
        } catch {
            reportCompanionConfigurationError(CompanionErrorCopy.resetLead, cause: error)
        }
        conversations.removeAll { $0.id == id }
        drafts.removeValue(forKey: id)
        discardCompanionMarks(conversationID: id)
        memoryRetrievalTraces[id] = nil
        if selectedID == id {
            selectedID = nil
            draft = ""
        }
        veraThreadID = nil
    }

    enum PulseContinuationState: Equatable {
        case opening
        case failed(String)
    }

    static let pulseContinuationDatabaseFailure = "Tandem couldn't create the local conversation. Try again."

    func openPulseInChat(_ card: PulseCard, onOpened: (() -> Void)? = nil) {
        if pulseContinuation[card.id] == .opening { return }
        guard let repository else {
            pulseContinuation[card.id] = .failed(Self.pulseContinuationDatabaseFailure)
            return
        }
        do {
            if let existing = try repository.conversation(originType: PulseSeed.originType, originID: card.id) {
                pulseContinuation[card.id] = nil
                openContinuation(existing, onOpened: onOpened)
                return
            }
        } catch {
            pulseContinuation[card.id] = .failed(Self.pulseContinuationDatabaseFailure)
            return
        }
        guard let provider = pulseFeedProvider ?? (client as (any PulseFeedProviding)?) else {
            pulseContinuation[card.id] = .failed("Pulse isn't connected. Set up the vera-api service to continue this card.")
            return
        }
        pulseContinuation[card.id] = .opening
        Task {
            let result = await provider.pulseFeed()
            finishContinuation(card: card, result: result, repository: repository, onOpened: onOpened)
        }
    }

    private func finishContinuation(
        card: PulseCard, result: PulseFeedResult, repository: any ChatRepository,
        onOpened: (() -> Void)?
    ) {
        switch result {
        case .unconfigured:
            pulseContinuation[card.id] = .failed("Pulse isn't connected. Set up the vera-api service to continue this card.")
        case .transport:
            pulseContinuation[card.id] = .failed("Pulse couldn't be reached. Try again.")
        case .malformed:
            pulseContinuation[card.id] = .failed("This Pulse card couldn't be opened.")
        case .success(let cards, let rawIDs):
            guard let fresh = cards.first(where: { $0.id == card.id }) else {
                pulseContinuation[card.id] = .failed(rawIDs.contains(card.id)
                    ? "This Pulse card couldn't be opened."
                    : "This Pulse card is no longer available.")
                return
            }
            let now = Date()
            let seed = PulseSeed.message(for: fresh, at: now)
            let conversation = Conversation(
                id: UUID().uuidString, title: fresh.title, messages: [seed],
                createdAt: now, updatedAt: now, isPersisted: true,
                originType: PulseSeed.originType, originID: fresh.id)
            do {
                try repository.createOriginConversation(conversation, seed: seed)
            } catch {
                if let existing = try? repository.conversation(
                    originType: PulseSeed.originType, originID: card.id) {
                    pulseContinuation[card.id] = nil
                    openContinuation(existing, onOpened: onOpened)
                } else {
                    pulseContinuation[card.id] = .failed(Self.pulseContinuationDatabaseFailure)
                }
                return
            }
            pulseContinuation[card.id] = nil
            conversations.insert(conversation, at: 0)
            pulseDetail = nil
            onOpened?()
            select(conversation.id)
            focusTick &+= 1
        }
    }

    private func openContinuation(_ conversation: Conversation, onOpened: (() -> Void)?) {
        if !conversations.contains(where: { $0.id == conversation.id }) {
            conversations.insert(conversation, at: 0)
        }
        pulseDetail = nil
        onOpened?()
        select(conversation.id)
        focusTick &+= 1
    }

    // MARK: - Attachments (composer)

    func addFiles(_ urls: [URL]) {
        attachmentError = nil
        let result = importAttachments(urls) { grantFolder($0) }
        attachments += result.attachments
        if let error = result.error { attachmentError = error }
    }

    func addPastedImages(_ images: [Data]) {
        attachmentError = nil
        let result = importPastedImages(images)
        attachments += result.attachments
        if let error = result.error { attachmentError = error }
    }

    func addCompanionFiles(_ urls: [URL]) {
        companionError = nil
        var skippedFolder = false
        let result = importAttachments(urls) { _ in skippedFolder = true }
        companionAttachments += result.attachments
        if let error = result.error {
            companionError = error
        } else if skippedFolder {
            companionError = "Folders can be added from the main window."
        }
    }

    func addCompanionPastedImages(_ images: [Data]) {
        companionError = nil
        let result = importPastedImages(images)
        companionAttachments += result.attachments
        if let error = result.error { companionError = error }
    }

    func removeCompanionAttachment(_ id: UUID) {
        companionError = nil
        for att in companionAttachments where att.id == id {
            if let record = att.nativeRecord { attachmentStore.remove(record) }
        }
        companionAttachments.removeAll { $0.id == id }
    }

    private func importAttachments(_ urls: [URL], folder: (URL) -> Void) -> (attachments: [Attachment], error: String?) {
        var imported: [Attachment] = []
        var failure: String?
        for url in urls {
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue {
                folder(url)
                continue
            }
            do {
                let record = try attachmentStore.save(url: url)
                imported.append(pendingAttachment(for: record, sourceURL: url))
            } catch {
                failure = error.localizedDescription
            }
        }
        return (imported, failure)
    }

    private func importPastedImages(_ images: [Data]) -> (attachments: [Attachment], error: String?) {
        var imported: [Attachment] = []
        var failure: String?
        for data in images {
            do {
                let record = try attachmentStore.save(data: data, preferredName: "Pasted image")
                imported.append(pendingAttachment(for: record, sourceURL: nil))
            } catch {
                failure = error.localizedDescription
            }
        }
        return (imported, failure)
    }

    private var companionReplies: [Message] {
        guard let veraThreadID, let thread = conversations.first(where: { $0.id == veraThreadID }) else { return [] }
        return thread.messages.filter { message in
            guard message.role == .assistant, message.state == .complete, message.contentType != .runOrigin else { return false }
            return message.delivery != nil ? TranscriptVisibility.shows(message) : !message.text.isEmpty
        }
    }

    var companionSeenReplyID: String? {
        if let cached = companionSeenStorage { return cached }
        let stored = companionDefaults.string(forKey: Self.companionSeenKey)
        companionSeenStorage = .some(stored)
        return stored
    }

    func markCompanionSeen() {
        setCompanionSeenReply(companionReplies.last?.id.uuidString ?? "")
    }

    func setCompanionSeenReplyForTesting(_ id: String?) {
        setCompanionSeenReply(id)
    }

    private func setCompanionSeenReply(_ id: String?) {
        guard companionSeenReplyID != id else { return }
        objectWillChange.send()
        companionSeenStorage = .some(id)
        if let id {
            companionDefaults.set(id, forKey: Self.companionSeenKey)
        } else {
            companionDefaults.removeObject(forKey: Self.companionSeenKey)
        }
    }

    var mainWindowShowsCompanionThread: Bool {
        guard let veraThreadID, selectedID == veraThreadID, section == .vera else { return false }
        return NSApp.windows.contains { $0.isVisible && !($0 is NSPanel) && $0.identifier?.rawValue.hasPrefix("main") == true }
    }

    var companionUnreadCount: Int {
        guard let marker = companionSeenReplyID else { return 0 }
        if mainWindowShowsCompanionThread { return 0 }
        let replies = companionReplies
        if marker.isEmpty { return replies.count }
        guard let index = replies.firstIndex(where: { $0.id.uuidString == marker }) else { return 0 }
        return replies.count - index - 1
    }

    var companionAwaitingApproval: Bool {
        guard let veraThreadID else { return false }
        return conversationTurns.contains { $0.conversationID == veraThreadID && turnConfirmations[$0.assistantMessageID] != nil }
    }

    func prepareCompanionThread(askForName: Bool = true) {
        ensureVeraThread()
        if let veraThreadID { loadMessagesIfNeeded(veraThreadID) }
        prepareCompanionOpening(askForName: askForName)
    }

    @discardableResult
    func sendCompanion() -> Bool {
        prepareCompanionThread(askForName: false)
        guard let veraThreadID else {
            reportCompanionPanelError(fallback: repositoryInitializationError ?? "Local history couldn't open")
            return false
        }
        let text = companionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let atts = companionAttachments
        guard !text.isEmpty || !atts.isEmpty else { return false }
        let imageCount = atts.filter { $0.nativeRecord?.isImage == true }.count
        let route = attachmentRoute(imageCount: imageCount)
        if route == .needsDecision {
            companionError = "This model can't take images from here. Open in Tandem to send them."
            return false
        }
        let note: MessageRouteNote?
        switch route {
        case .direct: note = MessageRouteNote(route: .direct)
        case .bridged: note = MessageRouteNote(route: .bridged, bridgeModel: effectiveBridgeConfig?.model)
        default: note = nil
        }
        markCompanionSeen()
        guard sendText(text, attachments: atts, routeNote: note, conversationID: veraThreadID, fromComposer: true) else {
            reportCompanionPanelError(fallback: "The message couldn't send.")
            return false
        }
        companionDraft = ""
        companionAttachments = []
        companionError = nil
        return true
    }

    private func pendingAttachment(for record: MessageAttachment, sourceURL: URL?) -> Attachment {
        let fileURL = record.fileName.flatMap { attachmentStore.url(for: $0) }
        let att = Attachment(url: sourceURL ?? fileURL ?? URL(fileURLWithPath: record.name))
        att.nativeRecord = record
        if let fileURL { AppLocations.refuseRealFile(fileURL) }
        if let fileURL, let image = NSImage(contentsOf: fileURL) {
            att.thumbnail = ImageEncoder.downscale(image, maxDim: 96)
        }
        att.status = .ready
        return att
    }

    func removeAttachment(_ id: UUID) {
        attachmentError = nil
        for att in attachments where att.id == id {
            if let record = att.nativeRecord { attachmentStore.remove(record) }
        }
        attachments.removeAll { $0.id == id }
    }

    struct PendingSendDecision: Identifiable, Equatable {
        let id = UUID()
        let text: String
        let modelID: String
        let imageCount: Int
        let imageLimit: Int?
    }

    struct BridgeTurnFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct NativeParameterRejectionPrompt: Identifiable, Equatable {
        let rejection: ModelParameterRejection
        let model: String
        let detail: String
        let conversationID: String
        var id: String { conversationID + "|" + rejection.key }
    }

    var activeCapabilityResolution: ModelCapabilityCatalog.Resolution? {
        guard let nativeConfig else { return nil }
        return ModelCapabilityCatalog.resolve(
            model: nativeConfig.model, overrides: nativeCapabilityOverrides)
    }

    var effectiveBridgeConfig: VisionBridgeConfig? {
        guard let bridge = visionBridgeConfig else { return nil }
        if let nativeConfig, bridge.isSameEndpoint(as: nativeConfig) {
            return nil
        }
        return bridge
    }

    func attachmentRoute(imageCount: Int) -> AttachmentRoute? {
        guard imageCount > 0 else { return nil }
        guard let resolution = activeCapabilityResolution else { return nil }
        return AttachmentPreflight.route(
            profile: resolution.profile, imageCount: imageCount,
            bridgeConfigured: effectiveBridgeConfig != nil)
    }

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let atts = attachments
        guard !text.isEmpty || !atts.isEmpty else { return }
        guard repository != nil else {
            chatConfigurationError = repositoryInitializationError ?? "Local history couldn't open"
            return
        }
        if compactFromComposer(text) {
            draft = ""
            return
        }
        if let selectedID { compactionFailures.remove(selectedID) }
        let imageCount = atts.filter { $0.nativeRecord?.isImage == true }.count
        let route = attachmentRoute(imageCount: imageCount)
        if route == .needsDecision, let model = nativeConfig?.model {
            let profile = activeCapabilityResolution?.profile
            pendingSendDecision = PendingSendDecision(
                text: text, modelID: model, imageCount: imageCount,
                imageLimit: profile?.acceptsImages == true
                    ? max(profile?.maxImagesPerRequest ?? 1, 1) : nil)
            return
        }
        let note: MessageRouteNote?
        switch route {
        case .direct: note = MessageRouteNote(route: .direct)
        case .bridged: note = MessageRouteNote(route: .bridged, bridgeModel: effectiveBridgeConfig?.model)
        default: note = nil
        }
        if sendText(text, attachments: atts, routeNote: note, fromComposer: true, reply: pendingReplyToSend) {
            draft = ""
            attachments = []
        }
    }

    func confirmSendWithoutAttachments() {
        guard pendingSendDecision != nil else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let atts = attachments
        pendingSendDecision = nil
        guard !text.isEmpty else {
            attachmentError = "There is no message text to send without the attachment. Add text or remove the attachment."
            return
        }
        if sendText(text, attachments: atts, routeNote: MessageRouteNote(route: .withheld), fromComposer: true, reply: pendingReplyToSend) {
            draft = ""
            attachments = []
        }
    }

    func cancelPendingSend() {
        pendingSendDecision = nil
    }

    /// Record the user's answer to a Vera structured question and send it as their next turn.
    func submitAsk(messageID: UUID, selections: [String], other: String) {
        guard repository != nil else {
            chatConfigurationError = repositoryInitializationError ?? "Local history couldn't open"
            return
        }
        guard let id = selectedID,
              let ci = conversations.firstIndex(where: { $0.id == id }),
              let mi = conversations[ci].messages.firstIndex(where: { $0.id == messageID }) else { return }
        var parts = selections
        let o = other.trimmingCharacters(in: .whitespacesAndNewlines)
        if !o.isEmpty { parts.append(o) }
        let answer = parts.joined(separator: ", ")
        guard !answer.isEmpty else { return }
        if sendText(answer) {
            conversations[ci].messages[mi].answered = true
            conversations[ci].messages[mi].answerText = answer
        }
    }

    @discardableResult
    func sendText(
        _ text: String, attachments atts: [Attachment] = [], routeNote: MessageRouteNote? = nil,
        conversationID: String? = nil, fromComposer: Bool = false, reply pendingReply: PendingReply? = nil
    ) -> Bool {
        guard let turnRepository, let repository else {
            chatConfigurationError = repositoryInitializationError ?? "Local history couldn't open"
            return false
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !atts.isEmpty,
              let id = conversationID ?? selectedID, let index = conversations.firstIndex(where: { $0.id == id }) else { return false }
        for active in conversationTurns.filter({ $0.conversationID == id && $0.companionEvent?.kind == .refinement && ($0.state == .pending || $0.state == .running) }) {
            stopAnswer(active.assistantMessageID, reason: "Stopped to answer your message.")
        }
        let user = Message(role: .user, text: text, attachments: atts.compactMap(\.nativeRecord), routeNote: routeNote)
        let reply = Message(role: .assistant, text: "", state: .streaming, modelID: nativeConfig?.model)
        var conversation = conversations[index]
        if conversation.title == "New chat" && conversation.titleSource == .fallback {
            conversation.title = text.isEmpty ? (user.attachments.first?.name ?? "New chat") : String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        }
        conversation.updatedAt = Date()
        conversation.isPersisted = true
        let scopes = resolvePromptScopes(conversationID: id)
        let mentions = mentionedToolIDs(in: text)
        let baseToolIDs = turnConsentedToolIDs(conversationID: id, mentions: mentions)
        var turn = NativeConversationTurn(id: UUID(), conversationID: id,
            userMessageID: user.id, assistantMessageID: reply.id, mode: .chat,
            profile: turnProfile(for: user.routeNote), enabledToolIDs: baseToolIDs,
            persona: scopes.persona, userScope: scopes.userScope, instructions: scopes.instructions, projectName: scopes.projectName,
            grounding: conversation.grounding, memorySettings: nativeMemorySettings, createdAt: Date(),
            history: NativeTurnHistoryMessage.snapshot(conversation.messages, current: user, mode: .chat))
        turn.dotContext = dotContext(for: id, requestText: fromComposer ? text : "")
        if fromComposer {
            turn.preferenceEligible = true
            if isVeraThread(id) { composerSentTurns[turn.id] = companionTalkCapture() }
        }
        do {
            let answered = answering(pendingReply, conversationID: id)
            if let answered, let local = turnRepository as? LocalChatRepository {
                try local.acceptTurn(turn, conversation: conversation, user: user, reply: reply, answering: answered)
            } else {
                try turnRepository.acceptTurn(turn, conversation: conversation, user: user, reply: reply)
            }
            if let pendingReply { recordReply(pendingReply, messageID: user.id, conversationID: id, saved: answered != nil && turnRepository is LocalChatRepository) }
            let stored = (try? repository.messages(conversationID: id)) ?? (conversation.messages + [user, reply])
            let live = Dictionary(uniqueKeysWithValues: conversation.messages.map { ($0.id, $0) })
            conversation.messages = LocalChatRepository.markingAnsweredAsks(stored.map { live[$0.id] ?? $0 })
            conversations[index] = conversation
            if !conversationTurns.contains(where: { $0.id == turn.id }) {
                conversationTurns.append(turn)
                conversationTurns.sort { $0.createdAt < $1.createdAt }
            }
            if fromComposer { composerSend = ComposerSend(conversationID: id, count: composerSend.count + 1) }
            generating = true
            chatConfigurationError = nil
        } catch {
            chatConfigurationError = "The message couldn't save: \(error.localizedDescription)"
            return false
        }
        scheduleConversationTurns()
        return true
    }

    func enrollLegacyAnswer(_ messageID: UUID) -> Bool {
        guard let ci = conversations.firstIndex(where: { $0.messages.contains(where: { $0.id == messageID }) }),
              let ri = conversations[ci].messages.firstIndex(where: { $0.id == messageID }), ri > 0,
              conversations[ci].messages[ri - 1].role == .user,
              conversations[ci].messages[ri].state == .interrupted else { return false }
        let conversation = conversations[ci]
        let user = conversation.messages[ri - 1]
        let reply = conversation.messages[ri]
        guard reply.toolActivities.allSatisfy({ NativeTurnSafety.canReplay($0) }) else {
            chatConfigurationError = "Check whether the earlier action completed, then send a new message."
            return false
        }
        let scopes = resolvePromptScopes(conversationID: conversation.id)
        let replayable = nativeEnabledToolIDs.intersection(NativeTurnSafety.replayableIDs)
        var turn = NativeConversationTurn(id: UUID(), conversationID: conversation.id,
            userMessageID: user.id, assistantMessageID: reply.id, mode: conversation.mode,
            profile: turnProfile(for: user.routeNote), enabledToolIDs: isVeraThread(conversation.id) ? dotToolIDs(base: replayable) : replayable,
            persona: scopes.persona, userScope: scopes.userScope, instructions: scopes.instructions, projectName: scopes.projectName,
            grounding: conversation.grounding, memorySettings: nativeMemorySettings, createdAt: Date(),
            history: NativeTurnHistoryMessage.snapshot(Array(conversation.messages.prefix(ri - 1)), current: user))
        turn.dotContext = dotContext(for: conversation.id, requestText: "")
        do {
            try turnRepository?.enrollLegacyTurn(turn)
            conversations[ci].messages[ri].state = .streaming
            conversations[ci].messages[ri].failure = nil
            markAnsweredAsk(conversation: ci, reply: ri)
            scheduleConversationTurns()
            return true
        } catch {
            chatConfigurationError = "The saved answer couldn't retry: \(error.localizedDescription)"
            return false
        }
    }

    func applyNativeOptions(_ cfg: NativeChatConfig) {
        nativeConfig = cfg
        nativeTransport = nativeTransportFactory(cfg)
    }

    func retryLastTurn(conversationID: String? = nil) {
        guard let conversation = conversations.first(where: { $0.id == (conversationID ?? selectedID) }),
              let reply = conversation.messages.last, reply.role == .assistant, reply.state == .interrupted else { return }
        retryAnswer(reply.id)
    }

    func updateNativeToolConsent(_ enabled: Set<String>) {
        nativeEnabledToolIDs = enabled
    }

    var mentionCatalog: ComposerMentionCatalog {
        let webAvailable = VeraAPIClient.resolvedBase() != nil
        var items = [ComposerMentionCatalog.filesItem, ComposerMentionCatalog.folderItem]
            + ComposerMentionCatalog.builtIns(webAvailable: nativeSearchAvailable(), imageAvailable: NativeImageTools.resolvedBase() != nil)
            + capabilityDeclarations.map { ComposerMentionCatalog.capability($0, webAvailable: webAvailable) }
        for server in nativeMCP?.servers ?? [] {
            let allowed = server.tools.filter { nativeMCP?.authority.access.allowed($0, scope: "focused") == true }
            items.append(ComposerMentionCatalog.plugin(name: server.configuration.name, serverID: server.id,
                connected: server.connected, toolIDs: server.tools.map(\.id), allowedIDs: allowed.map(\.id)))
        }
        return ComposerMentionCatalog(items: items)
    }

    func mentionedToolIDs(in text: String) -> Set<String> {
        ComposerMentions.resolve(text, catalog: mentionCatalog)
    }

    func turnToolIDs(for text: String) -> Set<String> {
        enabledNativeToolIDs.union(mentionedToolIDs(in: text))
    }

    func turnToolAuthority(for turn: NativeConversationTurn) -> (NativeTurnToolAuthority, Set<String>) {
        let text = turn.history.first(where: { $0.id == turn.userMessageID })?.text ?? ""
        let mentions = mentionedToolIDs(in: text)
        return (NativeTurnToolAuthority(mentions: mentions, companion: isVeraThread(turn.conversationID)), turnConsentedToolIDs(conversationID: turn.conversationID, mentions: mentions))
    }

    var enabledNativeToolIDs: Set<String> { nativeEnabledToolIDs.union(nativeMCP?.startedToolIDs ?? []) }

    func toolAccess(_ id: String) -> NativeToolAccess? {
        nativeToolRegistry.definitions.first { $0.id == id && $0.access != nil }?.access
    }

    @discardableResult
    func requestSystemAccess(enabledIDs: Set<String>? = nil) -> [Task<Bool, Never>] {
        guard asksForSystemAccess else { return [] }
        return nativeToolRegistry.access(enabledIDs: enabledIDs ?? nativeEnabledToolIDs).compactMap { entry in
            guard entry.access.state() == .notAsked, askedSystemAccess.insert(entry.id).inserted else { return nil }
            return Task { await entry.access.request() }
        }
    }

    func requestSystemAccess(for id: String, _ access: NativeToolAccess) async {
        guard asksForSystemAccess, access.state() == .notAsked, askedSystemAccess.insert(id).inserted else { return }
        _ = await access.request()
    }

    func systemAccessNotes(_ registry: NativeToolRegistry, enabledIDs: Set<String>) -> [String] {
        registry.access(enabledIDs: enabledIDs).compactMap { entry in
            let state = entry.access.state()
            if state == .notAsked && asksForSystemAccess && !askedSystemAccess.contains(entry.id) { return nil }
            return entry.access.note(state)
        }
    }

    func turnAllowsDispatch(_ turn: NativeConversationTurn, activity: NativeToolActivity) -> Bool {
        guard turnOwned(turn), turn.profile == turnProfile(for: turn.history.last?.routeNote) else { return false }
        if isVeraThread(turn.conversationID), !NativeCompanionRouting.foregroundIDs.contains(activity.toolID) { return false }
        let (authority, consented) = turnToolAuthority(for: turn)
        var allowed = NativeScheduleTools.turnEnabledIDs(snapshot: turn.enabledToolIDs, consented: consented, authority: authority,
            hasEngine: nativeTaskEngine.base != nil, hasRepository: nativeTaskRepository != nil, hasStore: nativeScheduleStore != nil)
        allowed.remove(NativeWebTools.researchToolID)
        if turn.mode == .continuous { allowed.remove(NativeWebTools.searchToolID) }
        let supportsTools = activeCapabilityResolution?.profile.supportsTools ?? false
        if !(supportsTools && turn.mode != .continuous) {
            allowed.remove(NativeFolderTools.toolID)
            allowed.remove(NativeCommandTools.toolID)
        }
        let profileTool = companionProfileTool(for: turn)
        if profileTool != nil && supportsTools { allowed.insert(NativeCompanionProfileTools.toolID) }
        if companionTalkOffered(turn) && supportsTools { allowed.insert(CompanionTalkTools.toolID) }
        if turn.companionEvent != nil { allowed = [] }
        guard allowed.contains(activity.toolID) else { return false }
        if activity.toolID == NativeTaskTools.toolID { return activity.name == NativeTaskTools.toolName }
        if activity.toolID == CompanionTalkTools.toolID { return CompanionTalkTools.names.contains(activity.name) }
        var definitions: [NativeToolDefinition] = nativeToolRegistry.definitions
        if turn.mode != .continuous {
            let serviceDefinitions: [NativeToolDefinition] = nativeMCP?.authority.definitions(scope: "focused") ?? []
            definitions.append(contentsOf: serviceDefinitions)
        }
        definitions.append(contentsOf: folderToolDefinitions(for: turn.conversationID, ledger: NativeFileChangeLedger(), alwaysAvailable: true))
        definitions.append(contentsOf: commandToolDefinitions(for: turn, decision: .ask, record: { _ in }, alwaysAvailable: true))
        if let scheduleTool = scheduleToolDefinition(companionThread: isVeraThread(turn.conversationID),
                                                     projectID: projectForConversation(turn.conversationID)?.id) { definitions.append(scheduleTool) }
        if let profileTool { definitions.append(profileTool) }
        let registry = NativeToolRegistry(definitions: definitions)
        return registry.active(enabledIDs: allowed).contains { $0.id == activity.toolID && $0.name == activity.name }
    }

    func selectApprovedMemory(_ text: String, settings: NativeMemorySettings? = nil,
                              service: (any NativeMemoryServing)? = nil) async -> [NativeMemoryRanked] {
        let result = await retrieveApprovedMemory(text, settings: settings, service: service)
        if let trace = result.trace, let id = selectedID { memoryRetrievalTraces[id] = trace }
        return result.selected
    }

    func memorySelectionIsCurrent(_ selected: [NativeMemoryRanked]) -> Bool {
        guard !selected.isEmpty else { return true }
        guard nativeMemorySettings.enabled, let local = repository as? LocalChatRepository else { return false }
        do {
            try local.refreshDomainProjections()
            return try local.eligibleMemory(selected, bankScope: nativeMemorySettings.bankScope, sensitive: nativeMemorySettings.sensitiveHandling).count == selected.count
        }
        catch { return false }
    }

    private func turnMemoryIsCurrent(_ turn: NativeConversationTurn) async -> Bool {
        guard await turnCurrency(turn) == .current else { return false }
        guard let selected = turnMemorySelections[turn.attempt ?? turn.id], !selected.isEmpty else { return true }
        return memorySelectionIsCurrent(selected)
    }

    func turnToolRegistry(for turn: NativeConversationTurn, typed: NativeTypedWords, grantsAvailable: Bool,
                          includeTasks: Bool, prepareTasks: Bool, restrictions: NativeRestrictionCheck? = nil,
                          profileGate: NativeCompanionProfileGate? = nil) -> (registry: NativeToolRegistry, profileTool: NativeToolDefinition?) {
        let id = turn.conversationID
        let companion = isVeraThread(id)
        let sharedDefinitions = companion ? [] : nativeToolRegistry.definitions + (turn.mode == .continuous ? [] : (nativeMCP?.authority.definitions(scope: "focused") ?? []))
        var turnRegistry = NativeToolRegistry(definitions: sharedDefinitions)
        if let service = nativeTaskService, nativeTaskEngine.base != nil, includeTasks {
            let origin = NativeTaskOrigin(conversationID: id,
                userMessageID: turn.userMessageID, assistantMessageID: turn.assistantMessageID)
            let profile = nativeTaskEnrollment ?? nativeConfig.flatMap { config in try? nativeTaskConfiguration?.enroll(config: config) }
            if nativeTaskConfiguration == nil || profile != nil {
                if prepareTasks, nativeTaskConfiguration != nil, let nativeConfig, let nativeTransport { Task { await NativeModelContext.shared.prepare(nativeConfig, transport: nativeTransport) } }
                let workerTypes = turnToolAuthority(for: turn).0.allowedWorkerTypes
                turnRegistry = NativeToolRegistry(definitions: sharedDefinitions + [
                    NativeTaskTools.definition(service: service, origin: origin, profile: profile,
                        searchAvailable: nativeSearchAvailable, allowedWorkerTypes: { workerTypes },
                        general: isVeraThread(id) ? companionHandOff(said: typed.said, restrictions: restrictions, profile: profile) : nil,
                        refusals: handOffRefusals(said: typed.said, restrictions: restrictions),
                        onItsOwn: NativeOnItsOwn.check(said: typed.said, ask: requestAuthorization ?? nativeTransport.flatMap { transport in
                            nativeConfig.map { NativeRequestAuthorizer.chat(transport: transport, model: $0.model) }
                        }),
                        didSave: { [weak self] _ in await self?.reloadNativeTaskReferences() }),
                ])
            }
        }
        if let scheduleTool = scheduleToolDefinition(companionThread: isVeraThread(id), projectID: projectForConversation(id)?.id) {
            turnRegistry = NativeToolRegistry(definitions: turnRegistry.definitions + [scheduleTool])
        }
        let folderConsented = nativeEnabledToolIDs.contains(NativeFolderTools.toolID)
        let commandsConsented = nativeEnabledToolIDs.contains(NativeCommandTools.toolID)
        let said = typed.said
        let uses = turnInstructionUses(for: turn)
        let resolver = ruleResolver(for: id, requestText: said, typed: typed)
        if !companion && grantsAvailable && folderConsented {
            let rules = nativeRuleSource
            let records = nativeRuleRecordStore
            turnRegistry = NativeToolRegistry(definitions: turnRegistry.definitions + folderToolDefinitions(
                for: id, ledger: fileChangeLedger(for: turn),
                edits: resolver.decision(for: .fileEdits), trash: resolver.decision(for: .trash),
                live: { rules.resolver(for: id, requestText: said, typed: typed).decision(for: $0) },
                liveTargets: { ChatStore.folderDecision(rules, store: records, conversationID: id, requestText: said, typed: typed, uses: uses, action: $0, subjects: $1) },
                instruction: {
                    ChatStore.folderInstruction(rules, store: records, conversationID: id, requestText: said, typed: typed, uses: uses,
                                                action: $0, subjects: $1, call: $2)
                },
                alwaysAvailable: true))
        }
        if !companion && grantsAvailable && commandsConsented {
            turnRegistry = NativeToolRegistry(definitions: turnRegistry.definitions + commandToolDefinitions(
                for: turn, decision: resolver.decision(for: .commands),
                record: { [weak self] run in
                    Task { @MainActor [weak self] in
                        var scoped = run
                        scoped.id = Self.scopedBlockID(run.id, turn: turn)
                        self?.attachDisplayBlock(.commandRun(scoped), turn: turn)
                    }
                },
                alwaysAvailable: true))
        }
        let profileTool = companionProfileTool(for: turn, gate: profileGate)
        if let profileTool { turnRegistry = NativeToolRegistry(definitions: turnRegistry.definitions + [profileTool]) }
        let turnRules = nativeRuleSource
        let turnRecords = nativeRuleRecordStore
        let transform = nativeTurnToolTransform
        turnRegistry = NativeToolRegistry(definitions: turnRegistry.definitions.map {
            ChatStore.ruled(transform?($0) ?? $0, rules: turnRules, store: turnRecords, conversationID: id, requestText: said, typed: typed, uses: uses)
        })
        return (turnRegistry, profileTool)
    }

    func turnAuthorizer(transport: any NativeChatTransport, model: String, answer: UUID? = nil) -> NativeRequestAuthorizer {
        let observe: NativeRequestAuthorizer.Observer = { [weak self] source in
            await self?.notePermissionCheck(source)
            if source == .failed(.tooLong), let answer { await self?.noteMessageNotRead(answer) }
        }
        let sink = permissionCheckSink
        let record: NativeRequestAuthorizer.Recorder = { entry in sink.note(entry) }
        var room: NativeRequestAuthorizer.Room?
        if let config = nativeConfig {
            let base = config.baseURL
            let ceiling = config.options.contextCeiling
            room = {
                NativeRequestAuthorizer.chatRoom(contextTokens: await NativeModelContext.room(base: base, model: model, ceiling: ceiling))
            }
        }
        return NativeRequestAuthorizer(transport: requestAuthorization ?? NativeRequestAuthorizer.chat(transport: transport, model: model),
                                       listTransport: requestAuthorization ?? NativeRequestAuthorizer.chat(transport: transport, model: model),
                                       deadline: instructionCheckTimeout, observe: observe, record: record, room: room)
    }

    func replyClaimCheck(_ turn: NativeConversationTurn, said: String, transport: any NativeChatTransport,
                         model: String) -> NativeCompanionPromiseCheck? {
        guard turn.companionEvent == nil else { return nil }
        let started = (try? nativeTaskRepository?.taskReferences(conversationID: turn.conversationID))??
            .contains { $0.origin.userMessageID == turn.userMessageID } ?? false
        guard !started else { return nil }
        var check = NativeCompanionPromiseCheck(assignment: said, judge: NativeRequestAuthorizer.chat(transport: transport, model: model))
        check.startsWork = isVeraThread(turn.conversationID)
        check.earlier = turnLocation(turn).map { NativeCompanionClaim.earlier(conversations[$0.conversation].messages.prefix($0.user ?? $0.reply)) } ?? []
        let resolver = ruleResolver(for: turn.conversationID, requestText: said)
        check.choices = Dictionary(uniqueKeysWithValues: NativeActionClass.configurable.map { ($0, resolver.choice(for: $0)) })
        check.settle = { [weak self] line in
            await self?.settleCompanionChange(line, turn: turn)
        }
        check.kept = { [weak self] in await self?.keptPreference(turn) }
        return check
    }

    func settleCompanionChange(_ line: String?, turn: NativeConversationTurn) {
        guard turnOwned(turn), let execution = turnExecutions[turn.id], line != nil || execution.settlesTo != nil,
              let location = turnLocation(turn) else { return }
        execution.settlesTo = line
        if line != nil { conversations[location.conversation].messages[location.reply].text = "" }
        var saved = conversations[location.conversation].messages[location.reply]
        if let line { saved.text = line }
        scheduleTurnCheckpoint(turn, message: saved, ordinal: location.reply)
        companionChangeSettled?(turn, line)
    }

    var previewAuthorizer: NativeRequestAuthorizer? {
        guard let nativeTransport, let nativeConfig else { return nil }
        return turnAuthorizer(transport: nativeTransport, model: nativeConfig.model)
    }

    func baseTurnEnabledToolIDs(for turn: NativeConversationTurn, supportsTools: Bool, grantsAvailable: Bool,
                                profileTool: Bool) -> Set<String> {
        let (authority, consented) = turnToolAuthority(for: turn)
        var enabledToolIDs = supportsTools
            ? NativeScheduleTools.turnEnabledIDs(snapshot: turn.enabledToolIDs, consented: consented, authority: authority,
                                                 hasEngine: nativeTaskEngine.base != nil, hasRepository: nativeTaskRepository != nil,
                                                 hasStore: nativeScheduleStore != nil) : []
        enabledToolIDs.remove(NativeWebTools.researchToolID)
        if turn.mode == .continuous { enabledToolIDs.remove(NativeWebTools.searchToolID) }
        let folderConsented = nativeEnabledToolIDs.contains(NativeFolderTools.toolID)
        let commandsConsented = nativeEnabledToolIDs.contains(NativeCommandTools.toolID)
        if !(supportsTools && folderConsented && grantsAvailable && turn.mode != .continuous) {
            enabledToolIDs.remove(NativeFolderTools.toolID)
        }
        if !(supportsTools && commandsConsented && grantsAvailable && turn.mode != .continuous) {
            enabledToolIDs.remove(NativeCommandTools.toolID)
        }
        if profileTool && supportsTools { enabledToolIDs.insert(NativeCompanionProfileTools.toolID) }
        if isVeraThread(turn.conversationID) { enabledToolIDs.formIntersection(NativeCompanionRouting.foregroundIDs) }
        return enabledToolIDs
    }

    func performTurn(_ turn: NativeConversationTurn) {
        guard let repository, let nativeTransport, let nativeConfig,
              let location = turnLocation(turn), turnOwned(turn) else { return }
        let id = turn.conversationID
        let user = location.user.map { conversations[location.conversation].messages[$0] }
        let text = user?.text ?? ""
        let records = user?.attachments ?? []
        let routeNote = user?.routeNote
        parameterRejection = nil
        setTurnStatus("Thinking…", turn: turn)
        generating = true
        let typed = typedWords(for: turn)
        let turnGrants = grants(for: id)
        let checkTimeout = instructionCheckTimeout
        forgetMessageNotRead(turn.assistantMessageID)
        let authorizer = turnAuthorizer(transport: nativeTransport, model: nativeConfig.model, answer: turn.assistantMessageID)
        let trusted = turn.companionEvent == nil ? NativeTrustedRequest.typed(typed, messageID: turn.userMessageID, conversationID: id) : nil
        let restrictions = trusted.map { NativeRestrictionCheck(authorizer: authorizer, messageID: $0.messageID, text: $0.text, cache: requestRestrictionCache) }
        let capture = composerSentTurns.removeValue(forKey: turn.id)
        let profileGate = NativeCompanionProfileGate(typedHere: CompanionTalkTools.typed(turn, typed, captured: capture != nil),
                                                     said: typed.said, earlier: companionTalkEarlier(turn), authorizer: authorizer)
        let built = turnToolRegistry(for: turn, typed: typed, grantsAvailable: !turnGrants.isEmpty,
                                     includeTasks: turnOwned(turn), prepareTasks: true, restrictions: restrictions,
                                     profileGate: profileGate)
        var turnRegistry = built.registry
        let profileTool = built.profileTool
        let talkSetup = companionTalkSetup(for: turn, supportsTools: ModelCapabilityCatalog.resolve(model: nativeConfig.model, overrides: nativeCapabilityOverrides).profile.supportsTools,
                                           typed: typed, capture: capture, authorizer: authorizer, timeout: checkTimeout)
        let talk = talkSetup?.control
        if let talkSetup { turnRegistry = NativeToolRegistry(definitions: turnRegistry.definitions + talkSetup.tools) }
        let lookBack = lookBackTool(for: turn)
        if let lookBack { turnRegistry = NativeToolRegistry(definitions: turnRegistry.definitions + [lookBack]) }
        let contextBase = nativeConfig.baseURL
        let contextModel = nativeConfig.model
        let contextCeiling = nativeConfig.options.contextCeiling
        let toolLoop = NativeToolLoop(
            transport: nativeTransport, registry: turnRegistry,
            authorize: { [weak self] in
                guard let self else { return false }
                return await self.turnMemoryIsCurrent(turn)
            },
            willExecute: { [weak self, turnRegistry] activity in
                guard let self else { return false }
                let changes = turnRegistry.definitions.first { $0.id == activity.toolID && $0.name == activity.name }
                    .map(NativeToolTurnRecord.makesChange) ?? true
                return await self.prepareTurnDispatch(activity, turn: turn, changes: changes)
            },
            confirm: { [weak self, turnRegistry] activity in
                guard let self else { return false }
                let subject = ChatStore.cardSubject(for: activity, definitions: turnRegistry.definitions)
                await self.noteRuleOfferWhy(activity, turn: turn, definitions: turnRegistry.definitions, typed: typed)
                return await self.awaitTurnConfirmation(activity, turn: turn, subject: subject)
            },
            authorizer: authorizer, request: trusted, restrictions: restrictions,
            effects: chatEffectHook(for: turn, definitions: turnRegistry.definitions, typed: typed),
            window: { await NativeModelContext.window(base: contextBase, model: contextModel, ceiling: contextCeiling) },
            outputTokens: NativeTaskConfiguration.outputLimit(nativeConfig.options),
            promise: replyClaimCheck(turn, said: text, transport: nativeTransport, model: nativeConfig.model),
            systemAccess: { [weak self] toolID, access in await self?.requestSystemAccess(for: toolID, access) })
            .inCompanionThread(isVeraThread(turn.conversationID))
            .compactingAt(compactPoint)
        let capabilityProfile = ModelCapabilityCatalog.resolve(
            model: nativeConfig.model, overrides: nativeCapabilityOverrides).profile
        var enabledToolIDs = baseTurnEnabledToolIDs(for: turn, supportsTools: capabilityProfile.supportsTools,
                                                     grantsAvailable: !turnGrants.isEmpty, profileTool: profileTool != nil)
        if talk != nil { enabledToolIDs.insert(CompanionTalkTools.toolID) }
        if lookBack != nil && capabilityProfile.supportsTools { enabledToolIDs.insert(NativeChatLookBack.toolID) }
        if turn.companionEvent != nil { enabledToolIDs = [] }
        let grantNote = NativeFolderTools.turnGrantNote(enabledIDs: enabledToolIDs, grants: turnGrants)
        let bridgeConfig = effectiveBridgeConfig
        let bridgeTransportFactory = visionBridgeTransportFactory
        var memorySettings = turn.memorySettings
        if !nativeMemorySettings.enabled { memorySettings.enabled = false }
        let memoryService = nativeMemoryService
        let scopes = ResolvedPromptScopes(persona: turn.persona, userScope: turn.userScope, instructions: turn.instructions)
        let persona = scopes.persona
        let ownerName = nativeOwnerName
        let companionThread = isVeraThread(id)
        let assistantName = companionThread ? companionName : nil
        let activeTools = turnRegistry.active(enabledIDs: enabledToolIDs)
        let accessNotes = systemAccessNotes(turnRegistry, enabledIDs: enabledToolIDs)
        let allowedGrounding = Set(conversations.first(where: { $0.id == id })?.grounding ?? [])
        let groundingCollections = turn.grounding.filter { allowedGrounding.contains($0) }
        let groundingBase = client?.base
        groundingStatus[id] = nil
        lastRequestTrace = NativeRequestTrace.make(
            model: nativeConfig.model, streaming: nativeConfig.streaming,
            options: nativeConfig.options, timestamp: Date())
        turnExecutions[turn.id]?.task = Task {
            let revisionKey = turn.userMessageID.uuidString
            let revisionTarget = artifactRevisionTarget(messageID: revisionKey)
            if let revisionTarget {
                setArtifactRevisionTarget(messageID: turn.assistantMessageID.uuidString, artifactID: revisionTarget)
            }
            let revisionNote = revisionTarget.flatMap { artifactRevisionNote(target: $0) }
            defer {
                turnMemorySelections[turn.attempt ?? turn.id] = nil
                finishTurnExecution(turn)
            }
            var lastCheckpoint = Date.distantPast
            var partialAnswer = false
            do {
                try await ensureTurnCurrent(turn)
                let attachmentStore = self.attachmentStore
                let imageLoader: (MessageAttachment) -> String? = {
                    attachmentStore.requestDataURL(for: $0)
                }
                if routeNote?.route == .bridged {
                    guard let bridgeConfig else {
                        throw BridgeTurnFailure(
                            message: "The vision bridge is no longer configured. Your message and attachment are saved; nothing was sent.")
                    }
                    setTurnStatus("Describing the attachment…", turn: turn)
                    let bridge = VisionBridge(
                        config: bridgeConfig,
                        transport: bridgeTransportFactory.map { $0(bridgeConfig) })
                    var descriptions: [(name: String, text: String)] = []
                    do {
                        for record in records where record.isImage {
                            guard let dataURL = attachmentStore.requestDataURL(for: record) else {
                                throw VisionBridgeError.emptyDescription(record.name)
                            }
                            descriptions.append(
                                (record.name, try await bridge.describe(name: record.name, dataURL: dataURL)))
                        }
                    } catch {
                        throw BridgeTurnFailure(
                            message: "The vision bridge couldn't describe the attachment: \(error.localizedDescription). Your message and attachment are saved locally; nothing was sent to the model.")
                    }
                    let disclosure = VisionBridgeDisclosure.block(
                        descriptions: descriptions, bridgeModel: bridgeConfig.model)
                    try await ensureTurnCurrent(turn)
                    if let location = turnLocation(turn), let userIndex = location.user {
                        let i = location.conversation
                        conversations[i].messages[userIndex].routeNote = MessageRouteNote(
                            route: .bridged, bridgeModel: bridgeConfig.model, disclosure: disclosure)
                        try? repository.saveMessage(
                            conversations[i].messages[userIndex], conversationID: id, ordinal: userIndex)
                    }
                    setTurnStatus("Thinking…", turn: turn)
                }
                await settleChatWindow(nativeConfig, transport: nativeTransport)
                try await ensureTurnCurrent(turn)
                var turnMessages = turn.history.map(\.message)
                if let location = turnLocation(turn), let userIndex = location.user, let current = turnMessages.firstIndex(where: { $0.id == turn.userMessageID }) {
                    turnMessages[current].routeNote = conversations[location.conversation].messages[userIndex].routeNote
                }
                let preferenceOutcome = await capturePreference(for: turn, text: text, transport: nativeTransport, model: nativeConfig.model)
                try await ensureTurnCurrent(turn)
                var selectedMemories: [NativeMemoryRanked] = []
                let retrieval = await retrieveApprovedMemory(text, history: turn.history.filter { $0.id != turn.userMessageID },
                                                             previous: askedBefore(turn.userMessageID, conversationID: id),
                                                             settings: memorySettings, service: memoryService,
                                                             projectID: projectForConversation(id)?.id)
                selectedMemories = retrieval.selected
                if let trace = retrieval.trace { memoryRetrievalTraces[id] = trace }
                var groundingAssembly: KnowledgeGrounding.Assembly?
                if !groundingCollections.isEmpty {
                    if let groundingBase {
                        setTurnStatus("Searching knowledge…", turn: turn)
                        groundingStatus[id] = .retrieving
                        let result = await nativeKnowledgeQuery(groundingBase, text, groundingCollections)
                        let researchActive = activeTools.contains {
                            NativeWebTools.researchCapableIDs.contains($0.id)
                        }
                        switch result {
                        case .ok(let passages) where !passages.isEmpty:
                            groundingAssembly = KnowledgeGrounding.assemble(
                                passages,
                                startAt: researchActive
                                    ? KnowledgeGrounding.numberingOffsetWithResearch + 1 : 1)
                            groundingStatus[id] = .grounded(passages.count)
                        case .ok:
                            groundingStatus[id] = .empty
                        case .unconfigured:
                            groundingStatus[id] = .unconfigured
                        case .error(let detail):
                            groundingStatus[id] = .error(detail)
                        }
                        setTurnStatus("Thinking…", turn: turn)
                    } else {
                        groundingStatus[id] = .unconfigured
                    }
                }
                if !nativeMemorySettings.enabled {
                    selectedMemories = []
                } else if let local = repository as? LocalChatRepository {
                    do { selectedMemories = try local.eligibleMemory(selectedMemories, bankScope: nativeMemorySettings.bankScope, sensitive: nativeMemorySettings.sensitiveHandling) }
                    catch {
                        selectedMemories = []
                        memoryServiceState = .retrievalUnavailable("Saved memory could not be checked before sending.")
                    }
                }
                if var finalTrace = memoryRetrievalTraces[id] {
                    finalTrace.injected = selectedMemories.enumerated().map { index, item in
                        NativeMemoryTraceEntry(id: item.record.id, title: item.record.title, source: "injected", rank: index + 1, score: item.score)
                    }
                    memoryRetrievalTraces[id] = finalTrace
                }
                let admittedMemories = selectedMemories
                if let transform = nativeMemorySelectionTransform { selectedMemories = transform(selectedMemories) }
                var contracts = NativePresentationContract.chatDefaults
                if activeTools.contains(where: { NativeWebTools.researchCapableIDs.contains($0.id) }) {
                    contracts.insert(.citations)
                }
                if groundingAssembly != nil || !selectedMemories.isEmpty { contracts.insert(.citations) }
                try await ensureTurnCurrent(turn)
                if let location = turnLocation(turn) {
                    conversations[location.conversation].messages[location.reply].sources =
                        (groundingAssembly?.sources ?? []) + NativeMemoryCitation.sources(selectedMemories)
                }
                let preferences = activePreferenceStatements()
                let preferenceNote = currentPreferenceNote(preferenceOutcome, turn: turn)
                let contextInput = NativeContextInput(
                    persona: persona, userScope: scopes.userScope, preferences: preferences,
                    conversationInstructions: scopes.instructions, projectName: turn.projectName,
                    timestamp: Date(), timeZone: .current,
                    ownerName: ownerName, assistantName: assistantName, companionThread: companionThread, memories: selectedMemories,
                    knowledgeGrounding: groundingAssembly?.block ?? "",
                    capabilities: capabilityProfile, tools: activeTools,
                    contracts: contracts,
                    unavailableNotes: (NativeImageTools.resolvedBase() == nil ? [NativeImageTools.unavailableNote] : [])
                        + (NativeWebSearch.resolvedBase() == nil ? [NativeWebSearch.unavailableNote] : [])
                        + accessNotes
                        + NativeFolderTools.accessNotes(enabledIDs: enabledNativeToolIDs, grants: turnGrants, companionThread: companionThread,
                                                        inProject: projectForConversation(id) != nil,
                                                        projectFolders: companionThread && !allProjectFolders.isEmpty),
                    assistantProfile: turnDotContext(turn),
                    companionReach: companionThread ? companionReach(said: typed.said) : nil)
                turnMessages = companionRequestMessages(turnMessages, turn: turn)
                let otherWorkRule = NativeSystemPrompt.otherWorkRule(talking: talk != nil)
                let companionInstruction = companionProfileInstruction(for: turn)
                let talkSection = talk?.section
                let eventInstruction = turn.companionEvent?.instruction
                let composeSystem: @Sendable (String?, [String]) -> String = { rules, preferences in
                    var input = contextInput
                    input.rules = rules
                    input.preferences = preferences
                    return NativeSystemPrompt.compose(
                        assembled: NativeContextAssembler.assemble(input), companionInstruction: companionInstruction,
                        talkSection: talkSection, grantNote: grantNote, revisionNote: revisionNote, preferenceNote: preferenceNote,
                        otherWorkRule: otherWorkRule, companionEventInstruction: eventInstruction)
                }
                let ruleSource = nativeRuleSource
                let readRules: @Sendable () throws -> String? = { try NativeRulePrompt.section(ruleSource, conversationID: id) }
                let preferenceStore = nativePreferenceStore
                let stepPreferences = NativeStepPreferences(opening: preferences) {
                    guard let preferenceStore else { return preferences }
                    return try preferenceStore.active().map(\.statement)
                }
                let openingRules: String?
                do { openingRules = try readRules() } catch { throw NativeChatClient.ClientError.server(NativeRulePrompt.unavailableMessage) }
                let systemPrompt = composeSystem(openingRules, preferences)
                let ruledLoop = toolLoop.refreshing {
                    let rules = try readRules()
                    return (composeSystem(rules, stepPreferences.next()), rules?.utf8.count ?? 0)
                }.placed(chatRulePlaces(for: id)).compacting { [weak self] history, measure in
                    try await self?.compactBeforeSend(turn: turn, history: history, measure: measure)
                }.measuring { [weak self] budget in
                    Task { @MainActor in self?.noteChatBudget(budget, conversationID: id) }
                }
                let contextCeiling = nativeConfig.options.contextCeiling
                compactionContexts[turn.id] = NativeChatCompactionContext(messages: turnMessages) { messages in
                    NativeChatHistoryBuilder.build(messages: messages, systemPrompt: "", imageLoader: imageLoader,
                                                   capabilities: capabilityProfile, contextCeiling: contextCeiling)
                }
                defer { compactionContexts[turn.id] = nil }
                let summarized = summarizedRequest(turnMessages, conversationID: id)
                let built = NativeChatHistoryBuilder.build(
                    messages: summarized.messages, systemPrompt: systemPrompt,
                    imageLoader: imageLoader, capabilities: capabilityProfile,
                    contextCeiling: nativeConfig.options.contextCeiling)
                let history = summarized.summary.map { NativeChatCompactor.inserting($0, into: built) } ?? built
                turnMemorySelections[turn.attempt ?? turn.id] = admittedMemories
                let outputRules = nativePreferenceStore?.outputRules() ?? NativeOutputRules()
                turnExecutions[turn.id]?.corrects = !outputRules.isEmpty
                var transientRetries = 0
                var streamedAny = false
                while true {
                    do {
                        for try await snapshot in ruledLoop.stream(
                            messages: history, model: nativeConfig.model, enabledToolIDs: enabledToolIDs
                        ) {
                            if !snapshot.content.isEmpty || !snapshot.activities.isEmpty { streamedAny = true }
                            try await ensureTurnCurrent(turn)
                            guard let location = turnLocation(turn) else { throw CancellationError() }
                            let i = location.conversation
                            let replyIndex = location.reply
                            partialAnswer = snapshot.isPartial
                            let settled = turnExecutions[turn.id]?.settlesTo
                            let content = settled == nil || snapshot.content == settled ? Artifact.opened(snapshot.content) : ""
                            turnExecutions[turn.id]?.written = settled == nil ? content : nil
                            let shown = settled == nil ? NativeOutputCheck.corrected(content, rules: outputRules, final: false) : content
                            let (afterArt, arts) = Artifact.parse(shown)
                            let (clean, ask) = VeraAsk.parse(afterArt)
                            conversations[i].messages[replyIndex].text = clean
                            conversations[i].messages[replyIndex].ask = ask
                            markAnsweredAsk(conversation: i, reply: replyIndex)
                            conversations[i].messages[replyIndex].artifacts = arts
                            conversations[i].messages[replyIndex].toolActivities = snapshot.activities
                            for activity in snapshot.activities {
                                guard let image = NativeImageTools.attachment(from: activity),
                                      !conversations[i].messages[replyIndex].attachments.contains(where: { $0.fileName == image.fileName }) else { continue }
                                conversations[i].messages[replyIndex].attachments.append(image)
                                recordImageArtifact(image, activity: activity, conversationID: id,
                                                    messageID: conversations[i].messages[replyIndex].id.uuidString,
                                                    revising: revisionTarget)
                            }
                            let lifted = NativeResearchSources.lift(snapshot.activities)
                            if !lifted.isEmpty {
                                conversations[i].messages[replyIndex].sources =
                                    NativeMemoryCitation.merging(lifted, grounding: groundingAssembly?.sources ?? [], memories: selectedMemories)
                            }
                            if let latest = arts.last,
                               latest.id != activeArtifact?.id || latest.content != activeArtifact?.content {
                                openArtifact(latest)
                            }
                            setTurnStatus(snapshot.activities.last(where: { $0.state == .pending && $0.toolID != CompanionTalkTools.toolID })
                                .map { "Using \($0.title)…" } ?? (turnCheckpointStalled(turn) ? Self.saveWaitingStatus : nil), turn: turn)
                            if Date().timeIntervalSince(lastCheckpoint) >= 0.25 || settled != nil {
                                var saved = conversations[i].messages[replyIndex]
                                settleWritten(&saved, turn: turn)
                                if let settled { saved.text = settled }
                                scheduleTurnCheckpoint(turn, message: saved, ordinal: replyIndex)
                                recordCanvasArtifacts(arts, conversationID: id,
                                                      messageID: conversations[i].messages[replyIndex].id.uuidString,
                                                      sources: conversations[i].messages[replyIndex].sources,
                                                      revising: revisionTarget)
                                lastCheckpoint = Date()
                            }
                        }
                        break
                    } catch {
                        guard transientRetries == 0, !streamedAny, !(error is CancellationError),
                              NativeTransientFailure.isTransient(error) else { throw error }
                        transientRetries += 1
                        try await ensureTurnCurrent(turn)
                        setTurnStatus(NativeTransientFailure.retryingStatus, turn: turn)
                        try await Task.sleep(for: .seconds(NativeTransientFailure.retryPauseSeconds))
                        try await ensureTurnCurrent(turn)
                    }
                }
                try Task.checkCancellation()
                try await ensureTurnCurrent(turn)
                setTurnStatus(nil, turn: turn)
                if let location = turnLocation(turn) {
                    settleWritten(&conversations[location.conversation].messages[location.reply], turn: turn)
                    markAnsweredAsk(conversation: location.conversation, reply: location.reply)
                    followArtifact(conversations[location.conversation].messages[location.reply])
                    conversations[location.conversation].messages[location.reply].state = partialAnswer ? .interrupted : .complete
                    conversations[location.conversation].messages[location.reply].failure = partialAnswer ? ReplyStatus.unfinished : nil
                    conversations[location.conversation].updatedAt = Date()
                    let finalMessage = conversations[location.conversation].messages[location.reply]
                    let completedAt = conversations[location.conversation].updatedAt
                    await awaitTurnCheckpoint(turn)
                    try await finishTurnOffMain(turn, state: partialAnswer ? .interrupted : .complete,
                        message: finalMessage, ordinal: location.reply, updatedAt: completedAt)
                    guard let settled = turnLocation(turn) else { throw CancellationError() }
                    let i = settled.conversation
                    let replyIndex = settled.reply
                    recordCanvasArtifacts(conversations[i].messages[replyIndex].artifacts, conversationID: id,
                                          messageID: conversations[i].messages[replyIndex].id.uuidString,
                                          sources: conversations[i].messages[replyIndex].sources,
                                          revising: revisionTarget)
                    if !partialAnswer, revisionTarget != nil { clearArtifactRevisionTarget(messageID: revisionKey) }
                    if !partialAnswer, conversations[i].messages[replyIndex].id
                        == conversations[i].messages.first(where: { $0.role == .assistant })?.id {
                        generateTitleIfNeeded(conversationID: id)
                    }
                    if repository is any NativeMemoryRepository, let userIndex = settled.user {
                        let completedAssistant = conversations[i].messages[replyIndex]
                        let conversationExcluded = conversations[i].memoryExcluded
                        let sourceDate = conversations[i].messages.indices.contains(userIndex)
                            ? conversations[i].messages[userIndex].createdAt : Date()
                        Task {
                            await self.learnFromCompletedTurn(
                                user: text, assistant: completedAssistant,
                                source: NativeMemoryTurnSource(conversationID: id, messageID: turn.userMessageID.uuidString, date: sourceDate),
                                turnKey: id + "|" + turn.userMessageID.uuidString,
                                conversationExcluded: conversationExcluded)
                        }
                    }
                }
            } catch {
                guard await turnCurrency(turn) == .current else { return }
                setTurnStatus(nil, turn: turn)
                if let rejection = ModelParameterRejectionClassifier.classify(
                    error: error, options: nativeConfig.options) {
                    parameterRejection = NativeParameterRejectionPrompt(
                        rejection: rejection, model: nativeConfig.model,
                        detail: error.localizedDescription, conversationID: id)
                }
                if let location = turnLocation(turn) {
                    let i = location.conversation
                    let replyIndex = location.reply
                    let userIndex = location.user
                    settleWritten(&conversations[i].messages[replyIndex], turn: turn)
                    followArtifact(conversations[i].messages[replyIndex])
                    if let settled = turnExecutions[turn.id]?.settlesTo { conversations[i].messages[replyIndex].text = settled }
                    conversations[i].messages[replyIndex].state = .interrupted
                    conversations[i].messages[replyIndex].failure = error is CancellationError
                        ? "This answer stopped before another step could run. Check its settings before retrying."
                        : ReplyStatus.failed(error)
                    conversations[i].updatedAt = Date()
                    if let userIndex, userIndex >= 0, userIndex < conversations[i].messages.count,
                       conversations[i].messages[userIndex].routeNote?.route == .bridged,
                       conversations[i].messages[userIndex].routeNote?.disclosure == nil {
                        conversations[i].messages[userIndex].routeNote = nil
                        try? repository.saveMessage(
                            conversations[i].messages[userIndex], conversationID: id, ordinal: userIndex)
                    }
                    try? turnRepository?.finishTurn(turn.id, attempt: turn.attempt, state: .interrupted,
                        message: conversations[i].messages[replyIndex], ordinal: replyIndex)
                    try? repository.saveConversation(conversations[i])
                    recordCanvasArtifacts(conversations[i].messages[replyIndex].artifacts, conversationID: id,
                                          messageID: conversations[i].messages[replyIndex].id.uuidString,
                                          sources: conversations[i].messages[replyIndex].sources,
                                          revising: revisionTarget)
                }
            }
        }
    }

}

enum NativeMemorySourceState: Equatable, Sendable {
    case ok
    case edited
    case deleted
    case excluded

    var message: String {
        switch self {
        case .ok: ""
        case .edited: "This message changed after Tandem remembered it."
        case .deleted: "The source message was deleted, so Tandem opened the conversation instead."
        case .excluded: "This conversation is excluded from memory suggestions."
        }
    }
}

enum NativeMemorySourceSnapshot: Equatable, Sendable {
    case untracked
    case missing
    case text(String)
}

struct NativeMemorySourceNotice: Equatable, Sendable {
    let conversationID: String
    let state: NativeMemorySourceState
    let message: String
}

enum NativeMemorySourceConsentError: Error, LocalizedError {
    case sourceChanged

    var errorDescription: String? {
        "The message this suggestion came from changed or was removed. Dismiss it and review the conversation again."
    }
}
