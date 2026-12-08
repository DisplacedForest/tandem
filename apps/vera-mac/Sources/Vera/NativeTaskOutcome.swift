import Foundation

enum NativeTaskOutcome: Equatable, Sendable {
    case finished
    case partial
    case waiting
    case failed
    case canceled

    static func shown(_ snapshot: NativeTaskSnapshot) -> NativeTaskOutcome {
        switch snapshot.state {
        case .completed: return snapshot.result?.leftUndone == true || snapshot.result?.stop != nil ? .partial : .finished
        case .needsDecision, .blocked: return .waiting
        case .canceled: return .canceled
        case .failed: return snapshot.result?.report.isEmpty == false ? .partial : .failed
        case .queued, .running, .paused, .unknown: return .waiting
        }
    }
}
