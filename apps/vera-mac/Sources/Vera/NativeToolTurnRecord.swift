import Foundation

struct NativeToolTurnRecord: Equatable, Sendable {
    private(set) var changes: [String] = []
    private(set) var lookups: [String] = []
    private(set) var unsure: [String] = []

    mutating func ran(_ line: String, change: Bool) {
        if change {
            unsure.removeAll { $0 == line }
            if !changes.contains(line) { changes.append(line) }
        } else if !lookups.contains(line) {
            lookups.append(line)
        }
    }

    mutating func unsure(_ line: String) {
        guard !changes.contains(line), !unsure.contains(line) else { return }
        unsure.append(line)
    }
}

enum NativeUnfinishedReason: Equatable, Sendable {
    case tookTooLong
    case cutOff
    case serviceError
    case unreachable
    case contextChanged
    case unknown

    init(_ error: Error) {
        switch error {
        case NativeToolError.failed(NativeToolLoop.timedOutMessage):
            self = .tookTooLong
        case NativeToolError.failed(NativeToolLoop.unusableAnswerMessage), NativeToolError.failed(NativeToolLoop.incompleteAnswerMessage):
            self = .cutOff
        case NativeChatClient.ClientError.server(NativeToolLoop.contextChangedMessage):
            self = .contextChanged
        case NativeChatClient.ClientError.interrupted:
            self = .cutOff
        case is NativeChatClient.ClientError:
            self = .serviceError
        case let failure as URLError:
            self = failure.code == .timedOut ? .tookTooLong : .unreachable
        default:
            self = .unknown
        }
    }

    var sentence: String? {
        switch self {
        case .tookTooLong: return "It took too long, so I stopped."
        case .cutOff: return "The reply stopped before it was complete."
        case .serviceError: return "The service that writes my replies returned an error."
        case .unreachable: return "I couldn't reach the service that writes my replies."
        case .contextChanged: return NativeToolLoop.contextChangedMessage
        case .unknown: return nil
        }
    }
}
