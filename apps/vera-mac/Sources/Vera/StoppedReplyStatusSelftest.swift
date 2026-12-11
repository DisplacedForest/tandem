import Foundation

@MainActor
enum StoppedReplyStatusSelftest {
    static let statuses: [String] = [
        ReplyStatus.stopped, ReplyStatus.stoppedAfterAction, ReplyStatus.canceled, ReplyStatus.unfinished, ReplyStatus.interrupted,
        NativeTaskTranscript.unfinishedRequest, NativeTaskTranscript.stoppedRequest, NativeTaskTranscript.workingRequest,
        NativeRefusalList.tooLongNote, CompanionHoldCopy.changedWorkCouldNotStart,
        ReplyStatus.offline, ReplyStatus.unreachable, ReplyStatus.noAccess, ReplyStatus.modelGone, ReplyStatus.tooLong,
    ]
    static let setupLines = [ReplyStatus.offline, ReplyStatus.unreachable, ReplyStatus.noAccess, ReplyStatus.modelGone, ReplyStatus.tooLong]

    static func run() throws {
        try wording()
        try statusOnlyAndPlainFailure()
        try setupFailures()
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
                              ReplyStatus.noUsageLeft, ReplyStatus.turnedDown, ReplyStatus.unreachable]
                    && lines.allSatisfy { !$0.contains("40") && !$0.lowercased().contains("endpoint") },
                    "A lost connection reads as such, and a refused key, an empty account, a refused request or a server with no usable model each say what's wrong, with no code: \(lines)")
        let rulesTooLong = "Your saved rules and this request don't fit in this model's context, so nothing was sent."
        let more = [
            ReplyStatus.failed(NativeChatClient.ClientError.server(rulesTooLong)),
            ReplyStatus.failed(NativeChatClient.ClientError.provider("Insufficient credits", "{\"error\":{\"code\":402,\"message\":\"Insufficient credits\"}}")),
            ReplyStatus.failed(NativeChatClient.ClientError.http(403, "flagged")),
            ReplyStatus.failed(NativeChatClient.ClientError.http(408, "")),
            ReplyStatus.failed(NativeChatClient.ClientError.http(429, "")),
            ReplyStatus.failed(NativeChatClient.ClientError.http(529, "overloaded")),
        ]
        try require(more == [rulesTooLong, ReplyStatus.noUsageLeft, ReplyStatus.noAccess,
                             NativeTaskWorkerFailures.noAnswerTryLater, NativeTaskWorkerFailures.noAnswerTryLater,
                             NativeTaskWorkerFailures.noAnswerTryLater],
                    "The app's own lines keep their words, a code in the reply body is read like a status, a 403 is a credential without access and a timeout is a connection problem: \(more)")
        try require(ReplyStatus.chosenStop(ReplyStatus.stoppedAfterAction) && !ReplyStatus.stoppedByPerson(ReplyStatus.stoppedAfterAction),
                    "A stop after an action is still the person's choice, but keeps its warning and Retry")
        var sourced = Message(role: .assistant, text: "", state: .interrupted, failure: ReplyStatus.stopped)
        sourced.sources = [PulseSource(n: 1, title: "Fixture source", url: "https://example.test/a")]
        try require(ReplyStatus.offersRetry(sourced) && !ReplyStatus.statusOnly(sourced), "A reply that had shown its sources counts as started")
    }

    static func setupFailures() throws {
        let require = NativeTaskFixture.require
        let http = { (status: Int, body: String) in ReplyStatus.failed(NativeChatClient.ClientError.http(status, body)) }
        let streamed = { (message: String, raw: String) in ReplyStatus.failed(NativeChatClient.ClientError.provider(message, raw)) }
        try require(ReplyStatus.failed(URLError(.notConnectedToInternet)) == ReplyStatus.offline
                    && ReplyStatus.failed(URLError(.dataNotAllowed)) == ReplyStatus.offline,
                    "With no network connection a failed reply says the Mac is offline")
        let unreachable = [URLError.Code.cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .badURL, .unsupportedURL,
                           .secureConnectionFailed, .serverCertificateUntrusted].map { ReplyStatus.failed(URLError($0)) }
        try require(unreachable.allSatisfy { $0 == ReplyStatus.unreachable },
                    "A host that can't be found, a refused connection, an unusable address and a failed secure connection each say the server couldn't be reached: \(unreachable)")
        let passing = [URLError.Code.networkConnectionLost, .timedOut].map { ReplyStatus.failed(URLError($0)) }
            + [http(408, ""), http(429, ""), http(500, ""), http(503, "context length"), http(529, "")]
        try require(passing.allSatisfy { $0 == NativeTaskWorkerFailures.noAnswerTryLater },
                    "A dropped connection, a timeout, a busy server and a failing server still say to try again in a moment: \(passing)")
        try require(http(403, "") == ReplyStatus.noAccess && http(403, "{\"error\":{\"message\":\"Forbidden\"}}") == ReplyStatus.noAccess,
                    "A 403 says the saved credential has no access to the model")
        let missing = [
            http(404, "{\"error\":{\"code\":\"model_not_found\",\"message\":\"The model fixture-model does not exist\"}}"),
            http(404, "{\"error\":{\"message\":\"model 'fixture-model' not found\",\"type\":\"not_found_error\"}}"),
            http(404, "Model fixture-model not found"),
        ]
        try require(missing.allSatisfy { $0 == ReplyStatus.modelGone }, "A 404 that says the model wasn't found says the model isn't available: \(missing)")
        let wrongPlace = [http(404, ""), http(404, "Not Found"), http(404, "{\"detail\":\"Not Found\"}"), http(404, "<html><body>404 page not found</body></html>"),
                          http(404, "{\"detail\":\"Route /v1/models not found\"}")]
        try require(wrongPlace.allSatisfy { $0 == ReplyStatus.unreachable }, "A 404 that says nothing about a model reads as a wrong address: \(wrongPlace)")
        let tooLongBodies = [
            "{\"error\":{\"message\":\"Prompt is too long: 1540031 tokens > 1048576 maximum context length\",\"type\":\"invalid_request_error\",\"param\":null,\"code\":\"context_length_exceeded\"}}",
            "{\"error\":{\"code\":400,\"message\":\"the request exceeds the available context size, try increasing it\",\"type\":\"exceed_context_size_error\",\"n_prompt_tokens\":40000,\"n_ctx\":32768}}",
            "{\"error\":{\"message\":\"This model's maximum context length is 32768 tokens.\",\"type\":\"invalid_request_error\",\"code\":\"context_length_exceeded\"}}",
        ]
        for body in tooLongBodies {
            try require(http(400, body) == ReplyStatus.tooLong, "A too-long error that arrives as a status says the conversation is too long: \(body)")
            try require(streamed("request failed", body) == ReplyStatus.tooLong, "A too-long error inside a streamed reply says the conversation is too long: \(body)")
        }
        try require(streamed("This model's maximum context length is 32768 tokens.", "{\"error\":{\"code\":\"context_length_exceeded\"}}") == ReplyStatus.tooLong
                    && streamed("the request exceeds the available context size", "") == ReplyStatus.tooLong,
                    "A streamed too-long error is read from its code or from its message")
        let streamedStatuses = [
            streamed("Rate limited", "{\"error\":{\"code\":429,\"message\":\"Rate limit exceeded: this exceeds the context of your plan, maximum context length applies.\"}}"),
            streamed("Overloaded", "{\"error\":{\"code\":503,\"message\":\"prompt is too long to schedule right now\"}}"),
        ]
        try require(streamedStatuses.allSatisfy { $0 == NativeTaskWorkerFailures.noAnswerTryLater }
                    && streamed("bad key", "{\"error\":{\"code\":401,\"message\":\"maximum context length\"}}") == ReplyStatus.keyNotAccepted
                    && streamed("no credit", "{\"error\":{\"code\":402,\"message\":\"prompt is too long\"}}") == ReplyStatus.noUsageLeft,
                    "A streamed error that carries a status reads by that status first, as the same error does when it arrives as a status: \(streamedStatuses)")
        try require(http(400, "{\"error\":{\"message\":\"Invalid context size: must be a positive integer.\",\"type\":\"invalid_request_error\"}}") == ReplyStatus.turnedDown
                    && http(400, "{\"error\":{\"message\":\"Unknown option context window\"}}") == ReplyStatus.turnedDown,
                    "An error that only mentions context is a refused request, not a conversation that is too long")
        try require(http(403, "{\"error\":{\"message\":\"This credential cannot use the maximum context length tier.\"}}") == ReplyStatus.noAccess
                    && http(404, "{\"error\":{\"message\":\"prompt is too long\"}}") == ReplyStatus.unreachable,
                    "A 403 and a 404 keep their own lines whatever the body mentions")
        try require(http(400, "{\"error\":{\"message\":\"Unsupported parameter: fixture_option\"}}") == ReplyStatus.turnedDown
                    && http(400, "too long") == ReplyStatus.turnedDown && http(422, "") == ReplyStatus.turnedDown,
                    "A refused request that is none of the five keeps its line")
        try require(http(401, "{\"error\":{\"code\":\"context_length_exceeded\"}}") == ReplyStatus.keyNotAccepted && http(402, "context length") == ReplyStatus.noUsageLeft,
                    "A refused credential and an empty account keep their lines whatever the body says")
        try require(streamed("Upstream error", "{\"error\":{\"code\":\"server_error\",\"message\":\"Upstream error\"}}") == NativeTaskWorkerFailures.noAnswerTryLater,
                    "A streamed error with a word for a code that is none of the five still says to try again in a moment")
        for line in setupLines {
            try require(!line.contains(where: \.isNumber) && !line.contains("{") && !line.lowercased().contains("endpoint")
                        && !line.lowercased().contains("provider") && !line.contains("\u{2014}"),
                        "A setup failure's line has no code, no error text and no provider or server name: \(line)")
            let message = Message(role: .assistant, text: "", state: .interrupted, failure: line)
            try require(ReplyStatus.offersRetry(message) && message.interruptionNote == line && !ReplyStatus.stoppedByPerson(line),
                        "A setup failure keeps Retry and shows its line as saved: \(line)")
        }
        try require(setupLines.filter { $0.lowercased().contains("try again") } == [ReplyStatus.offline],
                    "Only the offline line says to try again, and it says when")
        try require([ReplyStatus.unreachable, ReplyStatus.noAccess, ReplyStatus.modelGone].allSatisfy { $0.contains("Settings") },
                    "A failure whose fix is in Settings says so")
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
