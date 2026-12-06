import Foundation

struct NativeTaskBrief: Codable, Equatable, Hashable, Sendable {
    static let currentVersion = 1
    static let maximumRules = 64
    static let formats: Set<String> = ["report", "document"]

    struct Origin: Codable, Equatable, Hashable, Sendable {
        let conversationID: String
        let messageID: String?
        let mode: String
        let scheduleID: String?

        private enum CodingKeys: String, CodingKey {
            case mode
            case conversationID = "conversation_id"
            case messageID = "message_id"
            case scheduleID = "schedule_id"
        }
    }

    let version: Int
    let outcome: String
    let words: String?
    let exclusions: NativeCarriedRefusals?
    let origin: Origin
    let services: [String]?
    let rules: [String]
    let checks: [String]
    let format: String
    let prior: String?

    init(outcome: String, words: String?, exclusions: NativeCarriedRefusals?, origin: Origin, services: [String]? = nil,
         rules: [String] = [], checks: [String] = [], format: String, prior: String? = nil) {
        version = Self.currentVersion
        self.outcome = outcome.trimmingCharacters(in: .whitespacesAndNewlines)
        let typed = words?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.words = typed?.isEmpty == false ? typed : nil
        self.exclusions = exclusions
        self.origin = origin
        self.services = services
        self.rules = Array(rules.prefix(Self.maximumRules))
        self.checks = checks.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        self.format = format
        self.prior = prior
    }

    var valid: Bool {
        version == Self.currentVersion && !outcome.isEmpty && Self.formats.contains(format)
            && exclusions?.valid != false && rules.count <= Self.maximumRules
            && NativeRunOrigin.validSchedule(origin.scheduleID) && NativeCompanionTaskPayload.modes.contains(origin.mode)
            && !origin.conversationID.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case version, outcome, words, exclusions, origin, services, rules, checks, format, prior
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        outcome = try container.decode(String.self, forKey: .outcome)
        words = try container.decodeIfPresent(String.self, forKey: .words)
        exclusions = try container.decodeIfPresent(NativeCarriedRefusals.self, forKey: .exclusions)
        origin = try container.decode(Origin.self, forKey: .origin)
        services = try container.decodeIfPresent([String].self, forKey: .services)
        rules = try container.decodeIfPresent([String].self, forKey: .rules) ?? []
        checks = try container.decodeIfPresent([String].self, forKey: .checks) ?? []
        format = try container.decode(String.self, forKey: .format)
        prior = try container.decodeIfPresent(String.self, forKey: .prior)
        guard valid else { throw NativeTaskError.invalidRequest("The saved brief for this work isn't valid.") }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(outcome, forKey: .outcome)
        try container.encodeIfPresent(words, forKey: .words)
        try container.encodeIfPresent(exclusions, forKey: .exclusions)
        try container.encode(origin, forKey: .origin)
        try container.encodeIfPresent(services, forKey: .services)
        if !rules.isEmpty { try container.encode(rules, forKey: .rules) }
        if !checks.isEmpty { try container.encode(checks, forKey: .checks) }
        try container.encode(format, forKey: .format)
        try container.encodeIfPresent(prior, forKey: .prior)
    }

    func askedWords(_ dot: NativeCompanionTaskPayload?, typed: String? = nil) -> String? {
        if let words { return words }
        for candidate in [typed, dot?.said] {
            let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let text, !text.isEmpty { return text }
        }
        return nil
    }

    func ruledOut(_ dot: NativeCompanionTaskPayload?) -> [String] {
        (exclusions ?? dot?.refusals)?.items ?? []
    }

    func required(_ deliverables: [String]) -> [String] {
        checks + deliverables.filter { !checks.contains($0) }
    }

    static let wordsLead = "The person's request, in their own words. It's the whole request, including anything they added at the end:"
    static let ruledOutLead = "What they said not to do. None of this may happen in this work:"
    static let checksLead = "What they asked the result to include:"

    func section(_ dot: NativeCompanionTaskPayload?, deliverables: [String] = [], typed: String? = nil) -> String {
        var parts: [String] = []
        if let asked = askedWords(dot, typed: typed) { parts.append(Self.wordsLead + "\n" + CompanionTalkTools.quoted(asked)) }
        let excluded = ruledOut(dot)
        if !excluded.isEmpty { parts.append(Self.ruledOutLead + "\n" + excluded.map { "- " + CompanionTalkTools.quoted($0) }.joined(separator: "\n")) }
        let wanted = required(deliverables)
        if !wanted.isEmpty { parts.append(Self.checksLead + "\n" + wanted.map { "- " + CompanionTalkTools.quoted($0) }.joined(separator: "\n")) }
        return parts.isEmpty ? "" : "\n\n" + parts.joined(separator: "\n\n")
    }
}

struct NativeTaskOutcome: Codable, Equatable, Hashable, Sendable {
    enum Status: String, Codable, Equatable, Hashable, Sendable {
        case finished
        case partial
        case waiting
        case failed
        case canceled
    }

    struct Check: Codable, Equatable, Hashable, Sendable {
        let text: String
        let verified: Bool
    }

    let status: Status
    let summary: String
    let task: String
    let artifact: String?
    let sources: Int
    let receipts: [String]
    let checks: [Check]

    static let summaryCharacters = NativeResourcePolicy.summaryCharacters

    private enum CodingKeys: String, CodingKey {
        case status, summary, artifact, sources, receipts, checks
        case task = "run"
    }

    init(status: Status, summary: String, task: String, artifact: String? = nil, sources: Int = 0,
         receipts: [String] = [], checks: [String] = []) {
        self.status = status
        self.summary = String(summary.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.summaryCharacters))
        self.task = task
        self.artifact = artifact
        self.sources = sources
        self.receipts = receipts
        self.checks = checks.map { Check(text: $0, verified: false) }
    }

    var object: [String: Any] {
        var fields: [String: Any] = ["status": status.rawValue, "summary": summary, "run": task, "sources": sources,
                                     "receipts": receipts, "checks": checks.map { ["text": $0.text, "verified": $0.verified] }]
        if let artifact { fields["artifact"] = artifact }
        return fields
    }

    static func lead(_ report: String) -> String {
        let paragraph = report.components(separatedBy: "\n\n").first { block in
            let line = block.trimmingCharacters(in: .whitespacesAndNewlines)
            return !line.isEmpty && !line.hasPrefix("#")
        } ?? report
        return paragraph.replacingOccurrences(of: "\n", with: " ")
    }

    static let finishedEffects: Set<String> = ["done", "done, confirmed by you"]

    static func status(effects: [String], stopped: Bool, notices: Bool) -> Status {
        stopped || notices || effects.contains { !finishedEffects.contains($0) } ? .partial : .finished
    }

    static func restated(_ result: Data?, as status: Status) throws -> Data? {
        guard let result, var object = try JSONSerialization.jsonObject(with: result) as? [String: Any],
              var outcome = object["outcome"] as? [String: Any] else { return result }
        outcome["status"] = status.rawValue
        object["outcome"] = outcome
        return try NativeTaskStore.canonical(object, limit: .max)
    }

    static func shown(_ snapshot: NativeTaskSnapshot) -> Status {
        switch snapshot.state {
        case .completed:
            let saved = snapshot.result?.outcome?.status ?? .finished
            return saved == .finished && snapshot.result?.stop != nil ? .partial : saved
        case .needsDecision, .blocked: return .waiting
        case .canceled: return .canceled
        case .failed: return snapshot.result?.report.isEmpty == false ? .partial : .failed
        case .queued, .running, .paused, .unknown: return .waiting
        }
    }
}
