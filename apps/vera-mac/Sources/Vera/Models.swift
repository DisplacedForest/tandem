import OSLog
import Foundation

enum MessageContentType: String {
    case text
    case pulseCard = "pulse_card"
    case deliveredResult = "delivered_result"
    case deliveredLine = "delivered_line"
    case runOrigin = "run_origin"
}

/// A chat message in the UI.
struct Message: Identifiable, Hashable {
    enum Role: String { case user, assistant }
    var id: UUID = UUID()
    var role: Role
    var text: String { didSet { spokenText = nil } }
    var createdAt: Date = Date()
    var state: MessageState = .complete
    var failure: String? = nil
    var modelID: String? = nil
    var ask: VeraAsk? = nil        // a structured question parsed out of an assistant reply
    var answered: Bool = false     // set once the user taps an answer
    var answerText: String? = nil  // the recorded selection (for recap display)
    var artifacts: [Artifact] = [] // Canvas artifacts parsed out of an assistant reply
    var attachments: [MessageAttachment] = []  // images/docs the user attached to this turn
    var pulse: PulseCard? = nil    // when set, render this turn as the rich Pulse briefing (continued in chat)
    var sources: [PulseSource] = []  // cited sources for this reply — drives the citation chips
    var toolActivities: [NativeToolActivity] = []
    var contentType: MessageContentType = .text
    var routeNote: MessageRouteNote? = nil
    var spokenText: String? = nil
    var displayBlocks: [NativeDisplayBlock] = []
    var delivery: NativeDeliveredMessage? = nil

    var nativeEnvelope: NativeMessageEnvelope {
        NativeMessageEnvelope(spokenText: spokenText ?? text, displayBlocks: displayBlocks)
    }

    var interruptionNote: String? {
        guard let failure else { return ReplyStatus.interrupted }
        let note = ReplyStatus.shown(failure)
        return note == ReplyStatus.unfinished && text.contains(NativeToolLoop.unfinishedLead) ? nil : note
    }

    /// Build an assistant message from raw reply text, splitting out artifacts then any `vera:ask` block.
    static func assistant(from raw: String, sources: [PulseSource] = []) -> Message {
        let (afterArtifacts, artifacts) = Artifact.parse(raw)
        let (clean, ask) = VeraAsk.parse(afterArtifacts)
        return Message(role: .assistant, text: clean, ask: ask, artifacts: artifacts, sources: sources)
    }
}

enum ReplyStatus {
    static let stopped = "You stopped this reply."
    static let afterAction = " An action already sent may have completed; check it before trying again."
    static let stoppedAfterAction = stopped + afterAction
    static let canceled = "Canceled."
    static let unfinished = "The reply didn't finish."
    static let interrupted = "The response was interrupted"
    static let earlier: [String: String] = ["Stopped.": stopped, "Stopped." + afterAction: stoppedAfterAction, NativeToolLoop.unfinishedLead: unfinished]

    static func shown(_ saved: String) -> String {
        let current = SavedWording.current(saved)
        return earlier[current] ?? current
    }

    static func stoppedByPerson(_ saved: String?) -> Bool {
        guard let saved else { return false }
        let note = shown(saved)
        return note == stopped || note == canceled
    }

    static let keyNotAccepted = "The saved model credential was not accepted. Check it in Settings."
    static let noUsageLeft = "The model provider has no usage left."
    static let turnedDown = "The model couldn't take this request."

    static func failed(_ error: Error) -> String {
        let line: String
        let kind: String
        if let client = error as? NativeChatClient.ClientError {
            switch client {
            case .server(let detail):
                return detail
            case .http(let status, _):
                line = forStatus(status)
                kind = "http \(status)"
            case .provider(_, let raw):
                if let status = NativeTransientFailure.providerCode(raw) {
                    line = forStatus(status)
                    kind = "provider \(status)"
                } else {
                    line = NativeTaskWorkerFailures.noAnswerTryLater
                    kind = "provider"
                }
            case .noUsableModels:
                line = turnedDown
                kind = "no usable models"
            case .invalidResponse, .malformedEvent, .interrupted:
                line = NativeTaskWorkerFailures.noAnswerTryLater
                kind = "connection"
            }
        } else if let lost = error as? URLError {
            line = NativeTaskWorkerFailures.noAnswerTryLater
            kind = "network \(lost.code.rawValue)"
        } else {
            return NativeTransientFailure.describe(error)
        }
        Logger(subsystem: Bundle.main.bundleIdentifier ?? "app", category: "replies")
            .error("reply_failed \(kind, privacy: .public) \(NativeTransientFailure.describe(error), privacy: .private)")
        return line
    }

    static func forStatus(_ status: Int) -> String {
        if status == 401 { return keyNotAccepted }
        if status == 402 { return noUsageLeft }
        if status == 408 || NativeTransientFailure.transientStatuses.contains(status) { return NativeTaskWorkerFailures.noAnswerTryLater }
        return turnedDown
    }

    static func chosenStop(_ saved: String?) -> Bool {
        stoppedByPerson(saved) || saved.map(shown) == stoppedAfterAction
    }

    static func started(_ message: Message) -> Bool {
        !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !message.displayBlocks.isEmpty
            || !message.toolActivities.isEmpty || !message.artifacts.isEmpty || !message.attachments.isEmpty
            || !message.sources.isEmpty || message.ask != nil
    }

    static func statusOnly(_ message: Message) -> Bool {
        message.role == .assistant && message.state == .interrupted && !started(message)
    }

    static func offersRetry(_ message: Message) -> Bool {
        guard message.state == .interrupted else { return false }
        return started(message) || !stoppedByPerson(message.failure)
    }
}

/// A conversation shown in the sidebar.
struct Conversation: Identifiable, Hashable {
    let id: String
    var title: String
    var messages: [Message]
    var createdAt: Date = Date()
    var updatedAt: Date
    var isPersisted: Bool = false
    var serverUpdatedAt: Int = 0
    var pinned: Bool = false
    var memoryExcluded: Bool = false
    var originType: String? = nil
    var originID: String? = nil
    var instructions: String? = nil
    var grounding: [String] = []
    var mode: NativeSessionMode = .chat
    var titleSource: ConversationTitleSource = .fallback
    var grants: [FolderGrant] = []
    var rules: NativeConversationRules = NativeConversationRules()
    var projectID: String? = nil
}

enum ConversationTitleSource: String, Codable, Sendable {
    case fallback, generated, user, kept
}
