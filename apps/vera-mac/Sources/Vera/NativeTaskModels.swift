import Foundation
import CryptoKit

enum NativeTaskError: Error, LocalizedError, Equatable, Sendable {
    case invalidRequest(String)
    case invalidEngine
    case engineChanged
    case invalidResponse
    case persistenceUnavailable
    case replyStopped

    var errorDescription: String? {
        switch self {
        case .invalidRequest(let message): return message
        case .invalidEngine: return "Nothing is set to run this. Choose where work runs in Settings, Services."
        case .engineChanged: return "This was started while work ran somewhere else. Set Runs back in Settings, Services to carry on, or stop it."
        case .invalidResponse: return "The reply couldn't be read."
        case .persistenceUnavailable: return "The research request couldn't be saved locally."
        case .replyStopped: return "Nothing was started, because the person stopped this reply."
        }
    }
}

struct NativeTaskEngineIdentity: Codable, Equatable, Hashable, Sendable {
    let base: URL

    init(_ url: URL) throws {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil,
              parts.fragment == nil else { throw NativeTaskError.invalidEngine }
        parts.scheme = scheme
        parts.host = host
        if (scheme == "http" && parts.port == 80) || (scheme == "https" && parts.port == 443) {
            parts.port = nil
        }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        guard let normalized = parts.url else { throw NativeTaskError.invalidEngine }
        base = normalized
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        try self.init(container.decode(URL.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(base)
    }
}

enum NativeTaskInputSize {
    static func over(_ texts: [String], characters: Int, bytes: Int) -> (sent: String, allowed: String?)? {
        let count = texts.reduce(0) { $0 + $1.count }
        let size = (try? JSONSerialization.data(withJSONObject: texts))?.count ?? texts.reduce(0) { $0 + $1.utf8.count * 2 + 3 }
        guard count > characters || size > bytes else { return nil }
        var allowed = characters
        if size > bytes, size > 0 {
            let fitting = count * bytes / size
            allowed = min(characters, fitting >= 100 ? fitting / 100 * 100 : fitting)
        }
        return (grouped(count), allowed >= 1 && allowed < count ? grouped(allowed) : nil)
    }

    static func grouped(_ number: Int) -> String {
        var digits = String(number)
        var parts: [String] = []
        while digits.count > 3 {
            parts.insert(String(digits.suffix(3)), at: 0)
            digits = String(digits.dropLast(3))
        }
        return ([digits] + parts).joined(separator: ",")
    }
}

struct NativeResearchTaskRequest: Codable, Equatable, Hashable, Sendable {
    static let workerTypes: Set<String> = ["research", "document", "companion"]
    static let chatWorkerTypes: Set<String> = ["research", "document"]
    static var inputBytes: Int { NativeResourcePolicy.requestBytes }

    static func shortTitle(_ text: String) -> String? {
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        var words: [String] = []
        var length = 0
        for word in firstLine.split(separator: " ") {
            if length + word.count + (words.isEmpty ? 0 : 1) > NativeResourcePolicy.titleCharacters { break }
            words.append(String(word))
            length += word.count + 1
        }
        var derived = words.joined(separator: " ")
        while let last = derived.last, ".,;:!?".contains(last) { derived.removeLast() }
        if derived.isEmpty { derived = String(firstLine.prefix(NativeResourcePolicy.titleCharacters)).trimmingCharacters(in: .whitespaces) }
        return derived.isEmpty ? nil : derived
    }

    let objective: String
    let deliverables: [String]
    let workerType: String
    let title: String?
    let dot: NativeCompanionTaskPayload?
    let scheduleID: String?
    private(set) var length: String? = nil
    private(set) var refusals: NativeCarriedRefusals? = nil

    static func given(title: String?, objective: String) -> String? {
        guard let title else { return nil }
        let named = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let asked = objective.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !named.isEmpty && asked.hasPrefix(named) ? nil : title
    }

    static func documentTitle(_ title: String?, objective: String) -> String? {
        NativeDocumentWorker.requestedBullets(objective) == nil ? given(title: title, objective: objective) : title
    }

    func ruling(out refusals: NativeCarriedRefusals?) throws -> NativeResearchTaskRequest {
        guard let refusals else { return self }
        guard dot == nil, scheduleID == nil, refusals.valid else { throw NativeTaskError.invalidRequest("What the request ruled out isn't valid.") }
        var copy = self
        copy.refusals = refusals
        return copy
    }

    init(objective: String, deliverables: [String], workerType: String = "research", title: String? = nil,
         scheduleID: String? = nil, length: String? = nil) throws {
        let dot = workerType == "companion"
            ? try NativeCompanionTaskPayload(assignment: objective, mode: scheduleID == nil ? "manual" : "scheduled", scheduleID: scheduleID)
            : nil
        try self.init(validating: objective, deliverables: deliverables, workerType: workerType, title: title, dot: dot, scheduleID: scheduleID,
                      length: length)
    }

    init(dot: NativeCompanionTaskPayload, title: String? = nil) throws {
        try self.init(validating: dot.assignment, deliverables: [], workerType: "companion", title: title, dot: dot, scheduleID: dot.scheduleID)
    }

    static func sizeRefusal(objective: String, deliverables: [String], workerType: String) -> String? {
        guard workerType != "companion" else { return nil }
        let texts = [objective.trimmingCharacters(in: .whitespacesAndNewlines)]
            + deliverables.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let document = workerType == "document"
        guard let room = NativeTaskInputSize.over(texts, characters: inputBytes, bytes: inputBytes) else { return nil }
        guard let allowed = room.allowed else {
            return document
                ? "The brief and the things to include, written this way, take more room than one request can hold. Nothing was started. Use plainer text, or split this into more than one document."
                : "The question and the things to cover, written this way, take more room than one request can hold. Nothing was started. Use plainer text, or split this into more than one request."
        }
        return document
            ? "The brief and the things to include are \(room.sent) characters together, and one request can hold about \(allowed). Nothing was started. Split this into more than one document."
            : "The question and the things to cover are \(room.sent) characters together, and one request can hold about \(allowed). Nothing was started. Split this into more than one request."
    }

    private init(validating objective: String, deliverables: [String], workerType: String, title: String?,
                 dot: NativeCompanionTaskPayload?, scheduleID: String?, length: String? = nil, admitting: Bool = true) throws {
        let trimmed = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        guard NativeRunOrigin.validSchedule(scheduleID), dot.map({ $0.scheduleID == scheduleID }) ?? true else {
            throw NativeTaskError.invalidRequest("The schedule for this work isn't valid.")
        }
        guard Self.workerTypes.contains(workerType) else {
            throw NativeTaskError.invalidRequest("This must be research or a document.")
        }
        guard (workerType == "companion") == (dot != nil), dot.map({ $0.assignment == trimmed }) ?? true else {
            throw NativeTaskError.invalidRequest("This needs an assignment.")
        }
        let work = workerType == "document" ? "document brief" : workerType == "companion" ? "assignment" : "research objective"
        guard !trimmed.isEmpty else {
            throw NativeTaskError.invalidRequest("The \(work) is empty. Nothing was started.")
        }
        let items = deliverables.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if admitting, let refusal = Self.sizeRefusal(objective: trimmed, deliverables: items, workerType: workerType) {
            throw NativeTaskError.invalidRequest(refusal)
        }
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanTitle, !cleanTitle.isEmpty {
            let oneLine = admitting
                ? !cleanTitle.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) })
                : !cleanTitle.contains("\n") && !cleanTitle.contains("\r")
            guard cleanTitle.unicodeScalars.count <= 200, oneLine else {
                throw NativeTaskError.invalidRequest("The title must be one line of at most 200 characters.")
            }
            self.title = cleanTitle
        } else {
            self.title = nil
        }
        let cleanLength = length?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanLength, !cleanLength.isEmpty {
            let oneLine = admitting
                ? !cleanLength.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) })
                : !cleanLength.contains("\n") && !cleanLength.contains("\r")
            guard cleanLength.unicodeScalars.count <= NativeResourcePolicy.headingCharacters, oneLine else {
                throw NativeTaskError.invalidRequest("The length must be one line of at most \(NativeResourcePolicy.headingCharacters) characters.")
            }
            self.length = workerType == "document" ? cleanLength : nil
        }
        self.objective = trimmed
        self.deliverables = items
        self.workerType = workerType
        self.dot = dot
        self.scheduleID = scheduleID
    }

    var displayTitle: String { title ?? dot?.said.flatMap(Self.shortTitle) ?? Self.shortTitle(objective) ?? objective }

    var instructionTitle: String? {
        guard dot != nil, scheduleID == nil else { return nil }
        return Self.shortTitle(objective) ?? objective
    }

    func titled(_ given: String?) -> NativeResearchTaskRequest {
        guard let dot, let given else { return self }
        let line = given.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let cut = String(String.UnicodeScalarView(line.unicodeScalars.prefix(200)))
        return (try? NativeResearchTaskRequest(dot: dot, title: cut)) ?? self
    }

    func answeredInReply() -> NativeResearchTaskRequest {
        guard let dot else { return self }
        return (try? NativeResearchTaskRequest(dot: dot.answeringInReply(), title: title)) ?? self
    }

    private enum CodingKeys: String, CodingKey {
        case objective, deliverables, title, dot, refusals, length
        case workerType = "worker_type"
        case scheduleID = "schedule_id"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let dot = try container.decodeIfPresent(NativeCompanionTaskPayload.self, forKey: .dot)
        try self.init(validating: container.decode(String.self, forKey: .objective),
                      deliverables: container.decode([String].self, forKey: .deliverables),
                      workerType: container.decodeIfPresent(String.self, forKey: .workerType) ?? "research",
                      title: container.decodeIfPresent(String.self, forKey: .title),
                      dot: dot,
                      scheduleID: dot == nil ? container.decodeIfPresent(String.self, forKey: .scheduleID) : dot?.scheduleID,
                      length: container.decodeIfPresent(String.self, forKey: .length), admitting: false)
        if dot == nil { self = try ruling(out: container.decodeIfPresent(NativeCarriedRefusals.self, forKey: .refusals)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(objective, forKey: .objective)
        try container.encode(deliverables, forKey: .deliverables)
        if workerType != "research" { try container.encode(workerType, forKey: .workerType) }
        try container.encodeIfPresent(title, forKey: .title)
        try container.encodeIfPresent(dot, forKey: .dot)
        if dot == nil { try container.encodeIfPresent(scheduleID, forKey: .scheduleID) }
        try container.encodeIfPresent(refusals, forKey: .refusals)
        try container.encodeIfPresent(length, forKey: .length)
    }
}

struct NativeCompanionCarried: Codable, Equatable, Hashable, Sendable {
    static let noteLimit = 400
    static let titleLimit = 400
    static let sourceLimit = 40
    static let effectLimit = 32

    let request: String
    var note: String? = nil
    var sources: [NativeTaskSource] = []
    var done: [String] = []
    var unsure: [String] = []

    func holding(_ room: Int) -> NativeCompanionCarried {
        var kept = request
        while !kept.isEmpty, NativeActionDescription.literal(kept).utf8.count > room {
            let scalars = kept.unicodeScalars
            let share = scalars.count * max(0, room) / max(1, NativeActionDescription.literal(kept).utf8.count)
            kept = String(String.UnicodeScalarView(scalars.prefix(min(share, scalars.count - 1))))
        }
        return NativeCompanionCarried(request: kept, note: note, sources: sources, done: done, unsure: unsure)
    }

    func fitting(assignment: String) -> NativeCompanionCarried {
        holding(max(0, NativeCompanionTaskPayload.assignmentBytes - NativeActionDescription.literal(assignment).utf8.count
                    - 2 * NativeCompanionTaskPayload.carriedWordsReserveBytes))
    }

    func shortened(by bytes: Int) -> NativeCompanionCarried {
        holding(NativeActionDescription.literal(request).utf8.count - bytes)
    }

    var valid: Bool {
        let texts = sources.map(\.title) + sources.map(\.url)
        let short = (done + unsure + sources.map(\.title)).allSatisfy { $0.unicodeScalars.count <= Self.titleLimit }
        let counted = sources.count <= Self.sourceLimit && done.count <= Self.effectLimit && unsure.count <= Self.effectLimit
        let sized = (note?.unicodeScalars.count ?? 0) <= Self.noteLimit
        return short && counted && sized && texts.allSatisfy { $0.utf8.count <= 8192 }
    }
}

struct NativeCompanionTaskPayload: Codable, Equatable, Hashable, Sendable {
    static let modes: Set<String> = ["manual", "scheduled", "proactive"]
    static let payloadKeys: Set<String> = ["assignment", "mode", "goal", "connected_tool_ids", "native_binding", "schedule_id", "said", "carried", "refusals", "reads_message", "in_reply"]
    static var assignmentBytes: Int { NativeResourcePolicy.requestBytes }
    static let emptyAssignment = "The assignment is empty. Nothing was started."

    static func assignmentRefusal(_ assignment: String) -> String? {
        let cleanAssignment = assignment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let room = NativeTaskInputSize.over([cleanAssignment], characters: assignmentBytes, bytes: assignmentBytes) else { return nil }
        guard let allowed = room.allowed else {
            return "The assignment, written this way, takes more room than one request can hold. Nothing was started. Use plainer text, or split it into more than one request."
        }
        return "The assignment is \(room.sent) characters, and one request can hold about \(allowed). Nothing was started. Split it into more than one request."
    }

    static let carriedWordsReserveBytes = 32_768

    let assignment: String
    let mode: String
    let scheduleID: String?
    let said: String?
    let carried: NativeCompanionCarried?
    let refusals: NativeCarriedRefusals?
    let readsMessage: Bool
    private(set) var inReply = false
    private var savedGoal: NativeCarriedJSON? = nil
    private var savedTools: NativeCarriedJSON? = nil

    var origin: NativeRunOrigin { NativeRunOrigin(mode: mode, scheduleID: scheduleID) }

    var typedRequest: String { said ?? "" }

    func answeringInReply() -> NativeCompanionTaskPayload {
        var copy = self
        copy.inReply = true
        return copy
    }

    init(assignment: String, mode: String, scheduleID: String? = nil, said: String? = nil,
         carried: NativeCompanionCarried? = nil, refusals: NativeCarriedRefusals? = nil, readsMessage: Bool = false, admitting: Bool = true) throws {
        let cleanAssignment = assignment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanAssignment.isEmpty else {
            throw NativeTaskError.invalidRequest(Self.emptyAssignment)
        }
        if admitting, let refusal = Self.assignmentRefusal(cleanAssignment) {
            throw NativeTaskError.invalidRequest(refusal)
        }
        guard Self.modes.contains(mode) else {
            throw NativeTaskError.invalidRequest("This must start manually, on a schedule or on its own.")
        }
        guard NativeRunOrigin.validSchedule(scheduleID), scheduleID == nil || mode == "scheduled" else {
            throw NativeTaskError.invalidRequest("The schedule for this work isn't valid.")
        }
        guard carried?.valid != false, carried == nil || mode == "manual" else {
            throw NativeTaskError.invalidRequest("What was carried over isn't valid.")
        }
        guard refusals?.valid != false, refusals == nil || mode == "manual" else {
            throw NativeTaskError.invalidRequest("What the request ruled out isn't valid.")
        }
        self.refusals = refusals
        self.readsMessage = readsMessage && mode == "manual"
        self.carried = carried
        self.said = said
        self.assignment = cleanAssignment
        self.mode = mode
        self.scheduleID = scheduleID
    }

    enum CodingKeys: String, CodingKey {
        case assignment, mode, goal
        case savedTools = "connected_tool_ids"
        case scheduleID = "schedule_id"
        case said, carried, refusals
        case readsMessage = "reads_message"
        case inReply = "in_reply"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(assignment: container.decode(String.self, forKey: .assignment),
                      mode: container.decode(String.self, forKey: .mode),
                      scheduleID: container.decodeIfPresent(String.self, forKey: .scheduleID),
                      said: container.decodeIfPresent(String.self, forKey: .said),
                      carried: container.decodeIfPresent(NativeCompanionCarried.self, forKey: .carried),
                      refusals: container.decodeIfPresent(NativeCarriedRefusals.self, forKey: .refusals),
                      readsMessage: container.decodeIfPresent(Bool.self, forKey: .readsMessage) ?? false, admitting: false)
        savedGoal = NativeCarriedJSON.carried(container, .goal)
        savedTools = NativeCarriedJSON.carried(container, .savedTools)
        inReply = try container.decodeIfPresent(Bool.self, forKey: .inReply) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(assignment, forKey: .assignment)
        try container.encode(mode, forKey: .mode)
        try NativeCarriedJSON.carry(savedGoal, &container, .goal)
        try NativeCarriedJSON.carry(savedTools, &container, .savedTools)
        try container.encodeIfPresent(scheduleID, forKey: .scheduleID)
        try container.encodeIfPresent(said, forKey: .said)
        try container.encodeIfPresent(carried, forKey: .carried)
        try container.encodeIfPresent(refusals, forKey: .refusals)
        if readsMessage { try container.encode(true, forKey: .readsMessage) }
        if inReply { try container.encode(true, forKey: .inReply) }
    }
}

struct NativeCarriedRefusals: Codable, Equatable, Hashable, Sendable {
    static let itemBytes = 2_048
    static let unread = NativeCarriedRefusals(items: nil)

    let items: [String]?

    static func fits(_ items: [String]) -> Bool {
        items.count <= NativeRequestAuthorizer.refusalItemLimit && items.allSatisfy { !$0.isEmpty && $0.utf8.count <= itemBytes }
    }

    static func carrying(_ list: NativeRefusalList?) -> NativeCarriedRefusals {
        guard let list, list.source == .model, fits(list.items) else { return .unread }
        return NativeCarriedRefusals(items: list.items)
    }

    var valid: Bool { items.map(Self.fits) ?? true }
}

struct NativeCompanionWorkerBudget: Equatable, Sendable {
    let transcriptBytes: Int

    static let standard = NativeCompanionWorkerBudget(transcriptBytes: 524288)
}

struct NativeTaskResearchOptions: Sendable {
    let subquestions: Int
    let pagesPerQuestion: Int
    static let standard = NativeTaskResearchOptions(subquestions: 4, pagesPerQuestion: 2)
}

struct NativeResearchTaskPayload: Codable, Equatable, Hashable, Sendable {
    let query: String
    var deliverables: [String]
    let title: String?
    let useRAG: Bool
    let subquestions: Int
    let pagesPerQuestion: Int
    let nativeBinding: NativeTaskAdmissionBinding?
    let dot: NativeCompanionTaskPayload?
    let scheduleID: String?
    let refusals: NativeCarriedRefusals?
    var words: String? = nil
    var length: String? = nil

    init(request: NativeResearchTaskRequest, nativeBinding: NativeTaskAdmissionBinding? = nil,
         options: NativeTaskResearchOptions = .standard) {
        self.nativeBinding = nativeBinding
        scheduleID = request.scheduleID
        refusals = request.refusals
        if let dot = request.dot {
            query = dot.assignment
            deliverables = []
            title = nil
            useRAG = false
            subquestions = 0
            pagesPerQuestion = 0
            self.dot = dot
            return
        }
        query = request.objective
        deliverables = request.deliverables
        title = request.title
        length = request.length
        useRAG = false
        subquestions = options.subquestions
        pagesPerQuestion = options.pagesPerQuestion
        dot = nil
    }

    private enum CodingKeys: String, CodingKey {
        case query, deliverables, title, subquestions
        case pagesPerQuestion = "pages_per_q"
        case useRAG = "use_rag"
        case nativeBinding = "native_binding"
        case scheduleID = "schedule_id"
        case refusals, length
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        nativeBinding = try container.decodeIfPresent(NativeTaskAdmissionBinding.self, forKey: .nativeBinding)
        let probe = try decoder.container(keyedBy: NativeCompanionTaskPayload.CodingKeys.self)
        if !container.contains(.query), probe.contains(.assignment) {
            let dot = try NativeCompanionTaskPayload(from: decoder)
            query = dot.assignment
            deliverables = []
            title = nil
            useRAG = false
            subquestions = 0
            pagesPerQuestion = 0
            self.dot = dot
            scheduleID = dot.scheduleID
            refusals = nil
            return
        }
        scheduleID = try container.decodeIfPresent(String.self, forKey: .scheduleID)
        guard NativeRunOrigin.validSchedule(scheduleID) else {
            throw NativeTaskError.invalidRequest("The schedule for this work isn't valid.")
        }
        refusals = try container.decodeIfPresent(NativeCarriedRefusals.self, forKey: .refusals)
        guard refusals?.valid != false else { throw NativeTaskError.invalidRequest("What the request ruled out isn't valid.") }
        query = try container.decode(String.self, forKey: .query)
        deliverables = try container.decodeIfPresent([String].self, forKey: .deliverables) ?? []
        title = try container.decodeIfPresent(String.self, forKey: .title)
        length = try container.decodeIfPresent(String.self, forKey: .length)
        useRAG = try container.decodeIfPresent(Bool.self, forKey: .useRAG) ?? true
        subquestions = try container.decodeIfPresent(Int.self, forKey: .subquestions) ?? 4
        pagesPerQuestion = try container.decodeIfPresent(Int.self, forKey: .pagesPerQuestion) ?? 2
        dot = nil
    }

    func encode(to encoder: Encoder) throws {
        if let dot {
            try dot.encode(to: encoder)
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(nativeBinding, forKey: .nativeBinding)
            return
        }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(query, forKey: .query)
        try container.encode(deliverables, forKey: .deliverables)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encode(useRAG, forKey: .useRAG)
        try container.encode(subquestions, forKey: .subquestions)
        try container.encode(pagesPerQuestion, forKey: .pagesPerQuestion)
        try container.encodeIfPresent(nativeBinding, forKey: .nativeBinding)
        try container.encodeIfPresent(scheduleID, forKey: .scheduleID)
        try container.encodeIfPresent(refusals, forKey: .refusals)
        try container.encodeIfPresent(length, forKey: .length)
    }
}

struct NativeTaskCreateRequest: Codable, Equatable, Hashable, Sendable {
    let workerType: String
    let payload: NativeResearchTaskPayload
    let idempotencyKey: String

    init(request: NativeResearchTaskRequest, idempotencyKey: UUID,
         nativeBinding: NativeTaskAdmissionBinding? = nil, options: NativeTaskResearchOptions = .standard) {
        workerType = request.workerType
        payload = NativeResearchTaskPayload(request: request, nativeBinding: nativeBinding, options: options)
        self.idempotencyKey = idempotencyKey.uuidString
    }

    private enum CodingKeys: String, CodingKey {
        case payload
        case workerType = "worker_type"
        case idempotencyKey = "idempotency_key"
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}

struct NativeTaskAdmissionBinding: Codable, Equatable, Hashable, Sendable {
    let id: String
    let admissionBase: URL
    let enrollmentDigest: String
    var outputTokens: Int? = nil
    var reasoning: Bool? = nil
    var contextTokens: Int? = nil

    private enum CodingKeys: String, CodingKey {
        case id, reasoning
        case admissionBase = "admission_base"
        case enrollmentDigest = "enrollment_digest"
        case outputTokens = "output_tokens"
        case contextTokens = "context_tokens"
    }
}

struct NativeTaskGenerationLimits: Codable, Equatable, Hashable, Sendable {
    let maximumRequests: Int
    let maximumInputBytes: Int
    let maximumOutputTokens: Int

    init(maximumRequests: Int = 14, maximumInputBytes: Int = 65536,
         maximumOutputTokens: Int = 1024) throws {
        guard (1...16).contains(maximumRequests), (1...262144).contains(maximumInputBytes),
              (1...8192).contains(maximumOutputTokens) else {
            throw NativeTaskError.invalidRequest("Those generation settings are out of range.")
        }
        self.maximumRequests = maximumRequests
        self.maximumInputBytes = maximumInputBytes
        self.maximumOutputTokens = maximumOutputTokens
    }

    private enum CodingKeys: String, CodingKey {
        case maximumRequests, maximumInputBytes, maximumOutputTokens
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(maximumRequests: container.decode(Int.self, forKey: .maximumRequests),
                      maximumInputBytes: container.decode(Int.self, forKey: .maximumInputBytes),
                      maximumOutputTokens: container.decode(Int.self, forKey: .maximumOutputTokens))
    }

}

struct NativeTaskProfileBinding: Codable, Equatable, Hashable, Sendable {
    let id: String
    let profileID: String
    let provider: NativeTaskEngineIdentity
    let savedModel: String
    let executionModel: String
    let limits: NativeTaskGenerationLimits
    let requiresCredential: Bool
    var reasoning: Bool? = nil
    var outputLimit: Int? = nil
    var contextTokens: Int? = nil

    init(id: String, profileID: String, provider: NativeTaskEngineIdentity, savedModel: String,
         executionModel: String, limits: NativeTaskGenerationLimits, requiresCredential: Bool = false, reasoning: Bool? = nil,
         outputLimit: Int? = nil, contextTokens: Int? = nil) {
        self.id = id
        self.profileID = profileID
        self.provider = provider
        self.savedModel = savedModel
        self.executionModel = executionModel
        self.limits = limits
        self.requiresCredential = requiresCredential
        self.reasoning = reasoning
        self.outputLimit = outputLimit
        self.contextTokens = contextTokens
    }
}

struct NativeTaskOrigin: Codable, Equatable, Hashable, Sendable {
    let conversationID: String
    let userMessageID: UUID
    let assistantMessageID: UUID
    var index: Int? = nil
    var onItsOwn: Bool? = nil
}

enum NativeTaskDeliveryState: String, Codable, Equatable, Hashable, Sendable {
    case pending, accepted, rejected
}

struct NativeTaskReference: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: UUID
    let origin: NativeTaskOrigin
    let engine: NativeTaskEngineIdentity
    let request: NativeResearchTaskRequest
    let createRequest: NativeTaskCreateRequest
    let body: Data
    let profile: NativeTaskProfileBinding?
    var remoteTaskID: String?
    var deliveryState: NativeTaskDeliveryState
    var cancelRequested: Bool
    var cancelDelivered: Bool
    var lastDeliveryError: String?
    var snapshot: NativeTaskSnapshot?
    var replacedBy: UUID? = nil
    var pendingChange: NativeTaskPendingChange? = nil
    var asked: String? = nil

    private enum CodingKeys: String, CodingKey {
        case id, origin, engine, request, createRequest, body, profile, remoteTaskID, deliveryState, cancelRequested, cancelDelivered
        case lastDeliveryError, snapshot, replacedBy, pendingChange
    }
}

struct NativeTaskPendingChange: Codable, Equatable, Hashable, Sendable {
    let work: String
    let said: String
    let origin: NativeTaskOrigin
    var refusals: NativeCarriedRefusals? = nil
}

enum NativeTaskState: String, Codable, Equatable, Hashable, Sendable {
    case queued, running, blocked, completed, failed, canceled, paused, unknown
    case needsDecision = "needs_decision"

    init(from decoder: Decoder) throws {
        self = NativeTaskState(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }

    var isTerminal: Bool { [.completed, .failed, .canceled].contains(self) }
}

struct NativeTaskSource: Codable, Equatable, Hashable, Sendable {
    let n: Int
    let title: String
    let url: String
    var read: Bool? = nil
}

struct NativeTaskDecision: Codable, Equatable, Hashable, Sendable {
    let id: String
    let prompt: String
    let choices: [String]
    var digest: String? = nil
    var details: String? = nil
    var covers: String? = nil
    var never: String? = nil
    var service: NativeServiceTool? = nil
    var notice: String? = nil
    var arguments: String? = nil

    var called: [String: NativeJSONValue]? {
        guard let arguments, let data = arguments.data(using: .utf8) else { return nil }
        return try? NativeJSONValue.piRead(data).piObject
    }

    func accepts(_ choice: String) -> Bool {
        let parts = NativeCardChoices.split(choice)
        guard choices.contains(parts.choice) else { return false }
        if parts.choice == NativeCardChoices.serviceWhen {
            guard let free = NativeCardChoices.whenFree(choice), let called else { return false }
            return NativeCardChoices.freeable(free, of: called)
        }
        guard parts.choice == NativeCardChoices.serviceAlways else { return true }
        return service.map { ServiceAllowConfirm.tool($0).accepts(parts.confirmed) } ?? false
    }
}

struct NativeRunStep: Codable, Equatable, Hashable, Sendable {
    var tool: String
    var line: String
    var service: String? = nil
    var subject: String? = nil
    var call: String? = nil

    var isCommand: Bool { tool == NativeCommandTools.toolID }
    var shown: String { subject.map { line + " \"" + $0 + "\"" } ?? line }

    static func made(_ definition: NativeToolDefinition, _ arguments: [String: NativeJSONValue]) -> NativeRunStep {
        let call = fingerprint(arguments)
        if definition.id == NativeCommandTools.toolID, case .string(let command)? = arguments["command"] {
            let line = command.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            let limit = NativeResourcePolicy.companionLabelScalars
            let shown = line.unicodeScalars.count > limit ? NativeCompanionWorker.cut(line, scalars: limit - 3) + "..." : line
            return NativeRunStep(tool: definition.id, line: shown, call: call)
        }
        var base = definition.title
        if let service = definition.serviceName, let split = definition.title.range(of: ": ") {
            base = RuleRows.readableTool(String(definition.title[split.upperBound...]), service: service)
        }
        return NativeRunStep(tool: definition.id, line: base, service: definition.serviceName,
                             subject: NativeCompanionWorker.subject(arguments) ?? soleText(arguments), call: call)
    }

    static func soleText(_ arguments: [String: NativeJSONValue]) -> String? {
        guard arguments.count == 1, case .string(let value)? = arguments.values.first else { return nil }
        return NativeCompanionWorker.subject(["text": .string(value)])
    }

    static func fingerprint(_ arguments: [String: NativeJSONValue]) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(NativeJSONValue.object(arguments))).map { String(piHash($0).prefix(16)) }
    }
}

struct NativeTaskCheckpoint: Codable, Equatable, Hashable, Sendable {
    let phase: String?
    let nextQuery: Int
    let sources: [NativeTaskSource]
    let outline: [NativeDocumentSection]
    let drafts: [String]
    let revisions: [String]
    let nativeUnavailable: String?
    var nativeWait: NativeTaskExecutorUnavailable.Cause? = nil
    let failureReason: String?
    var effects: [NativeCompanionEffectNote] = []
    var pending: NativeCompanionPending? = nil
    var note: NativeTaskNote? = nil
    var shrinkStep: String? = nil
    var steps: [NativeRunStep] = []
    var reaskReason: String? = nil
    var splitting: Bool? = nil
    var unrevised: [Int] = []
    var oversize: [Int]? = nil
    var rewrite: [Int]? = nil
    var name: String? = nil
    var named: Bool? = nil

    private enum CodingKeys: String, CodingKey {
        case phase, sources, outline, drafts, revisions, effects, pending, note, unrevised, oversize, splitting, rewrite, steps
        case name = "document_name"
        case named = "document_named"
        case shrinkStep = "shrink_step"
        case reaskReason = "reask_reason"
        case nativeUnavailable = "native_unavailable"
        case nativeWait = "native_wait"
        case failureReason = "failure_reason"
        case nextQuery = "next_query"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        phase = try container.decodeIfPresent(String.self, forKey: .phase)
        nextQuery = try container.decodeIfPresent(Int.self, forKey: .nextQuery) ?? 0
        sources = try container.decodeIfPresent([NativeTaskSource].self, forKey: .sources) ?? []
        outline = try container.decodeIfPresent([NativeDocumentSection].self, forKey: .outline) ?? []
        drafts = try container.decodeIfPresent([String].self, forKey: .drafts) ?? []
        revisions = try container.decodeIfPresent([String].self, forKey: .revisions) ?? []
        unrevised = try container.decodeIfPresent([Int].self, forKey: .unrevised) ?? []
        oversize = try container.decodeIfPresent([Int].self, forKey: .oversize)
        rewrite = try? container.decodeIfPresent([Int].self, forKey: .rewrite)
        nativeUnavailable = try container.decodeIfPresent(String.self, forKey: .nativeUnavailable)
        nativeWait = try? container.decodeIfPresent(NativeTaskExecutorUnavailable.Cause.self, forKey: .nativeWait)
        failureReason = try container.decodeIfPresent(String.self, forKey: .failureReason)
        effects = (try? container.decodeIfPresent([NativeCompanionEffectNote].self, forKey: .effects)) ?? []
        pending = try? container.decodeIfPresent(NativeCompanionPending.self, forKey: .pending)
        note = try? container.decodeIfPresent(NativeTaskNote.self, forKey: .note)
        shrinkStep = try? container.decodeIfPresent(String.self, forKey: .shrinkStep)
        reaskReason = try? container.decodeIfPresent(String.self, forKey: .reaskReason)
        splitting = try? container.decodeIfPresent(Bool.self, forKey: .splitting)
        steps = (try? container.decodeIfPresent([NativeRunStep].self, forKey: .steps)) ?? []
        name = try? container.decodeIfPresent(String.self, forKey: .name)
        named = try? container.decodeIfPresent(Bool.self, forKey: .named)
    }

    var unconfirmedEffects: [String] {
        var titles = effects.filter { $0.outcome == "unconfirmed" }.map(\.title)
        if let pending, pending.kind == "reconcile", let title = pending.title, !titles.contains(title) { titles.append(title) }
        return titles
    }
}

struct NativeResearchTaskResult: Codable, Equatable, Hashable, Sendable {
    let kind: String
    let query: String
    let report: String
    let sources: [NativeTaskSource]
    var title: String? = nil
    var summary: String? = nil
    var shape: String? = nil
    var why: NativeRuleWhy? = nil
    var stop: NativeTaskStop? = nil
    var keep: Bool? = nil
    var weatherResult: String? = nil
    var leftUndone: Bool? = nil
    var usedNoTool: Bool? = nil
}

struct NativeTaskStop: Codable, Equatable, Hashable, Sendable {
    static let left = "left"
    static let declined = "declined"
    static let unconfirmed = "unconfirmed"
    static let reasons: Set<String> = [left, declined, unconfirmed]
    static let stepScalars = NativeResourcePolicy.companionStepScalars

    let reason: String
    let step: String
    var earlier: String? = nil

    var drawable: Bool {
        Self.reasons.contains(reason) && !step.isEmpty && step.unicodeScalars.count <= Self.stepScalars
    }
}

struct NativeTaskSnapshot: Codable, Equatable, Hashable, Sendable {
    let id: String
    let workerType: String
    let payload: NativeResearchTaskPayload
    let state: NativeTaskState
    let checkpoint: NativeTaskCheckpoint
    let result: NativeResearchTaskResult?
    let decision: NativeTaskDecision?
    let cancelRequested: Bool
    let generation: Int
    let updatedAt: Double
    var pauseRequested: Bool? = nil

    var held: Bool { state == .paused || pauseRequested == true }

    private enum CodingKeys: String, CodingKey {
        case id, payload, state, checkpoint, result, decision, generation
        case workerType = "worker_type"
        case cancelRequested = "cancel_requested"
        case updatedAt = "updated_at"
        case pauseRequested = "pause_requested"
    }
}

func nativeTaskDigest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func nativeTaskEncoded<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(value)
}
