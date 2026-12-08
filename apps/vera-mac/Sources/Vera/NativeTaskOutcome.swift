import Foundation

enum NativeTaskOutcome: Equatable, Sendable {
    case finished
    case replied
    case partial
    case waiting
    case failed
    case canceled

    static func shown(_ snapshot: NativeTaskSnapshot) -> NativeTaskOutcome {
        switch snapshot.state {
        case .completed:
            if snapshot.result?.leftUndone == true || snapshot.result?.stop != nil { return .partial }
            return snapshot.result?.usedNoTool == true ? .replied : .finished
        case .needsDecision, .blocked: return .waiting
        case .canceled: return .canceled
        case .failed: return snapshot.result?.report.isEmpty == false ? .partial : .failed
        case .queued, .running, .paused, .unknown: return .waiting
        }
    }
}
