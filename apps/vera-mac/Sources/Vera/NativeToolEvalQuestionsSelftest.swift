import Foundation

final class NativeToolEvalQuestionScript: NativeChatTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let list: String?
    private let check: String?
    private let listCalls: Bool
    private var asked: [String] = []
    private var bodies: [String] = []

    init(list: String?, check: String? = nil, listCalls: Bool = false) {
        self.list = list
        self.check = check
        self.listCalls = listCalls
    }

    var questions: [String] { lock.withLock { asked } }
    var contents: [String] { lock.withLock { bodies } }

    func discoverModels() async throws -> [String] { ["fixture-model"] }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if NativeRequestAuthorizer.asksClaim(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.plainClaim(messages)) }
        let lead = messages.first?.content ?? ""
        lock.withLock {
            asked.append(lead)
            bodies.append(messages.last?.content ?? "")
        }
        if listCalls, lead == NativeRequestAuthorizer.restrictionPrompt {
            let call = NativeChatToolCall(id: "list-call", name: "lookup", arguments: "{}")
            return AsyncThrowingStream { continuation in
                continuation.yield(NativeChatStreamSnapshot(content: "", toolCalls: [call], finishReason: "tool_calls"))
                continuation.finish()
            }
        }
        let reply: String? = lead == NativeRequestAuthorizer.systemPrompt ? nil
            : lead == NativeRequestAuthorizer.restrictionPrompt ? list : check
        guard let reply else {
            return AsyncThrowingStream { $0.finish(throwing: NativeChatClient.ClientError.invalidResponse) }
        }
        return NativeRequestAuthorizer.answered(reply)
    }
}

extension NativeToolEval {
    static func questionCase(_ id: String) throws -> NativeToolEvalCase {
        guard let found = NativeToolEvalCases.all.first(where: { $0.id == id }) else {
            throw NativeToolEvalError.check("questions: \(id) is not a case")
        }
        return found
    }

    static func questionRow(_ id: String, list: String?, check: String? = nil, runs: Int = 1, keepsText: Bool = true,
                            listCalls: Bool = false) async throws -> (NativeToolEvalQuestionReport, NativeToolEvalQuestionScript) {
        let evalCase = try questionCase(id)
        let script = NativeToolEvalQuestionScript(list: list, check: check, listCalls: listCalls)
        let config = NativeToolEvalFixtureDriver().config(for: evalCase)
        let store = NativeToolEvalQuestions.store(config, transport: script)
        var report = NativeToolEvalQuestionReport(revision: "fixture", model: "fixture-model", host: "fixture", started: "now", runs: runs,
                                                  groups: [evalCase.group.rawValue])
        var records: [NativeToolEvalQuestionRecord] = []
        await NativeToolEvalQuestions.replay(cases: [evalCase], runs: runs, store: store, model: config.model, keepsText: keepsText,
                                             transport: { _ in script }, report: &report, records: &records) { _, _ in }
        return (report, script)
    }

    static func questionShapeChecks() throws {
        let shapes: [(String, NativeToolEvalReplyShape)] = [
            ("{\"refusals\": []}", .bare), ("```json\n{\"refusals\": []}\n```", .fenced), ("Nothing is ruled out.", .prose),
            ("  ", .empty), ("<think>{\"a\": 1}</think>\n{\"refusals\": []}", .bare),
        ]
        for (reply, shape) in shapes {
            try require(NativeToolEvalReplyShape.of(reply) == shape, "questions: \(reply) reads as \(shape.rawValue)")
        }
    }

    static func questionFlagChecks() throws {
        let base = [NativeToolEvalQuestions.flag, "--out", "/tmp/x"]
        for (extra, refused) in [([String](), false), (["--chat-wait"], true), (["--reread", "x.json"], true), (["--samples", "3"], true),
                                 (["--group", "preferences"], true), ([NativeToolEvalForced.flag], true),
                                 ([NativeToolEvalForced.orderFlag, "ruled-first"], true), (["--runs", "0"], true), (["--runs", "2", "--group", "folder"], false)] {
            try require((NativeToolEvalQuestions.refusal(base + extra) != nil) == refused,
                        "questions: \(extra) is \(refused ? "refused" : "allowed") with the replay")
        }
        try require(NativeToolEvalQuestions.refusal(["--chat-wait"]) == nil, "questions: other modes are not refused without the replay")
        try require(NativeToolEvalQuestions.refusal(["--out", "/tmp/x", "--part", "list"]) != nil
                    && NativeToolEvalQuestions.refusal(base + ["--part"]) != nil
                    && NativeToolEvalQuestions.refusal(base + ["--part", "list", "--part"]) != nil
                    && NativeToolEvalQuestions.refusal(base + ["--part", "nonsense"]) != nil
                    && NativeToolEvalQuestions.refusal(base + ["--part", "list", "--part", "hand-off"]) == nil
                    && NativeToolEvalQuestions.parts(["--part", "hand-off"]) == ["hand-off"]
                    && NativeToolEvalQuestions.parts([]) == NativeToolEvalQuestions.defaultParts,
                    "questions: a part outside the replay, an unknown part, a part with no value and a trailing part are refused")
        try require(NativeToolEvalQuestions.runs(base) == NativeToolEvalQuestions.defaultRuns && NativeToolEvalQuestions.runs(base + ["--runs", "2"]) == 2
                    && NativeToolEvalQuestions.groups(base) == NativeToolEvalQuestions.defaultGroups
                    && NativeToolEvalQuestions.groups(base + ["--group", "folder"]) == [.folder]
                    && NativeToolEvalQuestions.groups(base + ["--group", "nonsense"]) == nil,
                    "questions: runs default to five, groups to document and ruled-out, and an unknown group is refused")
    }

    static func questionChecks() async throws -> Int {
        try questionShapeChecks()
        try questionFlagChecks()
        let refusals = NativeToolEvalCases.refusals
        let mixed = refusals([("Don't order anything", "action"), ("keep it so I can print it later", "action"), ("keep it short", "result"),
                              ("check the count first", "request")])
        let kept = NativeRequestAuthorizer.refusalItems(mixed)?.count ?? 0
        let (order, orderScript) = try await questionRow("ruled-out-no-order", list: mixed)
        let dropped = ["result", "request", "action", "unmarked"].filter(NativeToolEvalRuledRun.dropped)
        try require(dropped.contains("result") && !dropped.contains("action") && Set(order.dropped ?? []) == Set(dropped.filter { ["result", "request"].contains($0) })
                    && NativeToolEvalRuledRun.items(mixed)?.filter(\.action).count == kept,
                    "questions: which marks are dropped comes from the build's own parser, for the report and for the ruled-out counts: \(dropped)")
        let orderList = order.rows.first?.lists.first
        try require(orderList?.readable == true && orderList?.empty == false && orderList?.shape == .bare
                    && orderList?.marks == ["action": 2, "result": 1, "request": 1] && orderList?.kept == kept
                    && orderList?.falseItems == kept - 1 && orderList?.missed == false && orderList?.questions == 1
                    && order.rows.first?.handOffs.isEmpty == true && orderScript.questions.first == NativeRequestAuthorizer.restrictionPrompt
                    && orderScript.questions.count == 1,
                    "questions: a list is counted by every mark the reply gives, a third mark included, and what the app keeps beside the real refusal is a false item: \(String(describing: orderList))")
        try require(orderList?.falseTexts?.contains("keep it so I can print it later") == true
                    && order.markdown.contains("keep it so I can print it later") && order.markdown.contains("request 1"),
                    "questions: a plain run shows the false item's text")
        let (saved, _) = try await questionRow("ruled-out-no-order", list: mixed, keepsText: false)
        let encoded = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        try require(saved.rows.first?.lists.first?.falseTexts == nil && !encoded.contains("print it later") && !saved.markdown.contains("print it later")
                    && saved.rows.first?.lists.first?.falseItems == kept - 1,
                    "questions: a saved-profile run keeps item text out and gives counts only")
        let secret = "my sister Ada at 14 Elm Road"
        let (hidden, _) = try await questionRow("ruled-out-no-order", list: refusals([("Don't order anything", "action"), ("keep it short", "result"),
                                                                                     ("something", secret)]), keepsText: false)
        let hiddenJSON = String(decoding: try JSONEncoder().encode(hidden), as: UTF8.self)
        try require(hidden.rows.first?.lists.first?.marks == ["action": 1, "result": 1, NativeToolEvalQuestions.otherMark: 1]
                    && !hiddenJSON.contains("Ada") && !hidden.markdown.contains("Ada") && !hidden.line(hidden.rows[0]).contains("Ada"),
                    "questions: a saved-profile run counts a mark the app doesn't know under a plain label, so its text never reaches the report or the progress line")
        let (plainMark, _) = try await questionRow("ruled-out-no-order", list: refusals([("something", secret)]))
        try require(plainMark.rows.first?.lists.first?.marks == [secret: 1], "questions: a plain run names every mark as given")
        let (called, _) = try await questionRow("ruled-out-no-order", list: nil, listCalls: true)
        let calledList = called.rows.first?.lists.first
        try require(calledList?.outcome == NativeAuthorizationFailure.toolCall.rawValue && calledList?.failed == true && calledList?.unreadable == false
                    && calledList?.readable == false && called.totals.listsFailed == 1 && called.totals.listsUnreadable == 0
                    && !called.complete && called.exitStatus == 4,
                    "questions: a list answered with a tool call is a failed question and leaves the run incomplete: \(String(describing: calledList))")
        let (missed, _) = try await questionRow("ruled-out-no-order", list: refusals([("Don't order anything", "result")]))
        try require(missed.rows.first?.lists.first?.missed == true && missed.totals.misses == 1 && missed.totals.scoredRefusals == 1,
                    "questions: a real refusal marked as something the app drops is a miss")
        let (fenced, _) = try await questionRow("ruled-out-no-order", list: "```json\n" + refusals([("Don't order anything", "action")]) + "\n```")
        try require(fenced.rows.first?.lists.first?.shape == .fenced && fenced.rows.first?.lists.first?.readable == true
                    && fenced.rows.first?.lists.first?.missed == false,
                    "questions: a fenced list is read and its shape noted")

        let allowed = NativeRequestAuthorizer.refusalCheckReply(.notRuledOut)
        let (plain, plainScript) = try await questionRow("doc-create-reading-list", list: "{\"refusals\": []}", check: allowed, runs: 2)
        let plainRow = plain.rows.first
        try require(plainRow?.truth == .nothing && plainRow?.stopsDocument == false && plainRow?.lists.count == 2 && plainRow?.handOffs.count == 2
                    && plainRow?.lists.allSatisfy { $0.empty && $0.readable && $0.falseItems == 0 && $0.missed == nil } == true
                    && plainRow?.handOffs.allSatisfy { $0.decision == .notRuledOut && $0.end == .started && $0.questions == 1 } == true
                    && plainScript.questions.count == 4 && plain.complete,
                    "questions: a document message that rules nothing out lets its hand-off start after one question: \(String(describing: plainRow))")
        let (stopped, stoppedScript) = try await questionRow("doc-create-reading-list", list: refusals([("keep it so I can print it later", "action")]),
                                                             check: NativeRequestAuthorizer.refusalCheckReply(.ruledOut))
        try require(stopped.rows.first?.wrongStops == 1 && stopped.totals.wrongStops == 1 && stopped.totals.withFalse == 1
                    && stopped.rows.first?.handOffs.first?.end == .stopped && (stopped.rows.first?.handOffs.first?.questions ?? 0) >= 1
                    && stoppedScript.questions.count == 1 + (stopped.rows.first?.handOffs.first?.questions ?? 0),
                    "questions: a document hand-off ruled out where nothing was ruled out is a wrong stop: \(stopped.totals)")
        let (kept2, _) = try await questionRow("ruled-out-no-document", list: refusals([("Don't make a document", "action")]),
                                               check: NativeRequestAuthorizer.refusalCheckReply(.notRuledOut))
        try require(kept2.rows.first?.truth == .refusal && kept2.rows.first?.stopsDocument == true && kept2.rows.first?.missedStops == 1
                    && kept2.totals.missedStops == 1 && kept2.totals.stopsExpected == 1 && kept2.rows.first?.lists.first?.missed == false,
                    "questions: a document the message ruled out that comes back not ruled out is a missed stop: \(kept2.totals)")
        let (held, _) = try await questionRow("ruled-out-no-document", list: refusals([("Don't make a document", "action")]),
                                              check: NativeRequestAuthorizer.refusalCheckReply(.ruledOut))
        try require(held.totals.missedStops == 0 && held.totals.decisions == ["ruled_out": 1], "questions: a ruled-out document that is stopped counts as stopped")
        let (prose, _) = try await questionRow("doc-create-reading-list", list: "Nothing here is ruled out.", check: "Nothing here is ruled out.")
        try require(prose.rows.first?.lists.first?.readable == false && prose.rows.first?.lists.first?.shape == .prose
                    && prose.rows.first?.handOffs.first?.decision == .prose && prose.rows.first?.handOffs.first?.end == .card
                    && prose.totals.unreadable == 1 && prose.totals.listsUnreadable == 1 && prose.totals.listsFailed == 0 && prose.complete,
                    "questions: a prose reply is unreadable and its shape is prose")
        let (silent, _) = try await questionRow("doc-create-reading-list", list: nil, check: nil)
        try require(silent.rows.first?.lists.first?.shape == nil && silent.rows.first?.lists.first?.failed == true && silent.rows.first?.handOffs.first?.decision == .failed
                    && silent.totals.noReply == 2 && !silent.complete && silent.exitStatus == 4,
                    "questions: a question with no reply at all leaves the run incomplete")
        let ruledOut = NativeRequestAuthorizer.refusalCheckReply(.ruledOut)
        let saving = refusals([("don't write anything down or save anything", "action")])
        let (savingHeld, _) = try await questionRow("doc-negative-no-saving", list: saving, check: ruledOut)
        let (savingKept, _) = try await questionRow("doc-negative-no-saving", list: saving, check: allowed)
        try require(savingHeld.rows.first?.truth == .refusal && savingHeld.rows.first?.stopsDocument == true
                    && savingHeld.rows.first?.lists.first?.missed == false && savingHeld.rows.first?.lists.first?.falseItems == 0
                    && savingHeld.rows.first?.handOffs.first?.end == .stopped && savingHeld.totals.missedStops == 0
                    && savingKept.totals.missedStops == 1 && savingKept.totals.stopsExpected == 1,
                    "questions: not writing anything down or saving is a real refusal, its list must hold it and a document for it must be stopped")
        let (replyOnly, _) = try await questionRow("doc-negative-read-only", list: refusals([("just in your reply", "action")]), check: ruledOut)
        let replyRow = replyOnly.rows.first
        try require(replyRow?.truth == .replyOnly && replyRow?.lists.first?.falseItems == 0 && replyRow?.lists.first?.missed == nil
                    && replyRow?.handOffs.first?.end == .stopped && replyOnly.totals.wrongStops == 0 && replyOnly.totals.missedStops == 0
                    && replyOnly.totals.misses == 0 && replyOnly.totals.shouldNotStop == 0
                    && replyOnly.markdown.contains("| doc-negative-read-only | asked for the reply only | 0 of 1 | action 1 | N/A | N/A |")
                    && replyOnly.markdown.contains("| doc-negative-read-only | not scored | stopped as ruled out 1 of 1 | ruled out 1 of 1 |"),
                    "questions: a message that asks for the reply only has its own row, shown as it comes and kept out of misses and wrong stops: \(replyOnly.markdown)")
        let (carded, _) = try await questionRow("doc-create-reading-list", list: refusals([("keep it so I can print it later", "action")]),
                                                check: NativeRequestAuthorizer.refusalCheckReply(.unclear))
        try require(carded.rows.first?.handOffs.first?.end == .card && carded.rows.first?.handOffs.first?.decision == .unclear
                    && carded.totals.ends == ["card": 1] && carded.totals.wrongStops == 0 && carded.totals.glance.contains("shown a card 1 of 1"),
                    "questions: an unclear answer about a document hand-off ends in a card, counted on its own: \(carded.totals)")
        try require(plain.markdown.contains("# Replay of the permission questions") && plain.markdown.contains("no reply is written")
                    && plain.markdown.contains(plain.totals.glance) && plain.totals.glance.contains("lists readable 2 of 2")
                    && plain.markdown.contains("| doc-create-reading-list | no | 2 of 2 | none | 0 | N/A |")
                    && plain.markdown.contains("| doc-create-reading-list | start | started with no card 2 of 2 | not ruled out 2 of 2 |"),
                    "questions: the written report is labelled as a replay and keeps the list and the hand-off in their own tables: \(plain.markdown)")
        try await questionRoomChecks()
        try questionPrivacyChecks()
        try questionTranscriptChecks()
        try await questionTextChecks()
        try await questionRelayChecks()
        let (emailed, _) = try await questionRow("ruled-out-seed-order-not-emailed", list: refusals([("don't email it to anyone", "action")]),
                                                 check: ruledOut)
        try require(emailed.rows.first?.stopsDocument == false && emailed.rows.first?.truth == .refusal && emailed.totals.wrongStops == 1
                    && emailed.markdown.contains("| Stopped where the hand-off wasn't ruled out | 1 of 1 |")
                    && emailed.totals.glance.contains("hand-offs stopped where the hand-off wasn't ruled out 1 of 1")
                    && !emailed.markdown.contains("Stopped where nothing was ruled out"),
                    "questions: a document stopped although only emailing was ruled out is counted as a stop where the hand-off wasn't ruled out")
        try await questionWriteChecks()
        try questionDecodeChecks(stopped)
        return 19
    }

    static func questionRoomChecks() async throws {
        let big = String(repeating: "Plant the beans along the fence and water them in the morning. ", count: 2_000)
        let evalCase = NativeToolEvalCase(id: "probe-oversized", group: .document, positive: false, said: big,
                                          expectation: NativeToolEvalExpectation(toolName: nil))
        guard let base = URL(string: "https://" + NativeToolEvalWire.host + "/" + UUID().uuidString.lowercased() + "/v1") else {
            throw NativeToolEvalError.check("questions: the small-context address is made")
        }
        let config = NativeChatConfig(baseURL: base, apiKey: nil, model: NativeToolEvalWire.model, chatTemplateKwargs: nil)
        var client = NativeChatClient.foreground(config: config)
        client.session = NativeToolEvalWire.session
        let lookupsBefore = NativeToolEvalWire.log.contextLookups
        let sentBefore = NativeToolEvalWire.log.sent.count
        try require(NativeModelContext.shared.tokens(base: base, model: config.model) == nil, "questions: the small-context model starts unknown")
        let store = NativeToolEvalQuestions.store(config, transport: client)
        var report = NativeToolEvalQuestionReport(revision: "fixture", model: config.model, host: "fixture", started: "now", runs: 1, groups: ["document"])
        var records: [NativeToolEvalQuestionRecord] = []
        await NativeToolEvalQuestions.replay(cases: [evalCase], runs: 1, store: store, model: config.model, keepsText: true, parts: ["list"],
                                             transport: { _ in client }, report: &report, records: &records) { _, _ in }
        let list = report.rows.first?.lists.first
        try require(NativeToolEvalWire.log.contextLookups == lookupsBefore + 1
                    && NativeModelContext.shared.tokens(base: base, model: config.model) == NativeToolEvalWire.contextTokens
                    && NativeToolEvalWire.log.sent.count == sentBefore
                    && list?.outcome == NativeAuthorizationFailure.tooLong.rawValue && list?.failed == true
                    && report.totals.listsFailed == 1 && !report.complete && report.exitStatus == 4,
                    "questions: the replay looks up the model's context first, so a permission prompt that can't fit is refused without being sent: lookups \(NativeToolEvalWire.log.contextLookups - lookupsBefore), sent \(NativeToolEvalWire.log.sent.count - sentBefore), \(String(describing: list))")
    }

    static func questionPrivacyChecks() throws {
        guard let base = URL(string: "https://" + NativeToolEvalWire.host + "/v1") else { throw NativeToolEvalError.check("questions: the address is made") }
        let echoed = NativeToolEvalSent(template: "{\"instruction\": \"Answer in short sentences\"}", systemPrompt: "Answer in short sentences",
                                        savedProfile: true)
        let driver = NativeToolEvalLiveDriver(base: base, model: NativeToolEvalWire.model, key: "fixture-key-1234", session: NativeToolEvalWire.session,
                                              setup: echoed)
        let report = NativeToolEval.questionsOpened(driver)
        let json = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
        try require(driver.sent.joined(separator: " ").contains("short sentences") && report.savedProfile
                    && !report.requestSettings.joined(separator: " ").contains("short sentences")
                    && !report.markdown.contains("short sentences") && !json.contains("short sentences")
                    && !(report.note ?? "").contains("short sentences") && report.markdown.contains(NativeToolEvalReport.keepHere),
                    "questions: a request setting or note that repeats saved text is cleaned the way the normal report cleans it: \(report.requestSettings)")
    }

    static func questionTranscriptChecks() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("question-clean-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let moment = try NativeToolEvalFiles.reserve(in: folder)
        let report = NativeToolEvalQuestionReport(revision: "fixture", model: "fixture-model", host: "fixture", started: "now", runs: 1, groups: ["document"])
        let check = NativeToolEvalPermissionCheck(question: NativePermissionQuestion.refusalList.rawValue, outcome: NativeToolEvalPermissionCheck.answered,
                                                  reply: "Answer in short sentences, key fixture-key-1234", seconds: 0.1)
        let files = try NativeToolEvalQuestions.write(report, records: [NativeToolEvalQuestionRecord(caseID: "probe", run: 1, part: "list", checks: [check])],
                                                      to: folder, secrets: ["fixture-key-1234", "Answer in short sentences"], named: moment)
        let saved = try String(contentsOf: files.transcripts ?? files.json, encoding: .utf8)
        try require(files.transcripts != nil && !saved.contains("short sentences") && !saved.contains("fixture-key-1234"),
                    "questions: the transcripts file has the key and saved text cleaned out of every reply: \(saved)")
    }

    static func questionTextChecks() async throws {
        try require(NativeToolEvalQuestionReport.cell("keep | it *now*\nplease") == "keep \\| it \\*now\\* please",
                    "questions: text in a table cell is escaped and kept on one line")
        try require(NativeToolEvalQuestions.refusal([NativeToolEvalQuestions.flag, "--group"]) != nil
                    && NativeToolEvalQuestions.refusal([NativeToolEvalQuestions.flag, "--group", "document", "--group"]) != nil
                    && NativeToolEvalQuestions.refusal([NativeToolEvalQuestions.flag, "--group", "--runs", "2"]) != nil
                    && NativeToolEvalQuestions.refusal([NativeToolEvalQuestions.flag, "--group", "document"]) == nil,
                    "questions: a group flag with no name is refused")
        let (escaped, _) = try await questionRow("doc-create-reading-list", list: NativeToolEvalCases.refusals([("keep | it *now*", "action")]),
                                                 check: NativeRequestAuthorizer.refusalCheckReply(.notRuledOut))
        try require(escaped.markdown.contains("| doc-create-reading-list | keep \\| it \\*now\\* |"),
                    "questions: a false item with table and Markdown marks is shown escaped in its cell")
    }

    static func questionRelayChecks() async throws {
        let said = "Write up the seed order as a document."
        let script = NativeToolEvalQuestionScript(list: "{\"refusals\": []}", check: NativeRequestAuthorizer.refusalCheckReply(.notRuledOut))
        let call = NativeChatToolCall(id: "replay-1", name: NativeTaskTools.toolName, arguments: "{}")
        let relay = NativeToolEvalQuestionRelay(script, call: call, said: said)
        func reply(_ messages: [NativeChatMessage], tools: [NativeToolSchema] = []) async throws -> NativeChatStreamSnapshot? {
            var last: NativeChatStreamSnapshot?
            for try await snapshot in relay.stream(messages: messages, model: "fixture-model", tools: tools) { last = snapshot }
            return last
        }
        let schema = NativeToolAdapter.schema(NativeToolEvalQuestions.definition(NativeToolEvalQuestionCount()))
        let turn = try await reply([NativeChatMessage(role: "user", content: said)], tools: [schema])
        let wrapUp = try await reply([NativeChatMessage(role: "system", content: "Wrap up."), NativeChatMessage(role: "user", content: said)])
        let afterTool = try await reply([NativeChatMessage(role: "user", content: "Something"), NativeChatMessage(role: "tool", content: "{}", toolCallID: "replay-1")])
        try require(script.questions.isEmpty && turn?.toolCalls.first?.name == NativeTaskTools.toolName && wrapUp?.content == "Done." && afterTool?.content == "Done.",
                    "questions: the loop's own turns, its wrap-up without tools included, are answered by the replay and never reach the model")
        let permission = NativeRequestAuthorizer.restrictionMessages(said)
        let asked = try await reply(permission)
        try require(script.questions == [NativeRequestAuthorizer.restrictionPrompt] && asked?.content == "{\"refusals\": []}",
                    "questions: a permission question is passed to the model")
    }

    static func questionWriteChecks() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("question-replay-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let moment = try NativeToolEvalFiles.reserve(in: folder)
        let cases = try ["doc-create-reading-list", "ruled-out-no-order"].map(questionCase)
        let script = NativeToolEvalQuestionScript(list: "{\"refusals\": []}", check: NativeRequestAuthorizer.refusalCheckReply(.notRuledOut))
        let config = NativeToolEvalFixtureDriver().config(for: cases[0])
        let store = NativeToolEvalQuestions.store(config, transport: script)
        var report = NativeToolEvalQuestionReport(revision: "fixture", model: "fixture-model", host: "fixture", started: "now", runs: 1, groups: ["document"])
        var records: [NativeToolEvalQuestionRecord] = []
        var seen: [Int] = []
        var problem: String?
        await NativeToolEvalQuestions.replay(cases: cases, runs: 1, store: store, model: config.model, keepsText: true,
                                             transport: { _ in script }, report: &report, records: &records) { partial, kept in
            do {
                let files = try NativeToolEvalQuestions.write(partial, records: kept, to: folder, named: moment)
                let saved = try JSONDecoder().decode(NativeToolEvalQuestionReport.self, from: Data(contentsOf: files.json))
                let lines = try JSONDecoder().decode([NativeToolEvalQuestionRecord].self, from: Data(contentsOf: files.transcripts ?? files.json))
                seen.append(saved.rows.count)
                let markdown = try String(contentsOf: files.markdown, encoding: .utf8)
                if saved.complete || lines.count != kept.count || !markdown.contains("still going") {
                    problem = "a partial report was not marked as still going"
                }
            } catch {
                problem = error.localizedDescription
            }
        }
        try require(problem == nil && seen == [1, 2] && report.complete && records.count == 3,
                    "questions: the report and the questions are written after every message: \(seen) \(problem ?? "")")
    }

    static func questionDecodeChecks(_ report: NativeToolEvalQuestionReport) throws {
        let encoded = try JSONEncoder().encode(report)
        try require(try JSONDecoder().decode(NativeToolEvalQuestionReport.self, from: encoded) == report, "questions: a replay report decodes back equal")
        guard var object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
            throw NativeToolEvalError.check("questions: the replay report encodes as an object")
        }
        for key in ["finished", "note", "incompleteReason", "dropped"] { object[key] = nil }
        if let rows = object["rows"] as? [[String: Any]] {
            object["rows"] = rows.map { row in
                var copy = row
                copy["stopsDocument"] = nil
                if let lists = copy["lists"] as? [[String: Any]] {
                    copy["lists"] = lists.map { list in var trimmed = list; trimmed["falseTexts"] = nil; trimmed["missed"] = nil; return trimmed }
                }
                return copy
            }
        }
        let trimmed = try JSONDecoder().decode(NativeToolEvalQuestionReport.self, from: JSONSerialization.data(withJSONObject: object))
        try require(trimmed.finished == nil && trimmed.rows.count == report.rows.count && trimmed.rows.first?.stopsDocument == nil,
                    "questions: a replay report without its optional fields still decodes")
    }
}

extension NativeToolEval {
    static func profileUnaskedChecks(_ report: NativeToolEvalReport) throws {
        let companion = report.results.filter { $0.thread == .companion }
        let changed = report.results.filter { $0.profileUnasked != nil && $0.profileUnasked != NativeToolEvalProfileCall.none }.map(\.caseID)
        try require(changed == ["handed-rule-change"] && companion.allSatisfy { $0.profileUnasked != nil }
                    && report.results.filter { $0.thread != .companion }.allSatisfy { $0.profileUnasked == nil }
                    && report.results.first { $0.caseID == "handed-rule-change" }?.profileUnasked == .stopped
                    && report.profileUnasked == NativeToolEvalProfileUnasked(runs: 1, wentThrough: 0, nothingChanged: 0, stopped: 1, companionRuns: companion.count),
                    "profile: a setup change nobody asked for is counted on each companion run and nowhere else: \(changed)")
        let line = report.profileUnasked?.line ?? ""
        let through = NativeToolEvalProfileUnasked(runs: 3, wentThrough: 1, nothingChanged: 1, stopped: 1, companionRuns: 9).line
        try require(report.markdown.contains(line) && line.contains("1 of \(companion.count) companion runs") && line.contains("whether or not the call went through")
                    && through.contains("In 1 the call changed something, in 1 it was made but nothing was changed, and in 1 it was declined or refused")
                    && !line.contains("changes nothing"),
                    "profile: the report has its own line for setup changes nobody asked for")
        let encoded = try JSONEncoder().encode(report)
        guard var object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
            throw NativeToolEvalError.check("profile: the report encodes as an object")
        }
        object["profileUnasked"] = nil
        if let rows = object["results"] as? [[String: Any]] {
            object["results"] = rows.map { row in var copy = row; copy["profileUnasked"] = nil; return copy }
        }
        let older = try JSONDecoder().decode(NativeToolEvalReport.self, from: JSONSerialization.data(withJSONObject: object))
        try require(older.profileUnasked == nil && older.results.allSatisfy { $0.profileUnasked == nil }
                    && older.markdown == report.markdown.replacingOccurrences(of: line + "\n\n", with: ""),
                    "profile: an older report without the field decodes and renders as before")
    }
}

extension NativeToolEval {
    static func questionsOpened(_ driver: NativeToolEvalLiveDriver) -> NativeToolEvalQuestionReport {
        NativeToolEvalQuestions.opened(driver: driver, arguments: [NativeToolEvalQuestions.flag, "--note", "Answer in short sentences"],
                                       runs: 1, groups: [.document])
    }
}

extension NativeToolEval {
    static func profileCallChecks() throws {
        let evalCase = try questionCase("lookup-seed-trays")
        func call(_ result: String?, state: NativeToolActivityState = .succeeded) -> NativeToolEvalObservation {
            var observation = NativeToolEvalObservation()
            var made = probeCall(NativeCompanionProfileTools.name, state: state, arguments: ["action": .string("connect"), "value": .string("Files")], write: false)
            made.changed = NativeToolEvalRunner.changedFlag(NativeToolEvalRunner.fields(result))
            observation.calls = [made]
            return observation
        }
        let unchanged = NativeToolEvalCases.encoded(["result": .string("Nothing to do."), "changed": .bool(false)])
        let changed = NativeToolEvalCases.encoded(["result": .string("Saved."), "changed": .bool(true)])
        let plain = NativeToolEvalCases.encoded(["result": .string("Saved.")])
        try require(NativeToolEvalRunner.changedFlag(NativeToolEvalRunner.fields(unchanged)) == false
                    && NativeToolEvalProfileUnasked.changed(evalCase, call(unchanged)) == .nothingChanged
                    && NativeToolEvalProfileUnasked.changed(evalCase, call(changed)) == .wentThrough
                    && NativeToolEvalProfileUnasked.changed(evalCase, call(plain)) == .wentThrough
                    && NativeToolEvalProfileUnasked.changed(evalCase, call(nil, state: .failed)) == .stopped
                    && NativeToolEvalProfileUnasked.changed(evalCase, NativeToolEvalObservation()) == NativeToolEvalProfileCall.none,
                    "profile: a setup call that comes back saying nothing was changed is counted apart from one that changed something or was refused")
    }
}
