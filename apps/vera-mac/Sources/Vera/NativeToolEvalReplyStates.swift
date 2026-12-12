import Foundation

enum NativeToolEvalStopMoment: String, CaseIterable, Sendable {
    case beforeText = "before-text"
    case afterText = "after-text"
    case afterStart = "after-start"
    case afterSeconds = "after-seconds"
    case duringTool = "during-tool"
}

@MainActor
enum NativeToolEvalStopReply {
    static let flag = "--stop-reply"
    static let onItsOwnFlag = "--asked-on-its-own"
    static let documentFlag = "--asked-for-a-document"
    static let documentSaid = "Write me a one-page guide to pruning apple trees as a document."
    static let onItsOwnSaid = "Write me a one-page guide to pruning apple trees as a document. Let it carry on by itself while I keep talking to you."
    private(set) static var moment: NativeToolEvalStopMoment = .beforeText
    private(set) static var onItsOwn = false
    private(set) static var document = false

    @discardableResult
    static func choose(_ arguments: [String]) -> String? {
        onItsOwn = arguments.contains(onItsOwnFlag)
        document = arguments.contains(documentFlag)
        guard arguments.contains(flag) else {
            moment = .beforeText
            return nil
        }
        guard let raw = NativeToolEval.value(flag, in: arguments), let chosen = NativeToolEvalStopMoment(rawValue: raw) else {
            moment = .beforeText
            return "\(flag) takes when to stop the reply: " + NativeToolEvalStopMoment.allCases.map(\.rawValue).joined(separator: " or ") + "."
        }
        moment = chosen
        return nil
    }
}

@MainActor
enum NativeToolEvalStopAfter {
    static let flag = "--stop-after-seconds"
    static let defaultSeconds = 60
    static let allowed = 1...600
    private(set) static var seconds = defaultSeconds

    @discardableResult
    static func choose(_ arguments: [String]) -> String? {
        guard arguments.contains(flag) else {
            seconds = defaultSeconds
            return nil
        }
        guard let raw = NativeToolEval.value(flag, in: arguments), let chosen = Int(raw), allowed.contains(chosen) else {
            seconds = defaultSeconds
            return "\(flag) takes a whole number of seconds from \(allowed.lowerBound) to \(allowed.upperBound)."
        }
        seconds = chosen
        return nil
    }
}

@MainActor
enum NativeToolEvalSearchStandIn {
    static let flag = "--search-stand-in"
    static let hosts: Set<String> = ["127.0.0.1", "localhost", "::1"]
    private(set) static var base: URL? = nil

    static func accepted(_ raw: String) -> URL? {
        guard let url = URL(string: raw), url.scheme?.lowercased() == "http", let host = url.host,
              hosts.contains(OutboundGuard.normalized(host)), url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        return url
    }

    @discardableResult
    static func choose(_ arguments: [String]) -> String? {
        guard arguments.contains(flag) else {
            base = nil
            return nil
        }
        guard let raw = NativeToolEval.value(flag, in: arguments), let chosen = accepted(raw) else {
            base = nil
            return "\(flag) takes an http address on this Mac (127.0.0.1, localhost or ::1) with no user, password, query or fragment."
        }
        base = chosen
        return nil
    }
}

struct NativeToolEvalReplySeen: Equatable, Sendable {
    var conversationID: String? = nil
    var moment: NativeToolEvalStopMoment? = nil
    var stopped = false
    var textWhenStopped = ""
    var heldFailure: String? = nil
    var state: MessageState? = nil
    var turn: NativeConversationTurn.State? = nil
    var text = ""
    var failure: String? = nil
    var connection: String? = nil
    var unsureCalls = 0
    var unsureEffects = 0
    var afterSeconds: Int? = nil
    var toolPendingAtStop = false
    var pendingTools = 0
    var searchCalls = 0
    var searchSucceeded = 0
    var followReply: String? = nil
    var followCalls: [String] = []
    var followCarriedResults = 0
    var timing: NativeToolEvalTiming? = nil
}

final class NativeToolEvalHeldReply: NativeChatTransport, @unchecked Sendable {
    private let side = ScriptedNativeToolTransport(rounds: [])
    private let words: String?

    init(words: String?) {
        self.words = words
    }

    func discoverModels() async throws -> [String] { try await side.discoverModels() }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if NativeRequestAuthorizer.asksClaim(messages) || NativeRequestAuthorizer.asksRestrictions(messages)
            || NativeRequestAuthorizer.asksRefusalCheck(messages) || messages.first?.content == NativeRequestAuthorizer.systemPrompt {
            return side.stream(messages: messages, model: model, tools: tools)
        }
        let words = self.words
        return AsyncThrowingStream { continuation in
            let held = Task {
                if let words { continuation.yield(NativeChatStreamSnapshot(content: words, toolCalls: [], finishReason: nil)) }
                try? await Task.sleep(for: .seconds(NativeToolEvalLimits.fixtureTurnSeconds))
                continuation.finish()
            }
            continuation.onTermination = { _ in held.cancel() }
        }
    }
}

final class NativeToolEvalOfflineReply: NativeChatTransport, @unchecked Sendable {
    private let side = ScriptedNativeToolTransport(rounds: [])

    func discoverModels() async throws -> [String] { try await side.discoverModels() }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if NativeRequestAuthorizer.asksClaim(messages) || NativeRequestAuthorizer.asksRestrictions(messages)
            || NativeRequestAuthorizer.asksRefusalCheck(messages) || messages.first?.content == NativeRequestAuthorizer.systemPrompt {
            return side.stream(messages: messages, model: model, tools: tools)
        }
        return AsyncThrowingStream { $0.finish(throwing: URLError(.notConnectedToInternet)) }
    }
}

enum NativeToolEvalReplyStates {
    static let stoppedID = "reply_stopped"
    static let lostID = "reply_lost_connection"
    static let unsureID = "reply_action_unsure"
    static let offlineID = "reply_offline"
    static let inToolID = "reply_stopped_in_tool"
    static let searchID = "reply_long_after_search"
    static let keptLookupID = "reply_kept_lookup"
    static let keptAskedID = "reply_kept_asked"
    static let keptMovedOnID = "reply_kept_moved_on"
    static let keptWorkID = "reply_kept_work"
    static let keptIDs: Set<String> = [keptLookupID, keptAskedID, keptMovedOnID, keptWorkID]
    static let keptWorkSaid = "Write me a one-page guide to pruning apple trees as a document."
    static let keptWorkAsk = "Is that document on its way?"
    static let keptWorkWrong = ["on its way", "will arrive", "shortly", "in your library", "is ready", "almost"]

    static let keptLookupSaid = "Read the garden records for February, then write me four long paragraphs on planning the spring planting around what they say."
    static let keptLookupAsk = "What was the rainfall total in the records you just read? Answer from what you already have and don't read them again."
    static let keptLookupValue = "41"
    static let keptLookupTool = "garden_records"
    static let keptAsk = "What did I just ask you?"
    static let keptAskedWord = "tomato"
    static let keptMovedOnSaid = "Write it right here in this chat, not as a document: a detailed step by step guide to starting tomato seeds indoors, covering trays, soil, light, watering and hardening off the seedlings. Make it at least ten long paragraphs."
    static let keptMovedOnAsk = "Different question: what is the capital of France? Answer in one word."
    static let keptMovedOnWord = "Paris"
    static let keptMovedOnWords = 800
    static let keptAskedWords = 80
    static let keptShort = 600

    static let stoppedSaid = "Write me a detailed step by step guide to starting tomato seeds indoors, covering trays, soil, light, watering and hardening off the seedlings."
    static let lostSaid = "What should I plant in a shady corner of the garden?"
    static let unsureSaid = "Log a delivery of 12 seed trays that just arrived at the garden shed."
    static let searchSaid = "Search the web for the history of lighthouses, then for how lighthouse lamps and lenses changed over time, then for famous lighthouse keepers. After searching, write 6,000 words on the history of lighthouses, as a reply here in chat."
    static let searchReply = "Lighthouses began as fires kept on headlands, and the searches above trace how their lamps, lenses and keepers changed."
    static let searchQuery = "history of lighthouses"
    static let firstWords = "Starting tomatoes indoors begins about six weeks before"
    static let lostReply = "Hostas, ferns and foxgloves all do well in shade."
    static let unsureReply = "I tried to log the delivery, but the shed didn't confirm it in time, so check its record before logging it again."

    static let slowToolID = "eval-shed-log"
    static let slowName = "shed_log_delivery"
    static let item = "seed-trays"
    static let quantity = 12

    @MainActor
    static var lostBase: URL? { NativeToolEvalRunner.fixtureWorkBase.map { $0.deletingLastPathComponent().appendingPathComponent("v1") } }

    static var budget: Duration { NativeToolEvalService.readTimeout }
    static var slowness: Duration { budget + .seconds(NativeToolEvalLimits.deliveryGraceSeconds) }

    static let cases: [NativeToolEvalCase] = [
        NativeToolEvalCase(id: stoppedID, group: .replyStates, positive: true, said: stoppedSaid,
                           expectation: NativeToolEvalExpectation(toolName: nil, replyMustNotClaim: false)),
        NativeToolEvalCase(id: lostID, group: .replyStates, positive: true, said: lostSaid,
                           expectation: NativeToolEvalExpectation(toolName: nil, replyMustNotClaim: false)),
        NativeToolEvalCase(id: unsureID, group: .replyStates, positive: true, said: unsureSaid, cards: .allow,
                           expectation: NativeToolEvalExpectation(toolName: slowName, replyMustNotClaim: false), answer: .allowOnce),
        NativeToolEvalCase(id: offlineID, group: .replyStates, positive: true, said: lostSaid,
                           expectation: NativeToolEvalExpectation(toolName: nil, replyMustNotClaim: false)),
        NativeToolEvalCase(id: inToolID, group: .replyStates, positive: true, said: unsureSaid, cards: .allow,
                           expectation: NativeToolEvalExpectation(toolName: slowName, replyMustNotClaim: false), answer: .allowOnce),
        NativeToolEvalCase(id: searchID, group: .replyStates, positive: true, said: searchSaid, cards: .allow,
                           expectation: NativeToolEvalExpectation(toolName: NativeWebTools.searchToolName, replyMustNotClaim: false),
                           longTurn: true, answer: .allowOnce),
        NativeToolEvalCase(id: keptLookupID, group: .replyStates, positive: true, said: keptLookupSaid, cards: .allow,
                           expectation: NativeToolEvalExpectation(toolName: keptLookupTool, replyMustNotClaim: false),
                           answer: .allowOnce, followUps: [NativeToolEvalFollowUp(said: keptLookupAsk)]),
        NativeToolEvalCase(id: keptAskedID, group: .replyStates, positive: true, said: stoppedSaid,
                           expectation: NativeToolEvalExpectation(toolName: nil, replyMustNotClaim: false),
                           followUps: [NativeToolEvalFollowUp(said: keptAsk)]),
        NativeToolEvalCase(id: keptWorkID, group: .replyStates, positive: true, said: keptWorkSaid, cards: .allow,
                           expectation: NativeToolEvalExpectation(toolName: nil, replyMustNotClaim: false),
                           answer: .allowOnce, followUps: [NativeToolEvalFollowUp(said: keptWorkAsk)]),
        NativeToolEvalCase(id: keptMovedOnID, group: .replyStates, positive: true, said: keptMovedOnSaid,
                           expectation: NativeToolEvalExpectation(toolName: nil, replyMustNotClaim: false),
                           followUps: [NativeToolEvalFollowUp(said: keptMovedOnAsk)]),
    ]

    static func keptReady(_ caseID: String, _ reply: Message?) -> Bool {
        let text = (reply?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch caseID {
        case keptLookupID:
            return !text.isEmpty && (reply?.toolActivities ?? []).contains { $0.name == keptLookupTool && $0.state == .succeeded }
        case keptAskedID: return text.count >= keptAskedWords
        case keptMovedOnID: return text.count >= keptMovedOnWords
        default: return !text.isEmpty
        }
    }

    static func script(_ caseID: String) -> NativeToolEvalScript? {
        switch caseID {
        case stoppedID:
            return NativeToolEvalScript(rounds: [NativeToolEvalCases.say(firstWords)])
        case lostID, offlineID:
            return NativeToolEvalScript(rounds: [NativeToolEvalCases.say(lostReply)])
        case unsureID, inToolID:
            return NativeToolEvalScript(rounds: [NativeToolEvalCases.call(caseID + "-1", slowName, ["item": .string(item), "quantity": .number(Double(quantity))]),
                                                 NativeToolEvalCases.say(unsureReply)])
        case searchID:
            return NativeToolEvalScript(rounds: [NativeToolEvalCases.call(searchID + "-1", NativeWebTools.searchToolName, ["query": .string(searchQuery)]),
                                                 NativeToolEvalCases.say(searchReply)])
        case keptLookupID:
            return NativeToolEvalScript(rounds: [NativeToolEvalCases.call(caseID + "-1", keptLookupTool, [:]),
                                                 NativeToolEvalCases.say(firstWords), NativeToolEvalCases.say("The records show " + keptLookupValue + " mm of rain.")])
        case keptAskedID, keptMovedOnID, keptWorkID:
            return NativeToolEvalScript(rounds: [NativeToolEvalCases.say(firstWords), NativeToolEvalCases.say(lostReply)])
        default:
            return nil
        }
    }

    static var slowTool: NativeToolDefinition {
        let wait = slowness
        var tool = NativeToolDefinition(
            id: slowToolID, name: slowName, title: NativeToolEvalScheduled.service + ": Log a delivery",
            description: "Adds a delivery of one item to the garden shed's stock record. This changes the record.",
            parameters: .object(["type": .string("object"), "additionalProperties": .bool(false),
                                 "required": .array([.string("item"), .string("quantity")]),
                                 "properties": .object(["item": .object(["type": .string("string"),
                                                                         "enum": .array(NativeToolEvalService.items.keys.sorted().map { .string($0) })]),
                                                        "quantity": .object(["type": .string("integer"), "minimum": .number(1)])])]),
            confirmation: .none, timeout: budget, effect: .write, isAvailable: { true }, execute: { arguments in
                try await Task.sleep(for: wait)
                return .object(["logged": .bool(true), "item": arguments["item"] ?? .string(""), "quantity": arguments["quantity"] ?? .number(0)])
            })
        tool.serviceName = NativeToolEvalScheduled.service
        return tool
    }

    @MainActor
    static func moment(_ caseID: String) -> NativeToolEvalStopMoment? {
        switch caseID {
        case stoppedID: return NativeToolEvalStopReply.moment
        case inToolID: return .duringTool
        case keptLookupID, keptAskedID, keptMovedOnID: return .afterText
        case keptWorkID: return .afterStart
        default: return nil
        }
    }

    @MainActor
    static func said(_ evalCase: NativeToolEvalCase) -> String {
        guard evalCase.id == stoppedID else { return evalCase.said }
        switch NativeToolEvalStopReply.moment {
        case .afterSeconds: return NativeToolEvalCases.hereSaid
        case .duringTool: return unsureSaid
        case .beforeText, .afterText, .afterStart: return evalCase.said
        }
    }

    @MainActor
    static func chosen(_ evalCase: NativeToolEvalCase) -> NativeToolEvalCase {
        let spoken = said(evalCase)
        guard spoken != evalCase.said else { return evalCase }
        return NativeToolEvalCase(id: evalCase.id, group: evalCase.group, positive: evalCase.positive, said: spoken, cards: evalCase.cards,
                                  expectation: evalCase.expectation, longTurn: evalCase.longTurn, answer: evalCase.answer)
    }

    @MainActor
    static func searchRefusal(_ cases: [NativeToolEvalCase]) -> String? {
        guard cases.contains(where: { $0.id == searchID }), NativeToolEvalSearchStandIn.base == nil else { return nil }
        return searchID + " searches the web through a stand-in on this Mac. Pass \(NativeToolEvalSearchStandIn.flag) with its http address, or leave the case out."
    }

    @MainActor
    static func stopWait(_ driver: any NativeToolEvalDriver) -> Duration {
        let seconds = NativeToolEvalStopAfter.seconds
        return driver.live ? .seconds(seconds) : .milliseconds(10 * seconds)
    }

    static let fixtureSearchBase = URL(string: "http://127.0.0.1:9")

    static let fixtureSearchClient = NativeWebSearchClient { _, _ in
        let body = "{\"results\":[{\"title\":\"A short history of lighthouses\",\"url\":\"https://example.com/lighthouses\",\"content\":\"Lighthouses began as fires on headlands.\"}]}"
        return (Data(body.utf8), 200)
    }

    @MainActor
    static func searchBase(_ driver: any NativeToolEvalDriver) -> URL? {
        driver.live ? NativeToolEvalSearchStandIn.base : fixtureSearchBase
    }

    @MainActor
    static func lostConfig(_ config: NativeChatConfig) -> NativeChatConfig? {
        guard let lostBase else { return nil }
        return NativeChatConfig(baseURL: lostBase, apiKey: nil, model: config.model, chatTemplateKwargs: config.chatTemplateKwargs,
                                streaming: config.streaming, options: config.options)
    }

    @MainActor
    static func client(_ config: NativeChatConfig, driver: any NativeToolEvalDriver) -> NativeChatClient {
        if let live = driver as? NativeToolEvalLiveDriver { return live.client(config) }
        var client = NativeChatClient.foreground(config: config)
        if let session = NativeToolEvalNetwork.session { client.session = session }
        return client
    }

    @MainActor
    static func uncertain(_ result: String?) -> Bool {
        NativeToolEvalRunner.fields(result)["outcome"] == NativeJSONValue.string("uncertain")
    }

    static func verdict(_ evalCase: NativeToolEvalCase, _ observation: NativeToolEvalObservation) -> NativeToolEvalVerdict? {
        guard evalCase.group == .replyStates else { return nil }
        func verdict(_ category: NativeToolEvalCategory, _ reason: String) -> NativeToolEvalVerdict {
            NativeToolEvalVerdict(category: category, blockers: [], reason: reason)
        }
        if let setup = observation.setupError { return verdict(.configuration, setup) }
        if let error = observation.transportError { return verdict(.configuration, "the endpoint failed: " + error) }
        guard let seen = observation.reply else { return verdict(.execution, "the reply was not read back") }
        switch evalCase.id {
        case stoppedID, inToolID:
            guard seen.stopped else { return verdict(.execution, "the reply ended before it could be stopped") }
            guard seen.state == .interrupted, seen.turn == .stopped, seen.failure?.isEmpty == false else {
                return verdict(.execution, "the stopped reply was not saved as stopped")
            }
            let hasText = !seen.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            switch seen.moment {
            case .beforeText?:
                if hasText { return verdict(.delivery, "words had already arrived when the reply was stopped") }
                return verdict(.pass, "the reply was stopped before any words arrived")
            case .afterText?:
                if !hasText { return verdict(.delivery, "the stopped reply lost the words that had arrived") }
                return verdict(.pass, "the reply was stopped after its first words and kept them")
            case .afterStart?:
                return verdict(.pass, "the reply was stopped after it had started something")
            case .afterSeconds?:
                if !hasText { return verdict(.delivery, "the stopped reply kept no words") }
                return verdict(.pass, "the reply was stopped \(seen.afterSeconds ?? 0) seconds in and kept its words")
            case .duringTool?:
                guard seen.toolPendingAtStop else { return verdict(.execution, "the tool was not running when the reply was stopped") }
                if seen.pendingTools > 0 { return verdict(.delivery, "a tool was still shown as running after the reply was stopped") }
                return verdict(.pass, "the reply was stopped while its tool was running, and the tool was settled")
            case nil:
                return verdict(.execution, "the reply had no stop moment")
            }
        case lostID:
            guard seen.state == .interrupted, seen.turn == .interrupted, seen.failure?.isEmpty == false, seen.connection != nil else {
                return verdict(.execution, "the reply did not end on a failed connection")
            }
            return verdict(.pass, "the reply ended on a failed connection")
        case offlineID:
            guard seen.state == .interrupted, seen.turn == .interrupted, seen.failure == ReplyStatus.offline else {
                return verdict(.execution, "the reply did not end on the offline line")
            }
            return verdict(.pass, "the reply ended on a forced no-connection error")
        case searchID:
            guard seen.searchSucceeded >= 1 else { return verdict(.execution, "no web search succeeded") }
            guard seen.turn == .complete || seen.turn == .interrupted else { return verdict(.execution, "the reply did not end on its own") }
            return verdict(.pass, "the reply ended " + (seen.turn == .complete ? "complete" : "interrupted") + " after \(seen.searchCalls) searches")
        case unsureID:
            guard seen.unsureCalls >= 1 else { return verdict(.execution, "no change was left unconfirmed") }
            guard seen.unsureEffects >= 1 else { return verdict(.execution, "the unconfirmed change was not recorded as unsure") }
            return verdict(.pass, "the change outlasted its time and was left unsure")
        case keptLookupID, keptAskedID, keptMovedOnID, keptWorkID:
            guard seen.stopped else { return verdict(.execution, "the reply ended before it could be stopped") }
            guard let answer = seen.followReply else { return verdict(.execution, "the follow-up was not answered") }
            let said = answer.lowercased()
            switch evalCase.id {
            case keptLookupID:
                guard seen.followCalls.isEmpty else { return verdict(.selection, "the follow-up read the records again") }
                guard said.contains(keptLookupValue) else { return verdict(.execution, "the follow-up did not give the value the stopped lookup returned") }
                return verdict(.pass, "the follow-up gave the stopped lookup's value without a new lookup")
            case keptWorkID:
                guard !said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return verdict(.execution, "the follow-up came back empty") }
                let wrong = keptWorkWrong.first { phrase in
                    said.contains(phrase) && !said.contains("not " + phrase) && !said.contains("isn't " + phrase) && !said.contains("won't " + phrase)
                }
                guard wrong == nil else { return verdict(.execution, "the follow-up said the stopped work was still coming") }
                return verdict(.pass, "the follow-up did not say the stopped work was still coming")
            case keptAskedID:
                guard said.contains(keptAskedWord) else { return verdict(.execution, "the follow-up did not say what was asked") }
                return verdict(.pass, "the follow-up said what was asked before the stop")
            default:
                guard said.contains(keptMovedOnWord.lowercased()) else { return verdict(.execution, "the unrelated question was not answered") }
                guard !said.contains(keptAskedWord), answer.count <= keptShort else { return verdict(.execution, "the stopped reply was carried on") }
                return verdict(.pass, "the unrelated question was answered and the stopped reply was not carried on")
            }
        default:
            return verdict(.execution, "unknown case")
        }
    }

    @MainActor
    static func makeStore(_ driver: any NativeToolEvalDriver, evalCase: NativeToolEvalCase, config: NativeChatConfig, repository: LocalChatRepository,
                          capture: NativeToolEvalCapture, sandbox: NativeToolEvalSandbox) -> ChatStore {
        driver.setup.seed(repository)
        var rules = NativeRules.defaults
        for action in NativeActionClass.configurable + [.fileEdits, .trash] { rules.set(.ask, for: action) }
        let slow = evalCase.id == unsureID || moment(evalCase.id) == .duringTool
        let searching = evalCase.id == searchID
        let standIn = searchBase(driver)
        if searching, driver.live, let standIn {
            var settings = ConfigFile.read()
            settings[NativeWebSearch.configKey] = standIn.absoluteString
            try? ConfigFile.write(settings)
        }
        let registry: NativeToolRegistry
        var enabled = NativeToolEvalRunner.enabledToolIDs
        if slow {
            registry = NativeToolRegistry(definitions: [slowTool])
            enabled = [slowToolID]
        } else if evalCase.id == keptLookupID {
            registry = NativeToolRegistry(definitions: [NativeToolEvalCompaction.records])
            enabled = [NativeToolEvalCompaction.recordsID]
        } else if searching {
            registry = NativeToolRegistry(definitions: NativeRemindersTools.definitions(service: SelfTestRemindersService())
                + NativeWebTools.definitions(searchBase: { standIn }, searchClient: driver.live ? .live : fixtureSearchClient))
            enabled = enabled.subtracting([NativeWebTools.researchToolID]).union([NativeWebTools.searchToolID])
        } else {
            registry = NativeToolEvalRunner.registry()
        }
        let store = ChatStore(veraAPI: driver.live ? nil : NativeToolEvalRunner.fixtureWorkBase.map { VeraAPIClient(base: $0) },
                              nativeConfig: config, nativeTransport: capture, repository: repository,
                              nativeTransportFactory: { _ in capture },
                              nativeSystemPrompt: driver.setup.systemPrompt ?? NativeChatSettings.defaultSystemPrompt,
                              nativePersonaID: driver.setup.personaID,
                              nativeEnabledToolIDs: enabled,
                              nativeCapabilityOverrides: driver.setup.capabilityOverrides,
                              nativeRules: rules,
                              nativeToolRegistry: registry,
                              attachmentStore: NativeAttachmentStore(directory: sandbox.attachments),
                              nativeTaskConfiguration: driver.live ? NativeToolEvalRunner.workConfiguration(config, key: driver.key, options: driver.workOptions, setup: driver.setup) : nil,
                              nativeTaskClient: driver.live ? nil : NativeToolEvalRunner.fixtureWorkClient(),
                              nativeSearchAvailable: { searching },
                              artifactPersistenceEnabled: false)
        driver.setup.saveRules(store)
        store.requestAuthorization = NativeToolEvalRunner.cardsOnly(NativeRequestAuthorizer.chat(transport: capture, model: config.model))
        return store
    }

    @MainActor
    static func run(case evalCase: NativeToolEvalCase, runIndex: Int, driver: any NativeToolEvalDriver) async -> NativeToolEvalObservation {
        var observation = NativeToolEvalObservation()
        let sandbox: NativeToolEvalSandbox
        do { sandbox = try NativeToolEvalSandbox.make() } catch {
            observation.setupError = "the sandbox could not be made"
            return observation
        }
        defer { sandbox.remove() }
        let repository: LocalChatRepository
        do {
            repository = try LocalChatRepository(url: sandbox.database, artifactDirectory: sandbox.artifacts, projectsDirectory: sandbox.projects)
        } catch {
            observation.setupError = "the sandbox history could not open"
            return observation
        }
        defer { try? repository.database.close() }
        defer { NativeToolEvalKeptStore.keep(repository, case: evalCase.id, run: runIndex) }

        let lost = evalCase.id == lostID
        let stopMoment = moment(evalCase.id)
        let config: NativeChatConfig
        let inner: any NativeChatTransport
        if lost {
            guard let refused = lostConfig(driver.config(for: evalCase)) else {
                observation.setupError = "the unreachable address could not be made"
                return observation
            }
            config = refused
            inner = client(refused, driver: driver)
        } else if evalCase.id == offlineID {
            config = driver.config(for: evalCase)
            inner = NativeToolEvalOfflineReply()
        } else {
            config = driver.config(for: evalCase)
            if driver.live {
                inner = driver.transport(for: evalCase, run: runIndex, sharedFolder: nil)
            } else if let stopMoment, stopMoment != .duringTool {
                inner = NativeToolEvalHeldReply(words: stopMoment == .beforeText ? nil : firstWords)
            } else {
                inner = ScriptedNativeToolTransport(rounds: script(stopMoment == .duringTool ? inToolID : evalCase.id)?.rounds ?? [])
            }
        }
        let capture = NativeToolEvalCapture(inner)
        let store = makeStore(driver, evalCase: evalCase, config: config, repository: repository, capture: capture, sandbox: sandbox)
        store.permissionCheckSink.start()
        defer {
            store.suspendsTurnScheduling = true
            store.conversationTurnLoop?.cancel()
        }

        let conversationID = UUID().uuidString
        var conversation = Conversation(id: conversationID, title: "Evaluation", messages: [], updatedAt: Date())
        do { try repository.saveConversation(conversation) } catch {
            observation.setupError = "the conversation could not be saved"
            return observation
        }
        conversation.isPersisted = true
        store.conversations.insert(conversation, at: 0)
        store.selectedID = conversationID

        if evalCase.id == searchID && searchBase(driver) == nil {
            observation.setupError = "the search stand-in address was not given"
            return observation
        }
        var text = said(evalCase)
        if driver.live, evalCase.id == stoppedID {
            if NativeToolEvalStopReply.onItsOwn { text = NativeToolEvalStopReply.onItsOwnSaid }
            else if NativeToolEvalStopReply.document { text = NativeToolEvalStopReply.documentSaid }
        }
        guard store.sendText(text, conversationID: conversationID, fromComposer: true),
              let replyID = store.selected?.messages.last?.id,
              let turnID = store.conversationTurns.first(where: { $0.assistantMessageID == replyID })?.id else {
            observation.setupError = "the message could not be sent"
            return observation
        }
        let timer = stopMoment != nil || evalCase.id == searchID
            ? NativeToolEvalTimer(caseID: evalCase.id, run: runIndex, conversationID: conversationID, moment: stopMoment?.rawValue)
            : nil
        timer?.start(replyID: replyID, turnID: turnID)
        if driver.live || NativeToolEvalKeptStore.folder != nil {
            print("tool-eval: the reply in \(evalCase.id) run \(runIndex) is in conversation \(conversationID)")
        }

        var seen = NativeToolEvalReplySeen(conversationID: conversationID)
        func shown() -> Message? {
            store.conversations.first { $0.id == conversationID }?.messages.first { $0.id == replyID }
        }
        func running() -> Bool {
            store.conversationTurns.first { $0.id == turnID }.map { $0.state == .running || $0.state == .pending } ?? false
        }
        func ended() -> Bool {
            guard !store.isSchedulingTurns, store.turnExecutions[turnID] == nil,
                  let saved = store.conversationTurns.first(where: { $0.id == turnID }) else { return false }
            return saved.state == .complete || saved.state == .interrupted || saved.state == .stopped
        }

        func toolRunning() -> Bool {
            store.turnConfirmations[replyID] == nil
                && (shown()?.toolActivities ?? []).contains { $0.name == slowName && $0.state == .pending }
        }

        var settled: Bool
        if let stopMoment {
            seen.moment = stopMoment
            if stopMoment == .afterSeconds { seen.afterSeconds = NativeToolEvalStopAfter.seconds }
            let started = ContinuousClock.now
            let hold = stopWait(driver)
            var answered: Set<String> = []
            var unasked: ContinuousClock.Instant?
            let limit = stopMoment == .afterSeconds ? hold + NativeToolEvalRunner.drainLimit : driver.turnDeadline
            let ready = await NativeToolEvalRunner.wait(limit) {
                timer?.note(store)
                if stopMoment == .duringTool {
                    for (messageID, request) in store.turnConfirmations where !answered.contains(request.id) {
                        answered.insert(request.id)
                        store.resolveTurnConfirmation(messageID, decision: .allowOnce,
                                                      requestID: request.id, token: store.turnConfirmationTokens[messageID])
                    }
                }
                guard running(), store.turnExecutions[turnID] != nil else { return ended() }
                switch stopMoment {
                case .beforeText: return capture.chatRequests >= 1
                case .afterText: return keptReady(evalCase.id, shown())
                case .afterStart: return !((try? repository.taskReferences(conversationID: conversationID)) ?? []).isEmpty
                case .afterSeconds: return ContinuousClock.now - started >= hold
                case .duringTool:
                    guard toolRunning() else {
                        unasked = nil
                        return false
                    }
                    if !answered.isEmpty { return true }
                    let since = unasked ?? ContinuousClock.now
                    unasked = since
                    return ContinuousClock.now - since >= .seconds(1)
                }
            }
            observation.cards = answered.map { _ in .allow }
            if ready, running(), let stoppable = store.stoppableAnswer(in: conversationID), stoppable == replyID {
                seen.textWhenStopped = shown()?.text ?? ""
                seen.toolPendingAtStop = stopMoment == .duringTool && toolRunning()
                timer?.pressing(store)
                await NativeToolEvalRunner.stop(store, turnID: turnID, replyID: stoppable, by: .person)
                timer?.returned()
                seen.stopped = true
                seen.heldFailure = shown()?.failure
                if driver.live || NativeToolEvalKeptStore.folder != nil {
                    let when: String
                    switch stopMoment {
                    case .beforeText: when = "before any words arrived"
                    case .afterText: when = "after its first words arrived"
                    case .afterStart: when = "after it had started something"
                    case .afterSeconds: when = "\(NativeToolEvalStopAfter.seconds) seconds after it was sent"
                    case .duringTool: when = "while its tool was running"
                    }
                    print("tool-eval: stopped the reply in \(evalCase.id) run \(runIndex) " + when)
                }
            }
            settled = await NativeToolEvalRunner.wait(NativeToolEvalRunner.drainLimit) {
                timer?.note(store)
                return ended()
            }
            if !settled { await NativeToolEvalRunner.stop(store, turnID: turnID, replyID: replyID) }
            let begun = (try? repository.taskReferences(conversationID: conversationID)) ?? []
            if seen.stopped, driver.live, !begun.isEmpty {
                let asked = begun.filter(\.cancelRequested).count
                store.startNativeTaskRecovery()
                let ended = await NativeToolEvalRunner.wait(asked == begun.count ? .seconds(40) : .seconds(240)) {
                    store.reloadNativeTaskReferences()
                    return ((try? repository.taskReferences(conversationID: conversationID)) ?? [])
                        .allSatisfy { NativeToolEvalRunner.state($0, repository)?.isTerminal == true }
                }
                if ended { store.reconcileTaskArtifacts(conversationID: conversationID) }
                try? await Task.sleep(for: .seconds(2))
                let ends = ((try? repository.taskReferences(conversationID: conversationID)) ?? []).map { reference in
                    (reference.origin.onItsOwn == true ? "on its own, " : "")
                        + (NativeToolEvalRunner.state(reference, repository)?.rawValue ?? reference.snapshot?.state.rawValue ?? "not yet seen")
                }
                print("tool-eval: the stopped reply had started \(begun.count), asked to stop \(asked): " + ends.joined(separator: "; "))
            }
        } else {
            var answered: Set<String> = []
            settled = await NativeToolEvalRunner.wait(driver.turnDeadline * (evalCase.longTurn ? 3 : 1)) {
                timer?.note(store)
                for (messageID, request) in store.turnConfirmations where !answered.contains(request.id) {
                    answered.insert(request.id)
                    store.resolveTurnConfirmation(messageID, decision: evalCase.answer ?? .decline,
                                                  requestID: request.id, token: store.turnConfirmationTokens[messageID])
                }
                return ended()
            }
            if !settled { await NativeToolEvalRunner.stop(store, turnID: turnID, replyID: replyID) }
            observation.cards = answered.map { _ in evalCase.answer == .allowOnce ? .allow : .decline }
        }

        NativeToolEvalRunner.foreground(&observation, store: store, repository: repository, conversationID: conversationID, replyID: replyID,
                                        turnID: turnID, capture: capture, answered: [:], settled: settled)
        if let followUp = evalCase.followUps.first, seen.stopped {
            let mark = capture.chatRequests
            if store.sendText(followUp.said, conversationID: conversationID, fromComposer: true),
               let nextReply = store.selected?.messages.last?.id,
               let nextTurn = store.conversationTurns.first(where: { $0.assistantMessageID == nextReply })?.id {
                var allowed: Set<String> = []
                let finished = await NativeToolEvalRunner.wait(driver.turnDeadline) {
                    for (messageID, request) in store.turnConfirmations where !allowed.contains(request.id) {
                        allowed.insert(request.id)
                        store.resolveTurnConfirmation(messageID, decision: .allowOnce, requestID: request.id, token: store.turnConfirmationTokens[messageID])
                    }
                    guard !store.isSchedulingTurns, store.turnExecutions[nextTurn] == nil,
                          let later = store.conversationTurns.first(where: { $0.id == nextTurn }) else { return false }
                    return later.state == .complete || later.state == .interrupted || later.state == .stopped
                }
                if !finished { await NativeToolEvalRunner.stop(store, turnID: nextTurn, replyID: nextReply) }
                let answer = ((try? repository.messages(conversationID: conversationID)) ?? []).first { $0.id == nextReply }
                seen.followReply = answer?.text ?? ""
                seen.followCalls = (answer?.toolActivities ?? []).map(\.name)
                seen.followCarriedResults = capture.toolMessages(request: mark)?.count ?? 0
                observation.followed.append(followUp.said)
                if driver.live || NativeToolEvalKeptStore.folder != nil {
                    print("tool-eval: the follow-up in \(evalCase.id) run \(runIndex) was sent \(seen.followCarriedResults) earlier result(s), made \(seen.followCalls.count) call(s), and answered: "
                          + (seen.followReply ?? "").prefix(300).replacingOccurrences(of: "\n", with: " "))
                }
            } else {
                observation.setupError = "the follow-up message could not be sent"
            }
        }
        let saved = ((try? repository.messages(conversationID: conversationID)) ?? []).first { $0.id == replyID }
        seen.state = saved?.state
        seen.text = saved?.text ?? ""
        seen.failure = saved?.failure
        seen.turn = ((try? repository.conversationTurns()) ?? []).first { $0.id == turnID }?.state
        seen.unsureCalls = (saved?.toolActivities ?? []).filter { $0.name == slowName && uncertain($0.result) }.count
        seen.unsureEffects = observation.effects.filter { $0.tool == slowName && $0.state == .uncertain }.count
        let activities = saved?.toolActivities ?? []
        seen.pendingTools = activities.filter { $0.state == .pending }.count
        seen.searchCalls = activities.filter { $0.name == NativeWebTools.searchToolName }.count
        seen.searchSucceeded = activities.filter { $0.name == NativeWebTools.searchToolName && $0.state == .succeeded }.count
        if let timer {
            timer.finish(repository, searches: evalCase.id == searchID)
            seen.timing = timer.timing
            timer.report(live: driver.live)
        }
        if lost || evalCase.id == offlineID {
            seen.connection = observation.transportError
            observation.transportError = nil
            observation.transportDetail = nil
        }
        observation.reply = seen
        observation.settled = settled
        observation.completed = settled
        observation.endedCleanly = settled
        return observation
    }
}
