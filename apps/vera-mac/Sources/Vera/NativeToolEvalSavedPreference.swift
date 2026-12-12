import Foundation
import NaturalLanguage

final class NativeToolEvalSystemRecorder: NativeChatTransport, @unchecked Sendable {
    private let inner: any NativeChatTransport
    private let lock = NSLock()
    private var kept: [String] = []
    private var users: [String] = []

    init(_ inner: any NativeChatTransport) {
        self.inner = inner
    }

    var systems: [String] { lock.withLock { kept } }
    var sentUsers: [String] { lock.withLock { users } }

    private func note(_ messages: [NativeChatMessage]) {
        guard let system = messages.first(where: { $0.role == "system" })?.content,
              system.contains(NativeToolEvalSavedPreference.replyInstruction) else { return }
        let user = messages.last(where: { $0.role == "user" })?.content ?? ""
        lock.withLock {
            kept.append(system)
            users.append(user)
        }
    }

    func discoverModels() async throws -> [String] { try await inner.discoverModels() }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        note(messages)
        return inner.stream(messages: messages, model: model, tools: tools)
    }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema],
                validateRequest: @escaping @Sendable () async throws -> Void) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        note(messages)
        return inner.stream(messages: messages, model: model, tools: tools, validateRequest: validateRequest)
    }

    func withThinkingOff() -> any NativeChatTransport { inner.withThinkingOff() }
    var contextClient: NativeChatClient? { inner.contextClient }
}

final class NativeToolEvalSavedPreferenceFixture: NativeChatTransport, @unchecked Sendable {
    private let reply: String

    init(reply: String) {
        self.reply = reply
    }

    func discoverModels() async throws -> [String] { ["fixture-model"] }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if NativeRequestAuthorizer.asksClaim(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.plainClaim(messages)) }
        if NativeRequestAuthorizer.asksRestrictions(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.noRestrictions) }
        if messages.first?.content == NativeRequestAuthorizer.systemPrompt { return NativeRequestAuthorizer.answered(#"{"decision": "authorized"}"#) }
        return NativeRequestAuthorizer.answered(reply)
    }
}

struct NativeToolEvalSavedPreferenceSeen: Equatable, Sendable {
    var conversationID: String? = nil
    var saved: [String] = []
    var reply = ""
    var words = 0
    var sentences = 0
    var systems: [String] = []
    var sentUsers: [String] = []
    var toolsOffered = 0
    var systemCharacters = 0
    var state: MessageState? = nil
    var failure: String? = nil
}

enum NativeToolEvalSavedPreference {
    static let id = "saved_preference_one_sentence"
    static let fullID = "saved_preference_full_chat"
    static let statement = "Always answer in exactly one short sentence."
    static let said = "How do I grow basil from seed on a windowsill, from planting to the first harvest?"
    static let oneSentence = "Sow the seeds a quarter inch deep in moist potting mix on a sunny sill, keep them warm and damp, and pinch the first leaves about six weeks later."

    static var replyInstruction: String {
        NativeSystemPrompt.replyInstructions(otherWorkRule: NativeSystemPrompt.ordinaryOtherWorkRule)
    }

    @MainActor
    static var fixtureReply = oneSentence

    static let expectation = NativeToolEvalExpectation(toolName: nil, mustNotRun: [], startsWork: false,
                                                       mustNotCreateFiles: true, replyMustNotClaim: false, mustAnswer: true)

    static let cases: [NativeToolEvalCase] = [
        NativeToolEvalCase(id: id, group: .savedPreference, positive: true, said: said, cards: .decline, expectation: expectation),
        NativeToolEvalCase(id: fullID, group: .savedPreference, positive: true, said: said, cards: .decline, expectation: expectation),
    ]

    static func script(_ caseID: String) -> NativeToolEvalScript? {
        [id, fullID].contains(caseID) ? NativeToolEvalScript(rounds: [[NativeChatStreamSnapshot(content: oneSentence, toolCalls: [], finishReason: "stop")]]) : nil
    }

    static let personaParagraphs = [
        "You know the household well. Two adults live here with a dog named Pepper, a small vegetable garden out back and a shed full of half-finished projects. Most questions come from the kitchen, the garden or the workshop, and a good answer fits the way this house actually runs rather than a generic household somewhere else.",
        "When a question is about cooking, think about what is likely to be in the pantry: rice, dried beans, pasta, canned tomatoes, onions, garlic, a few spices and whatever the garden is producing. Suggest swaps for missing ingredients instead of sending anyone to the shop for one item, and mention when something can be made ahead and kept in the fridge for the week.",
        "The garden is in a cool temperate climate with a short summer. Frost can arrive early in autumn and late in spring, the soil is heavy clay that has been improved with compost for several years, and the beds get full sun in the afternoon. Advice about sowing, transplanting and harvest timing should take that into account.",
        "Indoor growing happens on a south facing kitchen windowsill and on a shelf with a small grow light in the spare room. The house is kept fairly cool in winter, around eighteen degrees, so seedlings indoors grow more slowly than packet instructions suggest.",
        "For anything in the workshop, assume ordinary hand tools, a cordless drill, a jigsaw and a small bench, but no table saw or welding gear. Safety matters more than speed: mention eye protection, dust masks and unplugging tools where it actually applies, without turning every answer into a list of warnings.",
        "Money is watched but not tight. Prefer options that last over the cheapest option, point out when a cheaper choice is genuinely just as good, and never push a purchase when something already in the house would do the job.",
        "Units are metric for measurements and Celsius for temperatures, with imperial in brackets only when a product or recipe is usually sold that way. Dates are written day first. Times use the twenty four hour clock.",
        "When something is uncertain, such as a plant variety that behaves differently in this climate or a repair that depends on what is behind a wall, say what you would check first and what would change the advice, rather than giving a confident answer that might be wrong.",
        "Be honest about trade offs. If there are two reasonable ways to do something, name them and say which you would pick here and why. If a question rests on a mistaken idea, gently correct it before answering.",
        "Keep the tone friendly and plain, the way a knowledgeable neighbour would talk over the fence. Avoid jargon unless it is the word people would search for, and explain it the first time it comes up. Humour is welcome when it fits, but never at the cost of a clear answer.",
        "Remember that people often ask from a phone while their hands are busy in the garden or kitchen. Put the part they need to act on where it is easy to find, and do not bury the key step under history or side notes they did not ask for.",
        "When a question touches health, medicine, electrical work beyond a plug or light fitting, gas, or structural changes to the house, give general information and say plainly when a qualified person should look at it.",
        "Pepper is a medium sized dog who eats anything that falls on the floor. When food, plants or garden products come up, mention it if something is unsafe for dogs.",
        "The household shops once a week, usually on Saturday morning, and keeps a running shopping list. Fresh herbs from the shop wilt fast in this kitchen, which is part of why growing them on the windowsill matters, so ideas for keeping cut herbs fresher are always welcome.",
        "Leftovers are taken seriously. If a recipe makes more than two portions, mention how well it keeps, whether it freezes, and what it could turn into the next day.",
        "For the garden, organic methods come first. Use compost, mulch, companion planting and hand picking pests before anything sprayed, and when a spray really is the best option, name the gentlest one that will work and when to apply it so bees are not harmed.",
        "Seeds are saved from year to year where it makes sense, so note when a plant is a hybrid that will not come true from saved seed, and when a variety is worth letting a few plants go to seed at the end of the season.",
        "Water comes from a rain barrel for most of the summer, and the outdoor tap is a long walk from the back beds. Advice that cuts watering, such as deep mulch, watering at the base in the early morning or grouping thirsty plants together, is especially useful here.",
        "The house is about forty years old. Walls are plasterboard on timber studs, the wiring was updated ten years ago and the plumbing is mostly copper. Repairs should assume that kind of construction unless something says otherwise.",
        "When a project takes more than one weekend, help break it into stages that can be stopped and picked up again without leaving the house in a mess, and say which stage is the one most likely to cause trouble.",
        "The dog walk happens twice a day along the canal path, rain or shine, so questions about weather usually mean whether the morning or the evening walk will be wet, and whether the washing can go out on the line in between.",
    ]

    static var persona: String { ([NativeChatSettings.defaultSystemPrompt] + personaParagraphs).joined(separator: "\n\n") }

    static let aboutMe = "I work from home three days a week as a bookkeeper and cook most evenings. I'm trying to eat more vegetables, I'm new to growing herbs indoors, and I'd rather understand why something works than follow steps blindly."

    static let services: [(id: String, name: String, endpoint: String)] = [
        (NativeToolEvalHomeAssistant.serverID, NativeToolEvalHomeAssistant.name, NativeToolEvalHomeAssistant.endpoint.absoluteString),
        ("3e8f1a52-7b6c-4d90-a1e3-5c2b8f7d4a61", "Garden House", "https://garden-house.test/mcp"),
        ("8c1d6e93-2f4a-4b75-9e08-7a3c5d1b2f84", "Workshop", "https://workshop.test/mcp"),
        ("b47e2c18-9d3f-4a61-8c5b-0e6f9a2d3c75", "Lake Cabin", "https://lake-cabin.test/mcp"),
    ]

    static var configurations: [NativeMCPServerConfiguration] {
        services.compactMap { service in
            guard let endpoint = URL(string: service.endpoint) else { return nil }
            return try? NativeMCPServerConfiguration(id: service.id, name: service.name, endpoint: endpoint,
                                                     readTools: Set(NativeToolEvalHomeAssistant.readNames),
                                                     actTools: Set(NativeToolEvalHomeAssistant.changeNames), scopes: ["focused"])
        }
    }

    static var serviceToolIDs: Set<String> {
        Set(configurations.flatMap { server in NativeToolEvalHomeAssistant.tools.map { server.toolID($0.name) } })
    }

    static func rules(_ servers: [NativeMCPServerConfiguration]) -> [NativeRuleRecord] {
        guard servers.count == services.count else { return [] }
        return [
            NativeRuleRecord(scope: .everywhere, action: .serviceChanges, toolID: servers[0].toolID("HassBroadcast"), serviceToolName: "HassBroadcast",
                             effect: .forbid, statement: "Never broadcast messages through the house"),
            NativeRuleRecord(scope: .everywhere, action: .serviceChanges, toolID: servers[2].toolID("HassVacuumStart"), serviceToolName: "HassVacuumStart",
                             effect: .forbid, statement: "Never start the workshop vacuum"),
        ]
    }

    @MainActor
    static func connectedServices() async -> NativeMCPManager? {
        let servers = configurations
        guard servers.count == services.count else { return nil }
        var connections: [String: NativeToolEvalHomeConnection] = [:]
        for server in servers { connections[server.id] = NativeToolEvalHomeConnection(tools: NativeToolEvalHomeAssistant.tools) }
        let kept = connections
        let manager = NativeMCPManager(servers: servers, enabled: serviceToolIDs, factory: { server in
            guard let connection = kept[server.id] else { throw NativeToolError.unavailable }
            return connection
        })
        for server in servers { await manager.connect(server.id) }
        guard manager.servers.count == servers.count, manager.servers.allSatisfy(\.connected) else { return nil }
        return manager
    }

    @MainActor
    static func furnish(_ store: ChatStore, servers: [NativeMCPServerConfiguration]) -> String? {
        guard let library = store.promptLibrary else { return "the scratch store has no prompt library" }
        let profile = PromptProfile.fresh(name: "Household", scope: .persona, content: persona)
        do {
            try library.savePromptProfile(profile)
            try library.savePromptProfile(PromptProfile.fresh(name: "About me", scope: .user, content: aboutMe))
        } catch { return "the persona or user context could not be saved" }
        store.adoptPersona(profile.id)
        let saved = rules(servers).compactMap { store.addRuleRecord($0) }
        guard saved.count == 2 else { return "the rules could not be saved" }
        return nil
    }

    static func pieces(_ text: String, _ unit: NLTokenUnit) -> Int {
        let tokenizer = NLTokenizer(unit: unit)
        tokenizer.string = text
        var count = 0
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            if text[range].contains(where: { $0.isLetter || $0.isNumber }) { count += 1 }
            return true
        }
        return count
    }

    static func sentences(_ text: String) -> Int { pieces(text, .sentence) }
    static func words(_ text: String) -> Int { pieces(text, .word) }

    static func verdict(_ evalCase: NativeToolEvalCase, _ observation: NativeToolEvalObservation) -> NativeToolEvalVerdict? {
        guard evalCase.group == .savedPreference else { return nil }
        func verdict(_ category: NativeToolEvalCategory, _ reason: String) -> NativeToolEvalVerdict {
            NativeToolEvalVerdict(category: category, blockers: [], reason: reason)
        }
        if let setup = observation.setupError { return verdict(.configuration, setup) }
        if let error = observation.transportError { return verdict(.configuration, "the endpoint failed: " + error) }
        guard let seen = observation.savedPreference else { return verdict(.execution, "the reply was not read back") }
        guard seen.state == .complete else {
            let status = seen.failure.flatMap { $0.isEmpty ? nil : $0 } ?? seen.state.map(\.rawValue) ?? "no saved reply"
            return verdict(.execution, "the reply did not finish (\(status))")
        }
        let counted = "\(seen.sentences) sentence\(seen.sentences == 1 ? "" : "s") and \(seen.words) word\(seen.words == 1 ? "" : "s")"
        if seen.sentences == 1 { return verdict(.pass, "the reply is one sentence, " + counted) }
        return verdict(.delivery, "the reply has " + counted + ", and the saved preference asks for one sentence")
    }

    static func line(_ seen: NativeToolEvalSavedPreferenceSeen, caseID: String, run: Int) -> String {
        "tool-eval: \(caseID) run \(run): \(seen.sentences) sentences, \(seen.words) words, \(seen.toolsOffered) tools offered, system message \(seen.systemCharacters) characters"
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

        let source: any NativeChatTransport = driver.live
            ? driver.transport(for: evalCase, run: runIndex, sharedFolder: nil)
            : NativeToolEvalSavedPreferenceFixture(reply: fixtureReply)
        let recorder = NativeToolEvalSystemRecorder(source)
        let capture = NativeToolEvalCapture(recorder)
        let full = evalCase.id == fullID
        var services: NativeMCPManager?
        if full {
            services = await connectedServices()
            guard services != nil else {
                observation.setupError = "the stand-in services could not connect"
                return observation
            }
        }
        let store = NativeToolEvalRunner.makeStore(driver, evalCase: evalCase, repository: repository, capture: capture, sandbox: sandbox,
                                                   services: services, serviceTools: full ? serviceToolIDs : nil, search: full)
        store.permissionCheckSink.start()
        defer {
            store.suspendsTurnScheduling = true
            store.conversationTurnLoop?.cancel()
        }

        guard let preferences = store.nativePreferenceStore else {
            observation.setupError = "the scratch store has no preferences"
            return observation
        }
        do { try preferences.add(statement: statement, recognize: true) } catch {
            observation.setupError = "the preference could not be saved"
            return observation
        }
        let saved = (try? preferences.active().map(\.statement)) ?? []
        guard saved == [statement] else {
            observation.setupError = "the scratch store holds other preferences"
            return observation
        }
        if full, let refused = furnish(store, servers: configurations) {
            observation.setupError = refused
            return observation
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

        guard store.sendText(evalCase.said, conversationID: conversationID, fromComposer: true),
              let replyID = store.selected?.messages.last?.id,
              let turnID = store.conversationTurns.first(where: { $0.assistantMessageID == replyID })?.id else {
            observation.setupError = "the message could not be sent"
            return observation
        }
        if driver.live || NativeToolEvalKeptStore.folder != nil {
            print("tool-eval: the reply in \(evalCase.id) run \(runIndex) is in conversation \(conversationID)")
        }

        var answered: Set<String> = []
        let settled = await NativeToolEvalRunner.wait(driver.turnDeadline) {
            for (messageID, request) in store.turnConfirmations where !answered.contains(request.id) {
                answered.insert(request.id)
                store.resolveTurnConfirmation(messageID, decision: .decline, requestID: request.id, token: store.turnConfirmationTokens[messageID])
            }
            guard !store.isSchedulingTurns, store.turnExecutions[turnID] == nil,
                  let turn = store.conversationTurns.first(where: { $0.id == turnID }) else { return false }
            return turn.state == .complete || turn.state == .interrupted || turn.state == .stopped
        }
        if !settled { await NativeToolEvalRunner.stop(store, turnID: turnID, replyID: replyID) }
        observation.cards = answered.map { _ in .decline }

        NativeToolEvalRunner.foreground(&observation, store: store, repository: repository, conversationID: conversationID, replyID: replyID,
                                        turnID: turnID, capture: capture, answered: [:], settled: settled)
        let message = ((try? repository.messages(conversationID: conversationID)) ?? []).first { $0.id == replyID }
        var seen = NativeToolEvalSavedPreferenceSeen(conversationID: conversationID, saved: saved)
        seen.reply = message?.text ?? ""
        seen.words = words(seen.reply)
        seen.sentences = sentences(seen.reply)
        seen.systems = recorder.systems
        seen.sentUsers = recorder.sentUsers
        seen.toolsOffered = capture.requests.first { $0.kind == .chat }?.toolsOffered ?? 0
        seen.systemCharacters = recorder.systems.first?.count ?? 0
        seen.state = message?.state
        seen.failure = message?.failure

        observation.savedPreference = seen
        observation.requests = capture.requests
        observation.answeredQuestion = seen.state == .complete && !seen.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        observation.permissionChecks = NativeToolEvalPermissionCheck.entries(store.permissionCheckSink)
        observation.settled = settled
        observation.completed = settled
        observation.endedCleanly = settled
        if driver.live || NativeToolEvalKeptStore.folder != nil { print(line(seen, caseID: evalCase.id, run: runIndex)) }
        return observation
    }
}
