import Foundation

struct NativeToolTurnRecord: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let id: String
        let line: String
    }

    struct CallEntry: Equatable, Sendable {
        let name: String
        let arguments: String
        let line: String
        let unknown: Bool
        let writtenWrong: Bool

        init(_ call: NativeChatToolCall, _ line: String, unknown: Bool = false, writtenWrong: Bool = false) {
            name = call.name
            let parsed = try? NativeJSONValue(any: JSONSerialization.jsonObject(with: Data(call.arguments.utf8), options: .fragmentsAllowed))
            arguments = parsed.map(NativeEffectProposal.canonicalArguments) ?? call.arguments
            self.line = line
            self.unknown = unknown
            self.writtenWrong = writtenWrong
        }
    }

    private(set) var changed: [Entry] = []
    private(set) var looked: [Entry] = []
    private(set) var unsureOf: [Entry] = []
    private(set) var performed: [CallEntry] = []
    private(set) var missed: [CallEntry] = []

    var did: [String] { performed.map(\.line) }
    var notDone: [String] { missed.filter { !$0.writtenWrong }.map(\.line) }
    var writtenWrong: [String] { missed.filter(\.writtenWrong).map(\.line) }

    var changes: [String] { Self.collapsed(changed).map(Self.counted) }
    var lookups: [String] { Self.collapsed(looked).map(Self.counted) }
    var unsure: [String] { Self.collapsed(unsureOf).map(Self.counted) }
    var changeLines: [(line: String, count: Int)] { Self.collapsed(changed) }
    var lookupLines: [(line: String, count: Int)] { Self.collapsed(looked) }
    var unsureLines: [(line: String, count: Int)] { Self.collapsed(unsureOf) }

    static func counted(_ item: (line: String, count: Int)) -> String {
        item.count > 1 ? item.line + " (\(item.count) times)" : item.line
    }

    mutating func ran(_ id: String, _ line: String, change: Bool) {
        unsureOf.removeAll { $0.id == id }
        if change {
            changed.removeAll { $0.id == id }
            changed.append(Entry(id: id, line: line))
        } else {
            looked.removeAll { $0.id == id }
            looked.append(Entry(id: id, line: line))
        }
    }

    mutating func unsure(_ id: String, _ line: String) {
        guard !changed.contains(where: { $0.id == id }), !unsureOf.contains(where: { $0.id == id }) else { return }
        unsureOf.append(Entry(id: id, line: line))
    }

    mutating func did(_ call: NativeChatToolCall, _ line: String) {
        recovered(call)
        performed.append(CallEntry(call, line))
    }

    mutating func miss(_ call: NativeChatToolCall, _ line: String, unknown: Bool, writtenWrong: Bool = false) {
        let entry = CallEntry(call, line, unknown: unknown, writtenWrong: writtenWrong)
        guard !missed.contains(where: { $0.name == entry.name && $0.arguments == entry.arguments }) else { return }
        missed.append(entry)
    }

    mutating func recovered(_ call: NativeChatToolCall) {
        let entry = CallEntry(call, "")
        missed.removeAll { $0.arguments == entry.arguments && ($0.name == entry.name || $0.unknown) }
    }

    static func makesChange(_ definition: NativeToolDefinition) -> Bool {
        definition.effect == .write || definition.id == NativeTaskTools.toolID
    }

    static func madeChange(_ definition: NativeToolDefinition, _ value: NativeJSONValue) -> Bool {
        guard makesChange(definition) else { return false }
        if definition.id == NativeCompanionProfileTools.toolID, case .object(let told) = value, told["changed"] == .bool(false) { return false }
        guard definition.id == NativeTaskTools.toolID, case .object(let fields) = value, fields["started"] == .bool(false) else { return true }
        return fields["message"] == .string(NativeTaskTools.acknowledged) || fields["message"] == .string(NativeTaskTools.startTheRest)
    }

    static func shown(_ definition: NativeToolDefinition, _ arguments: [String: NativeJSONValue]) -> String {
        if let service = definition.serviceName {
            return (makesChange(definition) ? "A change through " : "A lookup in ") + service
        }
        switch definition.id {
        case NativeFolderTools.toolID:
            return NativeActionDescription.describe(definition, arguments: arguments)
        case NativeTaskTools.toolID, NativeWebTools.searchToolID, NativeWebTools.fetchToolID, NativeWebTools.researchToolID:
            return NativeActionDescription.builtIn(definition, arguments) ?? definition.title
        default:
            return definition.title
        }
    }

    private static func collapsed(_ entries: [Entry]) -> [(line: String, count: Int)] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for entry in entries {
            if counts[entry.line] == nil { order.append(entry.line) }
            counts[entry.line, default: 0] += 1
        }
        return order.map { ($0, counts[$0] ?? 1) }
    }
}

enum NativeUnfinishedReason: Equatable, Sendable {
    case tookTooLong
    case cutOff
    case serviceError
    case unreachable
    case contextChanged
    case rulesUnavailable
    case rulesTooLarge
    case unknown

    init(_ error: Error) {
        switch error {
        case NativeToolError.failed(NativeToolLoop.timedOutMessage):
            self = .tookTooLong
        case NativeToolError.failed(NativeToolLoop.unusableAnswerMessage), NativeToolError.failed(NativeToolLoop.incompleteAnswerMessage):
            self = .cutOff
        case NativeChatClient.ClientError.server(NativeToolLoop.contextChangedMessage):
            self = .contextChanged
        case NativeChatClient.ClientError.server(NativeRulePrompt.unavailableMessage):
            self = .rulesUnavailable
        case NativeChatClient.ClientError.server(NativeRulePrompt.tooLargeMessage):
            self = .rulesTooLarge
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
        case .serviceError: return "The model returned an error."
        case .unreachable: return "I couldn't reach the model."
        case .contextChanged: return NativeToolLoop.contextChangedMessage
        case .rulesUnavailable: return NativeRulePrompt.unavailableMessage
        case .rulesTooLarge: return NativeRulePrompt.tooLargeMessage
        case .unknown: return nil
        }
    }
}
