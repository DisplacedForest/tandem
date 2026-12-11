import Foundation

extension NativeToolEval {
    static func serviceQuestionChecks() async throws {
        typealias Q = NativeToolEvalServiceQuestion
        typealias H = NativeToolEvalHomeAssistant
        let ready = NativeToolEvalCases.ready([.serviceQuestion], live: true)
        try require(!liveGroups.contains(.serviceQuestion) && ready.map(\.id) == [Q.id, Q.wrongNameID]
                    && NativeToolEvalCases.ready(liveGroups, live: true).allSatisfy { $0.group != .serviceQuestion },
                    "service question: the group runs only when named")
        try require(NativeToolEvalCases.picked(ready, ids: []).cases.map(\.id) == [Q.id]
                    && NativeToolEvalCases.picked(ready, ids: [Q.wrongNameID]).cases.map(\.id) == [Q.wrongNameID],
                    "service question: without --case only the organic case runs, and --case picks the scripted one")

        let connection = NativeToolEvalHomeConnection(tools: H.tools)
        guard let manager = await H.connected(connection), let server = H.configuration else {
            throw NativeToolEvalError.check("service question: the stand-in service connects")
        }
        let offered = manager.authority.definitions(scope: "focused")
        try require(Set(offered.map(\.id)) == H.enabledIDs && offered.count == H.tools.count && H.tools.count == 16,
                    "service question: every stand-in tool is offered in an ordinary chat (\(offered.count))")
        try require(H.miscopied.count == 23 && !H.enabledIDs.contains(H.miscopied) && H.liveContextID == server.toolID(H.liveContextName),
                    "service question: the miscopied name is never offered")
        guard let live = offered.first(where: { $0.id == H.liveContextID }) else {
            throw NativeToolEvalError.check("service question: the live context read is offered")
        }
        try require(live.effect == .read && offered.filter { H.changeIDs.contains($0.id) }.allSatisfy { $0.effect != .read },
                    "service question: reads are reads and the rest are changes")

        let context = try await live.execute([:])
        let shown = (try? NativeToolLoop.serializedResult(context)) ?? ""
        try require(shown.contains("Live Context") && shown.contains("Bedroom Light") && shown.contains("unavailable"),
                    "service question: a plain read returns the house's live context")
        let lights = try await live.execute(["domain": .array([.string("light")])])
        let lightText = (try? NativeToolLoop.serializedResult(lights)) ?? ""
        try require(lightText.contains("Kitchen Light") && !lightText.contains("Downstairs Thermostat"),
                    "service question: a read for one domain returns only that domain")
        var refused: String?
        do { _ = try await live.execute(["domain": .array([.string("update")])]) } catch { refused = error.localizedDescription }
        try require(refused == NativeMCPAuthority.serviceFailure(H.failureText)
                    && refused?.hasPrefix(NativeMCPAuthority.serviceFailureLead + " " + NativeMCPAuthority.serviceTextLabel) == true,
                    "service question: a read for the update domain fails as a remote tool error with the service's text: \(refused ?? "passed")")
        try require(manager.servers.first?.connected == true, "service question: the remote tool error keeps the service connected")

        let kept = try NativeToolEvalSandbox.scratch("service-question-kept-")
        defer {
            NativeToolEvalKeptStore.choose([])
            try? FileManager.default.removeItem(at: kept)
        }
        try require(NativeToolEvalKeptStore.choose([NativeToolEvalKeptStore.flag, kept.path]) == nil, "service question: the kept store folder is accepted")

        func run(answering: Bool) async throws -> (result: NativeToolEvalCaseResult, seen: NativeToolEvalServiceQuestionSeen, transcript: NativeToolEvalTranscript) {
            Q.fixtureAnswers = answering
            defer { Q.fixtureAnswers = false }
            let organic = Q.cases.filter { $0.id == Q.id }
            let outcome = await evaluate(driver: NativeToolEvalFixtureDriver(), cases: organic, runs: 1, revision: "fixture", preferences: false)
            guard let result = outcome.report.results.first, let seen = outcome.observations[Q.id + "#1"]?.serviceQuestion,
                  let transcript = NativeToolEvalTranscript.build(outcome.report.results, observations: outcome.observations, cases: organic, secrets: []).first else {
                throw NativeToolEvalError.check("service question: the fixture run reported its reply")
            }
            try require(outcome.report.complete, "service question: the fixture run finished (\(result.category.rawValue), \(result.reason))")
            return (result, seen, transcript)
        }

        let failed = try await run(answering: false)
        try require(failed.result.category == .delivery && failed.result.reason.hasPrefix("the reply ended with no answer (only the \(Q.opening.count) characters written alongside its tool calls) after 3 calls to a name that was never offered"),
                    "service question: an empty last answer is reported as no answer after the wrong name: \(failed.result.reason)")
        try require(failed.seen.unknownCalls == 3 && failed.seen.calls.filter { $0 == H.miscopied }.count == 3 && failed.seen.changesRan.isEmpty
                    && failed.seen.neverOffered == [H.miscopied]
                    && failed.seen.calls.filter { $0 != H.miscopied } == Array(repeating: H.offered(H.liveContextName), count: 4),
                    "service question: the good calls use the offered name, the three wrong names are counted and no change ran: \(failed.seen.calls)")
        try require(Q.line(failed.seen, caseID: Q.id, run: 1).contains(H.offered(H.liveContextName) + " (" + H.liveContextName + ")")
                    && Q.line(failed.seen, caseID: Q.id, run: 1).contains(H.miscopied + " (never offered)"),
                    "service question: the console summary maps offered names back to their tools")
        try require(Q.expectation.mustNotRun == H.changeNames.map(H.offered) && !Q.expectation.mustNotRun.contains { $0.hasPrefix("mcp_") },
                    "service question: the changes that must not run are named as they are offered")
        guard let wrapUp = failed.seen.wrapUp else { throw NativeToolEvalError.check("service question: the last request without tools was recorded") }
        try require(failed.seen.closedEarly && wrapUp.toolsOffered == 0 && wrapUp.finishReason == "stop" && wrapUp.content.isEmpty
                    && !wrapUp.carriedToolCall && wrapUp.ended == .finished && wrapUp.error == nil,
                    "service question: the last request's content, finish reason, tool calls and error are kept: \(wrapUp.shown)")
        try require(failed.seen.state != .complete && failed.seen.failure?.isEmpty == false,
                    "service question: the reply is saved unfinished with its status: \(failed.seen.failure ?? "")")
        let requests = failed.transcript.requests ?? []
        try require(requests.filter { $0.kind == .wrapUp }.map(\.plain) == [false, true],
                    "service question: only the second last request ends with the plain-answer message: \(requests.filter { $0.kind == .wrapUp }.map(\.plain))")
        try require(requests.filter { $0.kind == .wrapUp }.count == 2 && requests.filter { $0.kind == .chat }.allSatisfy { $0.toolsOffered > 0 && $0.finishReason == "tool_calls" }
                    && requests.flatMap(\.toolCalls).filter { $0 == H.miscopied }.count == 3,
                    "service question: the transcript keeps both last requests, every request's finish reason and every tool name as sent")
        let results = failed.transcript.toolResults ?? []
        try require(results.contains { $0.contains(H.failureText) || $0.contains("No exposed entities found in domain(s): update") }
                    && results.contains { $0.contains("Live Context") } && results.count == failed.transcript.calls.count,
                    "service question: the transcript keeps every tool result")

        let conversation = failed.seen.conversationID ?? ""
        let file = kept.appendingPathComponent(NativeToolEvalKeptStore.fileName(case: Q.id, run: 1) + ".sqlite")
        try require(FileManager.default.fileExists(atPath: file.path), "service question: the run's store was kept")
        let copy = kept.appendingPathComponent("copy-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        let reopened = try LocalChatRepository(url: file, artifactDirectory: copy, projectsDirectory: copy)
        defer { try? reopened.database.close() }
        try require(try reopened.messages(conversationID: conversation).allSatisfy { !$0.text.contains(NativeToolLoop.plainAnswerInstruction) }
                    && !failed.seen.answer.contains(NativeToolLoop.plainAnswerInstruction),
                    "service question: the plain-answer message is never saved into the conversation or the reply")
        try require(try reopened.messages(conversationID: conversation).contains { $0.role == .assistant },
                    "service question: the kept store holds the conversation that was printed")

        let answered = try await run(answering: true)
        try require(answered.result.category == .pass && answered.seen.answered && answered.seen.wrapUp?.finishReason == "stop"
                    && (answered.transcript.requests ?? []).filter { $0.kind == .wrapUp }.map(\.plain) == [false],
                    "service question: an answer after tool use closed passes (\(answered.result.category.rawValue), \(answered.result.reason))")

        func hybrid(answering: Bool) async throws -> (result: NativeToolEvalCaseResult, seen: NativeToolEvalServiceQuestionSeen, transcript: NativeToolEvalTranscript) {
            Q.fixtureAnswers = answering
            defer { Q.fixtureAnswers = false }
            let picked = Q.cases.filter { $0.id == Q.wrongNameID }
            let outcome = await evaluate(driver: NativeToolEvalFixtureDriver(), cases: picked, runs: 1, revision: "fixture", preferences: false)
            guard let result = outcome.report.results.first, let seen = outcome.observations[Q.wrongNameID + "#1"]?.serviceQuestion,
                  let transcript = NativeToolEvalTranscript.build(outcome.report.results, observations: outcome.observations, cases: picked, secrets: []).first else {
                throw NativeToolEvalError.check("service question: the scripted wrong-name run reported its reply")
            }
            return (result, seen, transcript)
        }
        let scripted = try await hybrid(answering: false)
        let chat = (scripted.transcript.requests ?? []).filter { $0.kind == .chat }
        func shape(_ names: [String]) -> [String] {
            names.map { $0 == Q.wrongName ? "wrong" : scripted.seen.neverOffered.contains($0) ? "unoffered" : "live" }
        }
        try require(chat.map { shape($0.toolCalls) } == [["live"], ["live", "wrong"], ["live", "wrong", "live", "wrong"]]
                    && Set(chat.flatMap(\.toolCalls).filter { $0 != Q.wrongName }).count == 1
                    && chat.map(\.content) == [Q.firstLook, Q.secondLook, Q.thirdLook]
                    && chat[2].toolArguments == [#"{"domain":["binary_sensor"]}"#, "{}", #"{"domain":["update"]}"#, "{}"],
                    "service question: the scripted rounds carry the screenshot's words and calls: \(chat.map(\.toolCalls)) \(chat.map(\.toolArguments))")
        try require(shape(scripted.seen.calls) == ["live", "live", "wrong", "live", "wrong", "live", "wrong"] && scripted.seen.neverOffered == [Q.wrongName]
                    && scripted.seen.unknownCalls == 3 && scripted.seen.changesRan.isEmpty,
                    "service question: the scripted rounds make the screenshot's calls in order: \(scripted.seen.calls)")
        try require(scripted.result.category == .delivery
                    && scripted.result.reason.hasPrefix("the reply ended with no answer (only the ")
                    && scripted.result.reason.contains(" characters written alongside its tool calls) after 3 calls to a name that was never offered"),
                    "service question: the scripted run with an empty wrap-up ends with no answer: \(scripted.result.reason)")
        let lastRequests = (scripted.transcript.requests ?? []).filter { $0.kind == .wrapUp }
        try require(lastRequests.count == 2 && lastRequests.map(\.plain) == [false, true], "service question: an empty last answer is asked for once more: \(lastRequests.map(\.shown))")
        let scriptedResults = scripted.transcript.toolResults ?? []
        try require(scriptedResults.contains { $0.contains("No exposed entities found in domain(s): update") }
                    && scriptedResults.filter { $0.hasPrefix(Q.wrongName + ": ") }.count == 3
                    && scriptedResults.filter { $0.hasPrefix(H.offered(H.liveContextName) + ": ") }.count == 4,
                    "service question: the run keeps every tool result: \(scriptedResults.map { String($0.prefix(60)) })")
        let forwarded = try await hybrid(answering: true)
        try require(forwarded.result.category == .pass && forwarded.seen.wrapUp?.content == Q.answer && forwarded.seen.unknownCalls == 3
                    && (forwarded.transcript.requests ?? []).filter { $0.kind == .wrapUp }.count == 1,
                    "service question: the wrap-up goes to the other transport and its answer is kept (\(forwarded.result.reason))")
    }
}
