import Foundation

struct NativeTaskOutcome: Codable, Equatable, Hashable, Sendable {
    enum Status: String, Codable, Equatable, Hashable, Sendable {
        case finished
        case partial
        case waiting
        case failed
        case canceled
    }

    let status: Status
    let summary: String
    let task: String
    let artifact: String?
    let sources: Int
    let receipts: [String]

    static let summaryCharacters = NativeResourcePolicy.summaryCharacters

    private enum CodingKeys: String, CodingKey {
        case status, summary, artifact, sources, receipts
        case task = "run"
    }

    init(status: Status, summary: String, task: String, artifact: String? = nil, sources: Int = 0,
         receipts: [String] = []) {
        self.status = status
        self.summary = String(summary.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.summaryCharacters))
        self.task = task
        self.artifact = artifact
        self.sources = sources
        self.receipts = receipts
    }

    var object: [String: Any] {
        var fields: [String: Any] = ["status": status.rawValue, "summary": summary, "run": task, "sources": sources,
                                     "receipts": receipts]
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

    static func status(effects: [String], undoneActions: Set<String>? = nil, stopped: Bool, notices: Bool) -> Status {
        let undone = undoneActions.map { !$0.isEmpty } ?? effects.contains { !finishedEffects.contains($0) }
        return stopped || (undoneActions == nil && notices) || undone ? .partial : .finished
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
