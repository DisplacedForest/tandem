import Foundation

@MainActor
enum StoppedReplyStatusSelftest {
    static let statuses: [String] = [
        ReplyStatus.stopped, ReplyStatus.stoppedAfterAction, ReplyStatus.canceled, ReplyStatus.unfinished, ReplyStatus.interrupted,
        NativeTaskTranscript.unfinishedRequest, NativeTaskTranscript.stoppedRequest, NativeTaskTranscript.workingRequest,
        NativeRefusalList.tooLongNote, CompanionHoldCopy.changedWorkCouldNotStart,
    ]

    static func run() throws {
        try wording()
        try statusOnlyAndPlainFailure()
        try retry()
        try request()
    }

    static func firstPerson(_ line: String) -> Bool {
        let tokens = line.replacingOccurrences(of: "\u{2019}", with: "'")
            .components(separatedBy: CharacterSet.letters.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
        return tokens.contains { token in
            token == "I" || ["i'm", "i'll", "i'd", "i've", "me", "my"].contains(token.lowercased())
        }
    }

    static func wording() throws {
        let require = NativeTaskFixture.require
        try require(firstPerson("I couldn't finish my reply.") && firstPerson("Ask me for it again.") && !firstPerson("It is mine to keep."),
                    "The first-person check finds the words it looks for")
        for status in statuses {
            try require(!firstPerson(status), "A stopped or failed reply's status is not first person: \(status)")
        }
        try require(ReplyStatus.shown("Stopped.") == ReplyStatus.stopped
                    && ReplyStatus.shown("Stopped. An action already sent may have completed; check it before trying again.") == ReplyStatus.stoppedAfterAction,
                    "A reply saved with an earlier stop line shows the new one")
        try require(ReplyStatus.stoppedAfterAction.hasPrefix(ReplyStatus.stopped), "The action warning still says the person stopped the reply")
        try require(ReplyStatus.shown(NativeToolLoop.unfinishedLead) == ReplyStatus.unfinished
                    && ReplyStatus.shown("This answer is unfinished. You can ask a follow-up or retry the answer.") == ReplyStatus.unfinished,
                    "A reply saved with an earlier unfinished line shows the plain status")
        let partial = Message(role: .assistant, text: NativeToolLoop.unfinishedLead + "\n\nPart of a made-up summary.", state: .interrupted, failure: ReplyStatus.unfinished)
        try require(partial.interruptionNote == nil, "The unfinished status is not shown twice under a reply that already says so")
        let plainPartial = Message(role: .assistant, text: "Part of a made-up summary.", state: .interrupted, failure: ReplyStatus.unfinished)
        try require(plainPartial.interruptionNote == ReplyStatus.unfinished, "The unfinished status shows under a partial reply")
        let noAnswer = Message(role: .assistant, text: "", state: .interrupted, failure: NativeTaskWorkerFailures.noAnswerTryLater)
        try require(noAnswer.interruptionNote == NativeTaskWorkerFailures.noAnswerTryLater && !firstPerson(noAnswer.interruptionNote ?? ""),
                    "The note under a reply is the plain saved status in every thread, never rewritten into first person")
        let unknown = Message(role: .assistant, text: "", state: .interrupted)
        try require(unknown.interruptionNote == ReplyStatus.interrupted, "A reply with no saved status still says it was interrupted")
    }

    static func statusOnlyAndPlainFailure() throws {
        let require = NativeTaskFixture.require
        let stopped = Message(role: .assistant, text: "", state: .interrupted, failure: ReplyStatus.stopped)
        let partial = Message(role: .assistant, text: "Partial words.", state: .interrupted, failure: ReplyStatus.stopped)
        try require(ReplyStatus.statusOnly(stopped) && !ReplyStatus.statusOnly(partial),
                    "A reply with nothing in it is drawn as the app's status alone, with no companion figure beside it")
        let failure = ReplyStatus.failed(NativeChatClient.ClientError.http(503, "Service Unavailable"))
        try require(failure == NativeTaskWorkerFailures.noAnswerTryLater && !failure.contains("503") && !failure.lowercased().contains("endpoint"),
                    "A transport failure shows the same plain line in every chat, with no status code: \(failure)")
        let lines = [
            ReplyStatus.failed(URLError(.networkConnectionLost)), ReplyStatus.failed(NativeChatClient.ClientError.interrupted),
            ReplyStatus.failed(NativeChatClient.ClientError.http(401, "bad key")), ReplyStatus.failed(NativeChatClient.ClientError.http(402, "")),
            ReplyStatus.failed(NativeChatClient.ClientError.http(400, "too long")), ReplyStatus.failed(NativeChatClient.ClientError.noUsableModels),
        ]
        try require(lines == [NativeTaskWorkerFailures.noAnswerTryLater, NativeTaskWorkerFailures.noAnswerTryLater, ReplyStatus.keyNotAccepted,
                              ReplyStatus.noUsageLeft, ReplyStatus.turnedDown, ReplyStatus.turnedDown]
                    && lines.allSatisfy { !$0.contains("40") && !$0.lowercased().contains("endpoint") },
                    "A lost connection reads as such, and a refused key, an empty account or a refused request each say what's wrong, with no code: \(lines)")
        let rulesTooLong = "Your saved rules and this request don't fit in this model's context, so nothing was sent."
        let more = [
            ReplyStatus.failed(NativeChatClient.ClientError.server(rulesTooLong)),
            ReplyStatus.failed(NativeChatClient.ClientError.provider("Insufficient credits", "{\"error\":{\"code\":402,\"message\":\"Insufficient credits\"}}")),
            ReplyStatus.failed(NativeChatClient.ClientError.http(403, "flagged")),
            ReplyStatus.failed(NativeChatClient.ClientError.http(408, "")),
            ReplyStatus.failed(NativeChatClient.ClientError.http(429, "")),
            ReplyStatus.failed(NativeChatClient.ClientError.http(529, "overloaded")),
        ]
        try require(more == [rulesTooLong, ReplyStatus.noUsageLeft, ReplyStatus.turnedDown,
                             NativeTaskWorkerFailures.noAnswerTryLater, NativeTaskWorkerFailures.noAnswerTryLater,
                             NativeTaskWorkerFailures.noAnswerTryLater],
                    "The app's own lines keep their words, a code in the reply body is read like a status, a 403 is a refused request and a timeout is a connection problem: \(more)")
        try require(ReplyStatus.chosenStop(ReplyStatus.stoppedAfterAction) && !ReplyStatus.stoppedByPerson(ReplyStatus.stoppedAfterAction),
                    "A stop after an action is still the person's choice, but keeps its warning and Retry")
        var sourced = Message(role: .assistant, text: "", state: .interrupted, failure: ReplyStatus.stopped)
        sourced.sources = [PulseSource(n: 1, title: "Fixture source", url: "https://example.test/a")]
        try require(ReplyStatus.offersRetry(sourced) && !ReplyStatus.statusOnly(sourced), "A reply that had shown its sources counts as started")
    }

    static func retry() throws {
        let require = NativeTaskFixture.require
        let ran = NativeToolActivity(id: "fixture-read", toolID: "mcp_fixture", name: "catalog__find_items", title: "Garden service: catalog__find_items", round: 1,
            request: "{}", result: "{\"error\":\"Canceled by the user\"}", state: .canceled, confirmationRequired: false)
        let link = NativeDisplayBlock.link(NativeDisplayLink(id: "fixture-link", title: "Open the made-up table", url: "https://example.org/table"))
        let stoppedEarly = Message(role: .assistant, text: "", state: .interrupted, failure: ReplyStatus.stopped)
        try require(!ReplyStatus.offersRetry(stoppedEarly), "A reply the person stopped before any text appeared shows no Retry")
        try require(!ReplyStatus.offersRetry(Message(role: .assistant, text: "  \n", state: .interrupted, failure: "Stopped.")),
                    "An earlier saved stop with no text shows no Retry")
        try require(!ReplyStatus.offersRetry(Message(role: .assistant, text: "", state: .interrupted, failure: ReplyStatus.canceled)),
                    "A queued reply the person canceled shows no Retry")
        try require(ReplyStatus.offersRetry(Message(role: .assistant, text: "Part of a made-up summary", state: .interrupted, failure: ReplyStatus.stopped)),
                    "A reply stopped after text had started keeps Retry")
        try require(ReplyStatus.offersRetry(Message(role: .assistant, text: "Part of a made-up summary", state: .interrupted,
                                                    failure: NativeTaskWorkerFailures.noAnswerTryLater)),
                    "A reply that failed after text had started keeps Retry")
        try require(ReplyStatus.offersRetry(Message(role: .assistant, text: "", state: .interrupted, failure: NativeTaskWorkerFailures.noAnswerTryLater)),
                    "A reply that failed before any text keeps Retry")
        try require(ReplyStatus.offersRetry(Message(role: .assistant, text: "", state: .interrupted,
                                                    failure: "This answer took too long and was stopped. You can ask a follow-up.")),
                    "A reply stopped at the time limit keeps Retry")
        try require(ReplyStatus.offersRetry(Message(role: .assistant, text: "", state: .interrupted, failure: ReplyStatus.stopped, toolActivities: [ran])),
                    "A stopped reply where a tool ran keeps Retry")
        try require(ReplyStatus.offersRetry(Message(role: .assistant, text: "", state: .interrupted, failure: ReplyStatus.stoppedAfterAction, toolActivities: [ran])),
                    "A stop after an action was sent keeps Retry, and retry safety decides what happens next")
        try require(ReplyStatus.offersRetry(Message(role: .assistant, text: "", state: .interrupted, failure: ReplyStatus.stopped, displayBlocks: [link])),
                    "A stopped reply that already showed something keeps Retry")
        try require(ReplyStatus.offersRetry(Message(role: .assistant, text: "", state: .interrupted)), "A reply interrupted for an unknown reason keeps Retry")
        try require(!ReplyStatus.offersRetry(Message(role: .assistant, text: "Done.")), "A finished reply has no Retry")
    }

    static func request() throws {
        let require = NativeTaskFixture.require
        let ordinary = "The made-up Larkspur River is short."
        let partial = "The made-up rainfall table lists"
        let messages = [
            Message(role: .user, text: "Name a made-up river."),
            Message(role: .assistant, text: ordinary),
            Message(role: .user, text: "Summarize the made-up rainfall table."),
            Message(role: .assistant, text: partial, state: .interrupted, failure: ReplyStatus.unfinished),
            Message(role: .user, text: "Summarize it again."),
            Message(role: .assistant, text: partial, state: .interrupted, failure: NativeTaskWorkerFailures.noAnswerTryLater),
            Message(role: .user, text: "Try once more."),
            Message(role: .assistant, text: "", state: .interrupted, failure: ReplyStatus.stopped),
            Message(role: .user, text: "Post a made-up note."),
            Message(role: .assistant, text: "", state: .interrupted, failure: ReplyStatus.stoppedAfterAction),
            Message(role: .user, text: "Look it up again."),
            Message(role: .assistant, text: "", state: .interrupted, failure: ReplyStatus.canceled),
        ]
        let current = Message(role: .user, text: "What was the river called?")
        let saved = statuses + ["Stopped.", ReplyStatus.afterAction.trimmingCharacters(in: .whitespaces), NativeToolLoop.unfinishedLead]
        for mode in NativeSessionMode.allCases {
            let turn = NativeTurnHistoryMessage.snapshot(messages, current: current, mode: mode).map(\.message)
            let history = NativeChatHistoryBuilder.build(messages: turn, systemPrompt: "Answer the made-up questions.")
            let assistant = history.filter { $0.role == "assistant" }
            try require(assistant.contains { $0.content.contains(ordinary) }, "\(mode.title): the ordinary reply reaches the model")
            try require(history.last?.role == "user" && history.last?.content.contains(current.text) == true, "\(mode.title): the new message is last")
            for message in assistant {
                for status in saved {
                    try require(!message.content.contains(status), "\(mode.title): a stop or failure status never reaches the model as the assistant's words: \(status)")
                }
                try require(!message.content.contains(partial), "\(mode.title): a stopped partial reply is not replayed")
            }
        }
    }
}
