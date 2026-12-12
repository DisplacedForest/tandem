import Foundation

struct NativeSpokenAskQuestion: Equatable, Hashable, Sendable {
    var id: String
    var action: NativeActionClass
    var description: String
    var askedAt: Date
    var messageID: String?
}

enum NativeSpokenAskCard {
    static let permitted: [NativeCardChoiceKind] = [.decline, .allowOnce]

    static func choices() -> [NativeCardChoice] {
        [NativeCardChoice(kind: .decline, title: "Decline"), NativeCardChoice(kind: .allowOnce, title: "Allow")]
    }

    static func subject(_ subject: NativeCardSubject) -> NativeCardSubject {
        var spoken = subject
        spoken.alwaysAsks = true
        spoken.scheduleInstructed = false
        spoken.spokenAsk = true
        return spoken
    }

    static func permits(_ kind: NativeCardChoiceKind) -> Bool {
        permitted.contains(kind)
    }

    static func typedYes(said: String, earlier: String?, pending: [NativeSpokenAskQuestion],
                         authorizer: NativeRequestAuthorizer) async throws -> NativeSpokenAskQuestion? {
        guard pending.count == 1, let question = pending.first else { return nil }
        guard !said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return try await authorizer.confirms(said: said, action: question.description, earlier: earlier) ? question : nil
    }
}
