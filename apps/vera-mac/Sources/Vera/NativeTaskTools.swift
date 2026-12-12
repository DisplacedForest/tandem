import Foundation

enum NativeTaskTools {
    static let toolID = "background-research"
    static let toolName = "create_background_task"
    static let title = "Start work"
    static let onlyTheRequest = "Write only what the person asked for. Don't tell the work to ask, confirm or wait for approval. The app asks the person when the work reaches such a step."
    static let searchUnavailable = "Web search is not set up, so research can't run. Add a search URL in Settings, Search, and ask again. Writing a document still works."

    static func writtenInReply(_ arguments: [String: NativeJSONValue]) -> Bool {
        arguments["worker_type"] == .string("document") && arguments[placeKey] == .string(inReply)
    }

    static func createsDocument(_ arguments: [String: NativeJSONValue]) -> Bool {
        arguments["worker_type"] == .string("document") && arguments[placeKey] == .string(asDocument)
    }

    static func startsDocument(_ definition: NativeToolDefinition, _ arguments: [String: NativeJSONValue]) -> Bool {
        definition.id == toolID && definition.name == toolName && createsDocument(arguments)
    }

    static let placeKey = "asked_for_in"

    static func asked(inRequest request: String) -> String? {
        guard let data = request.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let objective = object["objective"] as? String else { return nil }
        let clean: (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var lines = [clean(objective)]
        if let length = (object["length"] as? String).map(clean), !length.isEmpty { lines.append("Length: " + length) }
        if let items = object["deliverables"] as? [String] { lines.append(contentsOf: items.map(clean)) }
        return clean(objective).isEmpty ? nil : lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }
    static let inReply = "reply"
    static let asDocument = "document"
    static let whereWritingGoes = "A written piece, such as a guide, plan, report or essay, goes to a document with worker_type document, unless the person asks for it in your reply, here or in chat. Then write it in your reply in full, at whatever length they asked for, and start nothing for it: once it's written in your reply, there is nothing left to start."
    static let placeDescription = "Where the person asked for the result. reply: they asked for it in your reply, here or in chat, at any length. document: they asked for a document, or didn't say where."
    static let missingPlace = "Say where the person asked for the result: reply or document."
    static let writeItHere = "Nothing was started. The person asked for this in your reply, so write it there now, in full, at the length they asked for."

    static let description = "Starts one piece of work that carries on while the conversation continues and posts its result in this conversation when it is ready. When to use: the person wants research across many sources gathered into a cited report, or a written document, such as a report, plan or guide, that the person wants created and saved in their Library. When not to use: a quick question you can answer from what you know or from one web_search call, so just answer it; reading one known page, which fetch_page does; something that should happen later or on a repeat, which schedule_task handles when it is offered; a piece the person asked for in your reply, here or in chat, which you write there at any length. " + whereWritingGoes + " Effects: saves and starts one new piece of work and changes nothing else; the app does not ask first. Inputs: worker_type research investigates a question from web sources and needs web search set up; worker_type document writes from the objective, which is the brief, and the deliverables, which are the facts, notes or requirements to include, and must be given in length how long the person said it should be, whenever they said; asked_for_in says where the person asked for the result, reply or document. Give a short title for the result. Returns message and started. Then reply with one short first-person sentence that says what you'll do in the person's terms, and end your turn. The result arrives by itself, so don't wait for it, don't say it's done, don't say where or how it will arrive, don't repeat its status on unrelated turns, and never show identifiers. If it says nothing was started, say so in one sentence and help as well as you can in the conversation."

    static let missingArguments = "Provide the kind of work and an objective."

    static let acknowledged = "Saved. Reply with one short first-person sentence saying what you'll do, then end your turn."
    static let startTheRest = "Saved. If the message asks for anything this call didn't start, start that now, and never start the same thing twice. Otherwise reply with one short first-person sentence saying what you'll do, then end your turn."

    static let generalWorkerType = "general"
    static let generalDescription = "Starts work while you keep the conversation available. Use worker_type general for every lookup or action the person requests, including a single service call, a quick web search, reading a file or changing a device. Use research for a multi-source cited report and document for a written piece to save. " + whereWritingGoes + " Answer directly only when no lookup or action is needed. Set asked_for_in to where the person asked for the result, reply or document. " + NativeCompanionReach.descriptionSentence + " Include the specific request, relevant prior facts and confirmed results in objective; this work cannot see the conversation. " + onlyTheRequest + " If a previous state is unknown, ask it to verify rather than guess. " + everythingNow + " " + inOrder + " A successful result means the work was saved and started, not completed. Once everything the message asks for has been handed off, give one short natural acknowledgment and end your turn. Results arrive automatically. Never expose internal identifiers, tool names or execution details. If it did not start, say so plainly."
    static let everythingNow = "Hand off everything the message asks for now, at the start of your reply: one call, or one call per separate request. There is no later turn. You can't start more once anything else has been looked up or done in this reply, or when the work's result comes in, so never say you'll do part of it afterwards."
    static let inOrder = "When one thing has to happen after another, put both in one piece of work, in order."
    static let laterRound = "Nothing was started. Work can only be started before anything else has been looked up or done in this reply. Tell the person plainly that this part wasn't started, and don't say you'll do it next."
    static let notStarted = "Nothing was started. Ask again in a moment."
    static let notStartedInTime = "Nothing was started, because it took too long. Tell the person plainly that it wasn't started."
    static let pausedReply = "I'm paused, so this wasn't started. Resume me and ask again."

    struct NotStarted: Error, Sendable {
        let message: String
    }

    static func enabledIDs(_ existing: Set<String>, hasEngine: Bool, hasRepository: Bool, general: Bool = false) -> Set<String> {
        let base = existing.subtracting([toolID])
        guard general || base.contains(NativeWebTools.researchToolID), hasEngine, hasRepository else { return base }
        return base.union([toolID])
    }

    static func definition(service: NativeTaskHandoffService, origin: NativeTaskOrigin,
                           profile: NativeTaskProfileBinding?,
                           searchAvailable: @escaping @Sendable () -> Bool = { NativeWebSearch.resolvedBase() != nil },
                           allowedWorkerTypes: @escaping @Sendable () -> Set<String> = { NativeResearchTaskRequest.chatWorkerTypes },
                           general: (@Sendable (_ assignment: String) async throws -> NativeResearchTaskRequest)? = nil,
                           refusals: (@Sendable () async throws -> NativeCarriedRefusals)? = nil,
                           onItsOwn: (@Sendable () async -> Bool)? = nil,
                           documents: (@Sendable () -> (outcome: NativeSpokenAskOutcome, why: NativeRuleWhy?))? = nil,
                           didSave: @escaping @Sendable (NativeTaskReference) async -> Void) -> NativeToolDefinition {
        let ledger = NativeTaskCallLedger()
        let budget = Duration.seconds(10)
        @Sendable func lookup(_ position: Int?) async -> NativeTaskReference?? {
            let seconds = Double(budget.components.seconds) + Double(budget.components.attoseconds) / 1e18
            do {
                let found = try await NativeInferenceDeadline.run(seconds: seconds) { try service.recorded(placed(position)) }
                return .some(found)
            } catch {
                return nil
            }
        }
        @Sendable func placed(_ position: Int?) -> NativeTaskOrigin {
            var placed = origin
            if general != nil, let position, position > 0 { placed.index = position }
            return placed
        }
        @Sendable func answer(_ reference: NativeTaskReference) -> NativeJSONValue {
            let message: String
            switch reference.deliveryState {
            case .accepted, .pending: message = general != nil ? startTheRest : acknowledged
            case .rejected: message = reference.lastDeliveryError ?? "This couldn't be started."
            }
            if reference.snapshot?.state == .completed {
                return .object(["message": .string("This message's result was already sent in this conversation. Say so in one short sentence."), "started": .bool(false)])
            }
            if reference.cancelRequested || reference.snapshot?.state == .canceled {
                return .object(["message": .string("This message's request was stopped earlier. Say so in one short sentence."), "started": .bool(false)])
            }
            if let state = reference.snapshot?.state, [.blocked, .needsDecision, .failed].contains(state) {
                return .object(["message": .string("This message's request is waiting on the person. Say so in one short sentence."), "started": .bool(false)])
            }
            if reference.deliveryState == .rejected {
                return .object(["error": .string(message), "started": .bool(false)])
            }
            return .object(["message": .string(message), "started": .bool(reference.deliveryState == .accepted)])
        }
        let kinds: [NativeJSONValue] = [.string("research"), .string("document")] + (general == nil ? [] : [.string(generalWorkerType)])
        var built = NativeToolDefinition(id: toolID, name: toolName, title: title,
            description: general == nil ? description : generalDescription,
            parameters: .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "required": .array([.string("worker_type"), .string("objective"), .string(placeKey)]),
                "properties": .object([
                    "worker_type": .object(["type": .string("string"), "minLength": .number(1), "enum": .array(kinds),
                                            "description": .string("The kind of work: research to investigate a question from web sources and deliver a cited report, or document to write a piece from the brief and inputs." + (general == nil ? "" : " general for anything else the person wants done that takes more than a reply."))]),
                    "title": .object(["type": .string("string"), "minLength": .number(1), "maxLength": .number(200),
                                      "description": .string("An optional short name for the result that says what it is, not the instruction, on one line of up to 200 characters.")]),
                    "length": .object(["type": .string("string"), "minLength": .number(0), "maxLength": .number(Double(NativeResourcePolicy.headingCharacters)),
                                       "description": .string("For a document, the length the person asked for, in their own words, such as \"one page\" or \"about 500 words\". Always pass it when the person said how long, including when the length is part of what they called it, such as \"a one-page guide\". Copy their wording. Leave it out only when they didn't say how long.")]),
                    "objective": .object(["type": .string("string"), "minLength": .number(1),
                                          "description": .string("For research, the question to investigate; for a document, the brief saying what to write. Any length that fits the total below.")]),
                    placeKey: .object(["type": .string("string"), "minLength": .number(1), "enum": .array([.string(inReply), .string(asDocument)]),
                                       "description": .string(placeDescription)]),
                    NativeOnItsOwn.argument: .object(["type": .string("boolean"), "description": .string(NativeOnItsOwn.description)]),
                    "deliverables": .object(["type": .string("array"),
                        "description": .string("For research, the things the report must cover; for a document, the facts, notes or requirements to include. Any number of items of any length, or none. The objective and all items together can be about \(NativeTaskInputSize.grouped(NativeResearchTaskRequest.inputBytes)) characters. Long material is condensed in steps so the work fits the model."),
                        "items": .object(["type": .string("string")])]),
                ]),
            ]), confirmation: .none, timeout: budget, effect: .read, isAvailable: { true }, execute: { arguments in
                let position = NativeToolCallContext.sameToolOrdinal
                if general != nil, position == nil { throw NativeToolError.failed(notStarted) }
                if let earlier = ledger.entry(arguments) {
                    guard let found = await lookup(earlier.position) else { throw NativeTaskUnconfirmed() }
                    if let existing = found {
                        NativeToolCallContext.repeats?.reuse(confirming: earlier.unconfirmed ? earlier.activity : nil)
                        ledger.record(arguments, position: earlier.position, unconfirmed: false, activity: earlier.activity)
                        await didSave(existing)
                        return answer(existing)
                    }
                    if earlier.unconfirmed { throw NativeTaskUnconfirmed() }
                }
                guard Set(arguments.keys).isSubset(of: ["worker_type", "title", "objective", "deliverables", "length", placeKey, NativeOnItsOwn.argument]),
                      case .string(let workerType) = arguments["worker_type"],
                      NativeResearchTaskRequest.chatWorkerTypes.contains(workerType) || (general != nil && workerType == generalWorkerType),
                      case .string(let objective) = arguments["objective"] else {
                    throw NativeToolError.invalidArguments(missingArguments)
                }
                guard case .string(let place) = arguments[placeKey], place == inReply || place == asDocument else {
                    throw NativeToolError.invalidArguments(missingPlace)
                }
                if writtenInReply(arguments) {
                    return .object(["message": .string(writeItHere), "started": .bool(false)])
                }
                if createsDocument(arguments), let documents {
                    let decided = documents()
                    try NativeRuleResolver.gate(live: decided.outcome.decision, planned: decided.outcome.decision, action: .documents,
                                                approved: NativeToolCallContext.confirmed ?? false, why: decided.why)
                }
                var request: NativeResearchTaskRequest
                if workerType == generalWorkerType, let general {
                    guard NativeToolCallContext.otherToolRan == false else {
                        return .object(["message": .string(laterRound), "started": .bool(false)])
                    }
                    guard allowedWorkerTypes().contains(workerType) else {
                        throw NativeToolError.failed("Nothing was started, because this message did not allow it.")
                    }
                    let assignment = objective.trimmingCharacters(in: .whitespacesAndNewlines)
                    do {
                        request = try await general(assignment)
                        if case .string(let title)? = arguments["title"] {
                            let titled = request.titled(title)
                            if ChatStore.fitsStore(titled, profile: profile) { request = titled }
                        }
                        if place == inReply { request = request.answeredInReply() }
                        try Task.checkCancellation()
                    } catch let refusal as NotStarted {
                        return .object(["message": .string(refusal.message), "started": .bool(false)])
                    }
                } else {
                    let values: [NativeJSONValue]
                    switch arguments["deliverables"] {
                    case .array(let given)?: values = given
                    case nil: values = []
                    default: throw NativeToolError.invalidArguments("The deliverables must be a list of text.")
                    }
                    var title: String?
                    if let raw = arguments["title"] {
                        guard case .string(let text) = raw else { throw NativeToolError.invalidArguments("The title must be text.") }
                        title = workerType == "document" ? NativeResearchTaskRequest.documentTitle(text, objective: objective) : Optional(text)
                    }
                    var length: String?
                    if let raw = arguments["length"] {
                        guard case .string(let text) = raw else { throw NativeToolError.invalidArguments("The length must be text.") }
                        length = text
                    }
                    let deliverables = try values.map { value -> String in
                        guard case .string(let text) = value else {
                            throw NativeToolError.invalidArguments("Each deliverable must be text.")
                        }
                        return text
                    }
                    guard allowedWorkerTypes().contains(workerType) else {
                        throw NativeToolError.failed("Nothing was started, because this message did not allow it.")
                    }
                    if workerType == "research", !searchAvailable() {
                        throw NativeToolError.failed(searchUnavailable)
                    }
                    request = try NativeResearchTaskRequest(objective: objective, deliverables: deliverables, workerType: workerType, title: title,
                                                            length: length)
                    if let refusals {
                        let whole = try request.ruling(out: try await refusals())
                        request = ChatStore.fitsStore(whole, profile: profile) ? whole : try request.ruling(out: .unread)
                    }
                }
                try Task.checkCancellation()
                let sized = await NativeModelContext.reported(profile)
                var from = placed(position)
                if arguments[NativeOnItsOwn.argument] == .bool(true), let onItsOwn, await onItsOwn() { from.onItsOwn = true }
                try Task.checkCancellation()
                let reference = try await service.submit(origin: from, request: request, profile: sized)
                ledger.recordIfAbsent(arguments, position: position, activity: NativeToolCallContext.activityID)
                await didSave(reference)
                return answer(reference)
            })
        built.settledAfterTimeout = { arguments, settled in
            let position = NativeToolCallContext.sameToolOrdinal
            if general != nil, position == nil { throw NativeToolError.failed(notStarted) }
            guard let recorded = await lookup(position) else {
                ledger.record(arguments, position: position, unconfirmed: true, activity: NativeToolCallContext.activityID)
                throw NativeTaskUnconfirmed()
            }
            if let recorded {
                ledger.record(arguments, position: position, unconfirmed: false, activity: NativeToolCallContext.activityID)
                await didSave(recorded)
                return answer(recorded)
            }
            guard let settled else {
                ledger.record(arguments, position: position, unconfirmed: true, activity: NativeToolCallContext.activityID)
                throw NativeTaskUnconfirmed()
            }
            if case .failure(let error) = settled, !(error is CancellationError) { throw error }
            return .object(["message": .string(notStartedInTime), "started": .bool(false)])
        }
        built.summary = summary
        if let documents {
            built.confirmationFor = { arguments in
                createsDocument(arguments) && documents().outcome.decision == .ask
            }
        }
        built.check = { arguments in
            guard case .string(let kind)? = arguments["worker_type"], case .string(let objective)? = arguments["objective"] else { return nil }
            if kind == generalWorkerType {
                guard !objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return NativeCompanionTaskPayload.emptyAssignment }
                return NativeCompanionTaskPayload.assignmentRefusal(objective)
            }
            var items: [String] = []
            if case .array(let values)? = arguments["deliverables"] {
                items = values.compactMap { value -> String? in if case .string(let text) = value { text } else { nil } }
            }
            var title: String?
            if case .string(let text)? = arguments["title"] { title = text }
            var length: String?
            if case .string(let text)? = arguments["length"] { length = text }
            do {
                _ = try NativeResearchTaskRequest(objective: objective, deliverables: items, workerType: kind, title: title, length: length)
                return nil
            } catch let refusal as NativeTaskError {
                return refusal.localizedDescription
            } catch {
                return nil
            }
        }
        return built
    }

    static func summary(_ arguments: [String: NativeJSONValue]) -> String? {
        guard case .string(let kind)? = arguments["worker_type"] else { return nil }
        var named: String?
        if case .string(let title)? = arguments["title"] { named = NativeToolRepair.quoted(title) }
        if named == nil, case .string(let objective)? = arguments["objective"] { named = NativeToolRepair.quoted(objective) }
        let lead: String
        switch kind {
        case "document": lead = "Write the document"
        case "research": lead = "Research"
        case generalWorkerType: lead = "Work on"
        default: return nil
        }
        return named.map { lead + " " + $0 } ?? lead
    }
}

final class NativeTaskCallLedger: @unchecked Sendable {
    struct Entry: Sendable {
        let position: Int?
        let unconfirmed: Bool
        let activity: String?
    }

    private let lock = NSLock()
    struct Key: Hashable, Sendable {
        let workerType: NativeJSONValue?
        let objective: String?
        let deliverables: [String]
    }

    private var entries: [Key: Entry] = [:]

    static func key(_ arguments: [String: NativeJSONValue]) -> Key {
        func trimmed(_ value: NativeJSONValue?) -> String? {
            guard case .string(let text)? = value else { return nil }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var deliverables: [String] = []
        if case .array(let items)? = arguments["deliverables"] { deliverables = items.compactMap { trimmed($0) } }
        return Key(workerType: arguments["worker_type"], objective: trimmed(arguments["objective"]), deliverables: deliverables)
    }

    func entry(_ arguments: [String: NativeJSONValue]) -> Entry? { lock.withLock { entries[Self.key(arguments)] } }

    func recordIfAbsent(_ arguments: [String: NativeJSONValue], position: Int?, activity: String?) {
        lock.withLock {
            let key = Self.key(arguments)
            if entries[key] == nil { entries[key] = Entry(position: position, unconfirmed: false, activity: activity) }
        }
    }

    func record(_ arguments: [String: NativeJSONValue], position: Int?, unconfirmed: Bool, activity: String?) {
        lock.withLock { entries[Self.key(arguments)] = Entry(position: position, unconfirmed: unconfirmed, activity: activity) }
    }
}

struct NativeTaskUnconfirmed: LocalizedError, Sendable {
    var errorDescription: String? {
        "This may have been saved and may already be running. Don't start it again."
    }
}
