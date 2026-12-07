import Foundation

final class HandedOffProbe: @unchecked Sendable {
    enum Behaviour: Sendable {
        case fail(markFirst: Bool, error: @Sendable () -> Error)
        case hold(@Sendable () -> Void)
        case value(NativeJSONValue)
        case hang
    }

    private let lock = NSLock()
    private var behaviour: Behaviour = .value(.object(["sent": .bool(true)]))
    private var count = 0

    var runs: Int { lock.withLock { count } }
    func set(_ next: Behaviour) { lock.withLock { behaviour = next } }

    func run() async throws -> NativeJSONValue {
        let current = lock.withLock { () -> Behaviour in
            count += 1
            return behaviour
        }
        switch current {
        case .fail(let markFirst, let error):
            if markFirst { NativeToolCallContext.effectStarts() }
            throw error()
        case .value(let value):
            NativeToolCallContext.effectStarts()
            return value
        case .hold(let aside):
            NativeToolCallContext.effectStarts()
            aside()
            throw CancellationError()
        case .hang:
            NativeToolCallContext.effectStarts()
            try await Task.sleep(for: .seconds(30))
            return .null
        }
    }

    var definition: NativeToolDefinition {
        let schema: NativeJSONValue = .object(["type": .string("object"), "properties": .object(["to": .object(["type": .string("string")])])])
        var tool = NativeToolDefinition(id: "probe", name: "probe_send", title: "Send a probe", description: "Send one probe",
                                        parameters: schema, confirmation: .none, isAvailable: { true }, execute: { [self] _ in
            try await run()
        })
        tool.effect = .write
        tool.action = .networkSends
        tool.fixedDestination = true
        return tool
    }
}

final class HandedOffGrantBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: [FolderGrant]
    init(_ value: [FolderGrant]) { self.value = value }
    var current: [FolderGrant] { lock.withLock { value } }
    func set(_ next: [FolderGrant]) { lock.withLock { value = next } }
}

@MainActor
enum HandedOffRefusalSelftest {
    static func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !value() { throw NativeTaskFixture.Failure.assertion(message) }
    }

    struct Folders {
        let root: URL
        let grant: FolderGrant
        let second: FolderGrant
        let outside: String
    }

    static func folders() throws -> Folders {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("handed-off-refusal-" + UUID().uuidString)
        for name in ["shared", "second", "elsewhere"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let grant = try FolderGrant.make(url: root.appendingPathComponent("shared"))
        let second = try FolderGrant.make(url: root.appendingPathComponent("second"))
        let elsewhere = try FolderGrant.make(url: root.appendingPathComponent("elsewhere"))
        return Folders(root: root, grant: grant, second: second, outside: elsewhere.path + "/note.txt")
    }

    nonisolated static func arguments(_ fields: [String: String]) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
    }

    nonisolated static func errorText(_ content: String?) -> String? {
        guard let content, let object = try? JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any] else { return nil }
        return object["error"] as? String
    }

    static func answer(_ model: NativeCompanionScriptedModel, call: String) -> String? {
        for request in model.allRequests.reversed() {
            if let found = request.first(where: { $0.role == "tool" && $0.toolCallID == call }) { return found.content }
        }
        return nil
    }

    static func checkpoint(_ record: NativeTaskRecord) -> NativeCompanionCheckpoint? {
        try? JSONDecoder().decode(NativeCompanionCheckpoint.self, from: record.checkpoint)
    }

    static func asksWhetherItHappened(_ record: NativeTaskRecord) -> Bool {
        record.state == .needsDecision && checkpoint(record)?.pending?.kind == "reconcile"
    }

    static func folderHarness(_ grants: HandedOffGrantBox, alwaysAvailable: Bool = false,
                              script: @escaping @Sendable ([NativeTaskGenerationMessage]) -> NativeTaskGenerationCompletion) throws -> NativeCompanionHarness {
        var harness = try NativeCompanionHarness(rules: [.fileEdits: .act], script: script)
        let rules = harness.rules
        let thread = harness.thread
        let tools = NativeFolderTools.definitions(grants: { grants.current }, ledger: NativeFileChangeLedger(), edits: .ask, trash: .ask, live: { action in
            rules.resolver(for: thread.current, requestText: "").decision(for: action)
        }, alwaysAvailable: alwaysAvailable)
        harness.environment.context = { _, _, _ in
            var context = NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread.current, tools: tools)
            context.sharedFolders = grants.current
            return context
        }
        return harness
    }

    static func settle(_ harness: NativeCompanionHarness, dsh: Bool) async throws -> (record: NativeTaskRecord, asked: Bool) {
        var asked = false
        for _ in 0..<20 {
            let record = dsh ? try await NativeDSHSelftest.step(harness) : try await harness.step()
            if asksWhetherItHappened(record) { asked = true }
            if record.state != .queued { return (record, asked) }
        }
        throw NativeTaskFixture.Failure.assertion("The handed-off work settles")
    }

    static func runDSH() async throws {
        _ = try await outsideThenInside(runners: [true])
        try await repeatAfterCard(dsh: true)
        try await repeatUnresolved(dsh: true)
        print("  handed-off refusals in the DSH runner OK (outside write refused, work goes on, chat's words)")
    }

    static func run() async throws {
        let chatWords = try await outsideThenInside(runners: [false])
        try await outcomeWalk()
        try await uncertainKeepsOneRun()
        try await resumeAfterCrash()
        try await repeatAfterCard(dsh: false)
        try await repeatUnresolved(dsh: false)
        try await refusedRetry()
        try await errorFieldResult()
        try await assignmentNamesFolders()
        try copySweep()
        print("  handed-off refusals OK (outside write refused and work goes on, chat's words \(chatWords.count) chars, every outcome row, uncertain stays on the card, folders in the assignment)")
    }

    static func outsideThenInside(runners: [Bool]) async throws -> String {
        let fixture = try folders()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let why = NativeRuleWhy.folder(.fileEdits, path: fixture.outside)

        let grantsBox = NativeFolderGrantSource()
        grantsBox.set([fixture.grant], for: "conversation")
        let registry = NativeToolRegistry(definitions: NativeFolderTools.definitions(grants: { grantsBox.grants(for: "conversation") }, ledger: NativeFileChangeLedger()))
        let (final, _) = try await NativeWebToolsSelftest.loop(registry, rounds: [
            NativeWebToolsSelftest.call("w1", NativeFolderTools.writeName, arguments(["path": fixture.outside, "content": "x"])),
            NativeWebToolsSelftest.reply("Done."),
        ], enabled: [NativeFolderTools.toolID])
        let chatError = errorText(final?.activities.first?.result)
        try require(chatError == RefusalCopy.forModel(why) && final?.activities.first?.why == why,
                    "Chat answers an outside write with the folder reason: \(chatError ?? "none")")

        for dsh in runners {
            let inside = fixture.grant.path + (dsh ? "/dsh.txt" : "/plain.txt")
            let outside = fixture.outside
            let grants = HandedOffGrantBox([fixture.grant])
            let harness = try folderHarness(grants) { messages in
                let results = NativeCompanionScriptedModel.toolResults(messages)
                if results.isEmpty {
                    return NativeCompanionScriptedModel.call(NativeFolderTools.writeName, arguments(["path": outside, "content": "x"]), id: "outside")
                }
                if results.count == 1 {
                    return NativeCompanionScriptedModel.call(NativeFolderTools.writeName, arguments(["path": inside, "content": "kept"]), id: "inside")
                }
                return NativeCompanionScriptedModel.text("Saved the note inside the shared folder.")
            }
            let id = try harness.create("Save the note")
            let (done, asked) = try await settle(harness, dsh: dsh)
            let runner = dsh ? "DSH" : "plain"
            let effects = try harness.effects(id)
            try require(done.state == .completed && !asked, "\(runner): the work finishes without asking whether the refused write happened")
            try require(FileManager.default.fileExists(atPath: inside) && !FileManager.default.fileExists(atPath: outside),
                        "\(runner): the inside write lands and nothing appears outside")
            let refused = effects.first { $0.proposal.argumentsJSON.contains(outside) }
            let kept = effects.first { $0.proposal.argumentsJSON.contains(inside) }
            try require(effects.count == 2 && refused?.state == .uncertain && refused?.receipt == .object(["observed": .string("absent")])
                        && kept?.state == .completed,
                        "\(runner): the refused write is recorded as not done and the inside write as done: \(effects.map(\.state))")
            let result = try harness.result(done)
            try require(result["kind"] as? String == "companion_report", "\(runner): a result is delivered")
            let heard = errorText(answer(harness.model, call: "outside"))
            try require(heard == chatError, "\(runner): the model hears the same words chat gives: \(heard ?? "none")")
            let notes = checkpoint(done)?.effects ?? []
            try require(notes.contains { $0.outcome == "not done" && $0.reason != nil && $0.reason?.isEmpty == false },
                        "\(runner): the step is noted as not done with its reason")
        }
        return chatError ?? ""
    }

    struct Row {
        let name: String
        let markFirst: Bool
        let chatMarks: Bool
        let chatError: @Sendable () -> Error
        let workError: (@Sendable () -> Error)?
        let chat: NativeChatEffectOutcome
        let work: NativeChatEffectOutcome
        var why: NativeRuleWhy? = nil
    }

    static func outcomeWalk() async throws {
        let forbid = NativeRuleRecord(action: .networkSends, effect: .forbid, statement: "Never send")
        let refusals: [(String, NativeRuleWhy)] = [
            ("folder", NativeRuleWhy.folder(.fileEdits, path: "/Volumes/Example/elsewhere/note.txt")),
            ("setting not allowed", NativeRuleWhy(kind: .unsaved, action: .networkSends, handsOff: true, choice: .handOff, source: .settings)),
            ("chat not allowed", NativeRuleWhy(kind: .unsaved, action: .networkSends, handsOff: true, choice: .handOff, source: .chat)),
            ("saved never", NativeRuleWhy(kind: .rule, action: .networkSends, handsOff: true, rule: NativeRuleWhy.Rule(forbid))),
        ]
        let absent = NativeChatEffectOutcome.absent("refused")
        let unknown = NativeChatEffectOutcome.uncertain("no_receipt")
        var rows: [Row] = [
            Row(name: "stopped", markFirst: false, chatMarks: true, chatError: { CancellationError() }, workError: { CancellationError() },
                chat: .uncertain("stopped"), work: .uncertain("stopped")),
            Row(name: "invalid arguments", markFirst: false, chatMarks: true, chatError: { NativeToolError.invalidArguments("Bed is required") },
                workError: { NativeToolError.invalidArguments("Bed is required") }, chat: absent, work: absent),
            Row(name: "tool refusal", markFirst: false, chatMarks: true, chatError: { NativeToolRefusal(detail: "The valve did not open") },
                workError: { NativeToolRefusal(detail: "The valve did not open") }, chat: absent, work: absent),
            Row(name: "unavailable", markFirst: false, chatMarks: true, chatError: { NativeToolError.unavailable },
                workError: { NativeToolError.unavailable }, chat: absent, work: absent),
            Row(name: "other error before boundary, marking tool", markFirst: false, chatMarks: true, chatError: { NativeToolError.failed("The line was busy") },
                workError: { NativeToolError.failed("The line was busy") }, chat: absent, work: unknown),
            Row(name: "other error, tool that does not mark", markFirst: false, chatMarks: false, chatError: { NativeToolError.failed("The line was busy") },
                workError: { NativeToolError.failed("The line was busy") }, chat: unknown, work: unknown),
            Row(name: "timeout", markFirst: false, chatMarks: true, chatError: { NativeToolError.failed(NativeToolLoop.timedOutMessage) },
                workError: nil, chat: .uncertain("timeout"), work: .uncertain("timeout")),
        ]
        for (name, why) in refusals {
            rows.append(Row(name: "rule refusal, \(name)", markFirst: false, chatMarks: true, chatError: { NativeRuleRefusal(why: why) },
                            workError: { NativeRuleRefusal(why: why) }, chat: absent, work: absent, why: why))
            rows.append(Row(name: "rule refusal, \(name), tool that does not mark", markFirst: false, chatMarks: false, chatError: { NativeRuleRefusal(why: why) },
                            workError: { NativeRuleRefusal(why: why) }, chat: absent, work: absent, why: why))
        }
        let locating: [(String, @Sendable () -> Error)] = [
            ("no folders shared", { NativeFolderAccessError.noGrants }),
            ("relative path with several folders", { NativeFolderAccessError.relativeWithoutAnchor("notes.txt") }),
            ("outside path that escaped the refusal", { NativeFolderAccessError.outsideGrants("/Volumes/Example/elsewhere/note.txt") }),
            ("invalid path", { NativeFolderAccessError.invalidPath("/Volumes/Example/../x") }),
        ]
        for (name, error) in locating {
            rows.append(Row(name: "folder error while locating, \(name)", markFirst: false, chatMarks: false, chatError: error, workError: error,
                            chat: absent, work: absent))
            rows.append(Row(name: "folder error while locating after the boundary, \(name)", markFirst: true, chatMarks: true, chatError: error,
                            workError: error, chat: unknown, work: unknown))
        }
        rows.append(Row(name: "folder error that can follow a partial change", markFirst: false, chatMarks: false,
                        chatError: { NativeFolderAccessError.inTrash("/Volumes/Example/notes") }, workError: { NativeFolderAccessError.inTrash("/Volumes/Example/notes") },
                        chat: unknown, work: unknown))
        rows.append(Row(name: "invalid arguments after the boundary", markFirst: true, chatMarks: true,
                        chatError: { NativeToolError.invalidArguments("Bed is required") }, workError: { NativeToolError.invalidArguments("Bed is required") },
                        chat: absent, work: unknown))
        let after: [(String, @Sendable () -> Error)] = [
            ("tool refusal", { NativeToolRefusal(detail: "The valve did not open") }),
            ("unavailable", { NativeToolError.unavailable }),
            ("rule refusal", { NativeRuleRefusal(why: NativeRuleWhy.folder(.fileEdits, path: "/Volumes/Example/elsewhere/note.txt")) }),
            ("failure", { NativeToolError.failed("The line was busy") }),
            ("transient failure", { NativeToolTransientFailure(detail: "busy") }),
        ]
        for (name, error) in after {
            rows.append(Row(name: "\(name) after the boundary", markFirst: true, chatMarks: true, chatError: error, workError: error, chat: unknown, work: unknown))
        }

        let reached = NativeEffectBoundary()
        reached.mark()
        let invalid = NativeToolError.invalidArguments("Bed is required")
        try require(NativeChatEffects.settlement(for: invalid, boundary: reached, marks: true) == .absent("refused")
                    && NativeChatEffects.settlement(for: invalid, boundary: reached, marks: false, unsureAfterBoundary: true) == .uncertain("no_receipt")
                    && NativeChatEffects.settlement(for: NativeCompanionDeadline(), boundary: reached, marks: false, unsureAfterBoundary: true) == .uncertain("timeout")
                    && NativeChatEffects.settlement(for: CancellationError(), boundary: reached, marks: false, unsureAfterBoundary: true) == .uncertain("stopped"),
                    "Chat keeps a refused input after the start as a clear no; handed-off work reads any error after the start as unsure")
        try require(NativeChatEffects.settlement(for: NativeCompanionStopped(), boundary: NativeEffectBoundary(), marks: false) == .uncertain("stopped")
                    && NativeChatEffects.settlement(for: NativeCompanionDeadline(), boundary: NativeEffectBoundary(), marks: false) == .uncertain("timeout"),
                    "The shared decision reads the handed-off stop and deadline the way chat reads its own")

        for row in rows {
            let chatBoundary = NativeEffectBoundary()
            if row.markFirst { chatBoundary.mark() }
            let chat = NativeChatEffects.settlement(for: row.chatError(), boundary: chatBoundary, marks: row.chatMarks)
            try require(chat == row.chat, "Chat, \(row.name): \(chat)")

            let probe = HandedOffProbe()
            if let workError = row.workError {
                probe.set(.fail(markFirst: row.markFirst, error: workError))
            } else {
                probe.set(.hang)
            }
            var harness = try NativeCompanionHarness(rules: [.networkSends: .act], toolSeconds: 0.3) { messages in
                NativeCompanionScriptedModel.toolResults(messages).isEmpty
                    ? NativeCompanionScriptedModel.call("probe_send", "{\"to\":\"north\"}", id: "probe") : NativeCompanionScriptedModel.text("Finished.")
            }
            let tools = [probe.definition]
            let thread = harness.thread
            harness.environment.context = { _, _, _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread.current, tools: tools) }
            let id = try harness.create("Send the probe")
            let (done, asked) = try await settle(harness, dsh: false)
            let effect = try harness.effects(id).first { $0.proposal.function == "probe_send" }
            switch row.work {
            case .absent:
                try require(done.state == .completed && !asked && effect?.state == .uncertain
                            && effect?.receipt == .object(["observed": .string("absent")]),
                            "Handed off, \(row.name): known not done, no card: \(String(describing: effect?.receipt))")
                if let why = row.why {
                    try require(errorText(answer(harness.model, call: "probe")) == RefusalCopy.forModel(why),
                                "Handed off, \(row.name): the model hears chat's words")
                }
            case .uncertain(let reason):
                try require(asksWhetherItHappened(done) && effect?.state == .uncertain && effect?.receipt == .object(["reason": .string(reason)]),
                            "Handed off, \(row.name): unknown outcome waits on the card with \(reason): \(String(describing: effect?.receipt))")
            case .completed:
                throw NativeTaskFixture.Failure.assertion("Error rows never complete")
            }
            try require(probe.runs == 1, "Handed off, \(row.name): the step ran once")
        }

        let probe = HandedOffProbe()
        let values: [(String, NativeJSONValue, String?)] = [
            ("interrupted result", .object(["command": .string("send"), "timed_out": .bool(true)]), "interrupted_run"),
            ("failed result", .null, "failed_result"),
            ("result with an error field", .object(["ok": .bool(false), "error": .string("unknown verb water")]), "failed_result"),
            ("result with a non-zero exit code", .object(["command": .string("send"), "timed_out": .bool(false), "exit_code": .number(1)]), nil),
            ("normal result", .object(["sent": .bool(true)]), nil),
        ]
        for (name, value, reason) in values {
            let chatValue = NativeToolRepair.resultProblem(probe.definition, value, write: true)?.value ?? value
            let chat = NativeChatEffects.settlement(for: chatValue, toolName: "probe_send")
            if let reason {
                try require(chat == .uncertain(reason), "Chat, \(name): \(chat)")
            } else {
                try require(chat == .completed(value), "Chat, \(name): \(chat)")
            }
            let fixture = HandedOffProbe()
            fixture.set(.value(value))
            var harness = try NativeCompanionHarness(rules: [.networkSends: .act]) { messages in
                NativeCompanionScriptedModel.toolResults(messages).isEmpty
                    ? NativeCompanionScriptedModel.call("probe_send", "{\"to\":\"north\"}", id: "probe") : NativeCompanionScriptedModel.text("Finished.")
            }
            let tools = [fixture.definition]
            let thread = harness.thread
            harness.environment.context = { _, _, _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread.current, tools: tools) }
            let id = try harness.create("Send the probe")
            let (done, asked) = try await settle(harness, dsh: false)
            let effect = try harness.effects(id).first { $0.proposal.function == "probe_send" }
            if let reason {
                try require(asksWhetherItHappened(done) && effect?.receipt == .object(["reason": .string(reason)]),
                            "Handed off, \(name): waits on the card with \(reason)")
            } else {
                try require(done.state == .completed && !asked && effect?.state == .completed, "Handed off, \(name): done, no card")
            }
            try require(fixture.runs == 1, "Handed off, \(name): the step ran once")
        }
    }

    static func probeHarness(_ probe: HandedOffProbe, repeats: Bool = false, choice: NativeRuleChoice = .act) throws -> NativeCompanionHarness {
        var harness = try NativeCompanionHarness(rules: [.networkSends: choice]) { messages in
            let results = NativeCompanionScriptedModel.toolResults(messages)
            if results.isEmpty { return NativeCompanionScriptedModel.call("probe_send", "{\"to\":\"north\"}", id: "probe") }
            if repeats, results.count == 1 { return NativeCompanionScriptedModel.call("probe_send", "{\"to\":\"north\"}", id: "probe-again") }
            return NativeCompanionScriptedModel.text("Finished.")
        }
        let tools = [probe.definition]
        let thread = harness.thread
        harness.environment.context = { _, _, _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread.current, tools: tools) }
        return harness
    }

    static func crashAfterRun(_ harness: NativeCompanionHarness, _ probe: HandedOffProbe) async throws {
        for _ in 0..<12 {
            guard let claimed = try harness.store.claim(workerTypes: ["companion"]) else { throw NativeTaskFixture.Failure.assertion("A step is queued") }
            let model = harness.model
            let result = try await NativeCompanionWorker.step(claimed, environment: harness.environment) { phase, attempt, _, messages, tools, _ in
                try model.complete(phase, attempt, messages, tools)
            }
            if probe.runs > 0 {
                _ = try harness.store.recover()
                return
            }
            _ = try harness.store.commitStep(claimed.id, generation: claimed.generation, step: result)
        }
        throw NativeTaskFixture.Failure.assertion("The step ran before the simulated crash")
    }

    static func resumeAfterCrash() async throws {
        for behaviour in [HandedOffProbe.Behaviour.fail(markFirst: true, error: { NativeToolError.failed("The line dropped") }),
                          .fail(markFirst: true, error: { NativeToolError.invalidArguments("Bed is required") }),
                          .value(.object(["ok": .bool(false), "error": .string("unknown verb water")]))] {
            let probe = HandedOffProbe()
            probe.set(behaviour)
            let harness = try probeHarness(probe)
            let id = try harness.create("Send the probe")
            try await crashAfterRun(harness, probe)
            try require(try harness.effects(id).first { $0.proposal.function == "probe_send" }?.state == .uncertain, "The ledger kept the unknown outcome through the crash")
            let (paused, _) = try await settle(harness, dsh: false)
            try require(asksWhetherItHappened(paused) && probe.runs == 1,
                        "Resuming after a crash asks whether the step happened and never runs it again: runs \(probe.runs)")
            try harness.reply(paused, "it_did_not")
            let (done, _) = try await settle(harness, dsh: false)
            try require(done.state == .completed && probe.runs == 1, "Answering the card finishes without running the step again")
        }
    }

    static func refusedRetry() async throws {
        let fixture = try folders()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let outside = fixture.outside
        let harness = try folderHarness(HandedOffGrantBox([fixture.grant])) { messages in
            let results = NativeCompanionScriptedModel.toolResults(messages)
            if results.count < 2 {
                return NativeCompanionScriptedModel.call(NativeFolderTools.writeName, arguments(["path": outside, "content": "x"]), id: "outside-\(results.count)")
            }
            return .text("That folder isn't shared.")
        }
        let id = try harness.create("Save the note")
        let (done, _) = try await settle(harness, dsh: false)
        let why = NativeRuleWhy.folder(.fileEdits, path: outside)
        let effects = try harness.effects(id)
        try require(done.state == .completed && !FileManager.default.fileExists(atPath: outside) && effects.count == 2
                    && effects.allSatisfy { $0.state == .uncertain && $0.decisionID == nil }
                    && errorText(answer(harness.model, call: "outside-1")) == RefusalCopy.forModel(why),
                    "An outside write the app refused, sent again unchanged, is refused again the same way with no card")
    }

    static func repeatAfterCard(dsh: Bool) async throws {
        let runner = dsh ? "DSH" : "plain"
        for restart in [false, true] {
            for choice in ["it_happened", "it_did_not"] {
                let probe = HandedOffProbe()
                probe.set(.fail(markFirst: true, error: { NativeToolError.invalidArguments("Bed is required") }))
                let harness = try probeHarness(probe, repeats: true)
                let id = try harness.create("Send the probe")
                let (paused, _) = try await settle(harness, dsh: dsh)
                try require(asksWhetherItHappened(paused) && probe.runs == 1, "\(runner): the unsure step waits on the card")
                probe.set(.value(.object(["sent": .bool(true)])))
                try harness.reply(paused, choice)
                if restart { _ = try harness.store.recover() }
                let (done, asked) = try await settle(harness, dsh: dsh)
                let label = "\(runner), \(choice)\(restart ? ", after a restart" : "")"
                if choice == "it_happened" {
                    try require(done.state == .completed && !asked && probe.runs == 1
                                && answer(harness.model, call: "probe-again") == NativeCompanionWorker.message(NativeCompanionWorker.alreadyHappenedAnswer)
                                && (try harness.effects(id)).count == 1,
                                "\(label): the same step sent again under a standing allow is answered as already done and never runs again: runs \(probe.runs)")
                } else {
                    try require(done.state == .completed && probe.runs == 2 && (try harness.effects(id)).filter { $0.state == .completed }.count == 1,
                                "\(label): the person's answer decides; after it didn't happen, the same step under a standing allow goes through the usual checks and runs once more: runs \(probe.runs)")
                }
            }
        }
    }

    static func pendingCall(_ record: NativeTaskRecord) -> String? {
        checkpoint(record)?.pending?.callID
    }

    static func repeatUnresolved(dsh: Bool) async throws {
        let runner = dsh ? "DSH" : "plain"
        for choice in [NativeRuleChoice.ask, .act] {
            for answerGiven in ["it_happened", "it_did_not"] {
                for restart in [false, true] {
                    let label = "\(runner), \(choice), \(answerGiven)\(restart ? ", restart while the card waits" : "")"
                    let probe = HandedOffProbe()
                    probe.set(.fail(markFirst: true, error: { CancellationError() }))
                    let harness = try probeHarness(probe, repeats: true, choice: choice)
                    let id = try harness.create("Send the probe")
                    var (paused, _) = try await settle(harness, dsh: dsh)
                    if choice == .ask, (try? harness.decision(paused))?["digest"] != nil, checkpoint(paused)?.pending?.kind == "approval" {
                        try harness.reply(paused, "approve", digest: try harness.decision(paused)["digest"] as? String)
                        (paused, _) = try await settle(harness, dsh: dsh)
                    }
                    try require(asksWhetherItHappened(paused) && pendingCall(paused) == "probe" && probe.runs == 1,
                                "\(label): a tool that starts and then cancels on its own, while the work goes on, gets the did this happen card for that call right away")
                    if restart {
                        _ = try harness.store.recover()
                        _ = try? await (dsh ? NativeDSHSelftest.step(harness) : harness.step())
                        paused = try harness.store.get(paused.id)
                        try require(asksWhetherItHappened(paused) && probe.runs == 1, "\(label): the card is still waiting after a restart")
                    }
                    probe.set(.value(.object(["sent": .bool(true)])))
                    try harness.reply(paused, answerGiven)
                    var (done, _) = try await settle(harness, dsh: dsh)
                    if answerGiven == "it_happened" {
                        try require(done.state == .completed && probe.runs == 1
                                    && answer(harness.model, call: "probe-again") == NativeCompanionWorker.message(NativeCompanionWorker.alreadyHappenedAnswer),
                                    "\(label): after it happened, the same call again never runs: runs \(probe.runs)")
                    } else {
                        if choice == .ask {
                            try require(done.state == .needsDecision && checkpoint(done)?.pending?.kind == "approval" && pendingCall(done) == "probe-again" && probe.runs == 1,
                                        "\(label): after it didn't happen, the same call again goes through the usual checks, here a card")
                            try harness.reply(done, "approve", digest: try harness.decision(done)["digest"] as? String)
                            (done, _) = try await settle(harness, dsh: dsh)
                        }
                        try require(done.state == .completed && probe.runs == 2 && (try harness.effects(id)).filter { $0.state == .completed }.count == 1,
                                    "\(label): after it didn't happen, the same call runs once through the usual checks: runs \(probe.runs)")
                    }
                }
            }
        }

        let probe = HandedOffProbe()
        let harness = try probeHarness(probe, repeats: true, choice: .act)
        let id = try harness.create("Send the probe")
        let store = harness.store
        probe.set(.hold({ _ = try? store.pause(id) }))
        var record = try await settle(harness, dsh: dsh).record
        try require(record.state == .paused && probe.runs == 1 && (try harness.effects(id)).first { $0.proposal.function == "probe_send" }?.state == .uncertain,
                    "\(runner): work set aside while a change was running keeps that change unsure, with no card yet: \(record.state)")
        probe.set(.value(.object(["sent": .bool(true)])))
        _ = try store.unpause(id)
        record = try await settle(harness, dsh: dsh).record
        try require(asksWhetherItHappened(record) && pendingCall(record) == "probe-again" && probe.runs == 1,
                    "\(runner): the same call sent again after picking the work back up asks whether the earlier change happened, never for approval to run it")
        try harness.reply(record, "it_happened")
        record = try await settle(harness, dsh: dsh).record
        try require(record.state == .completed && probe.runs == 1
                    && answer(harness.model, call: "probe-again") == NativeCompanionWorker.message("The person checked and confirmed this happened. Do not repeat it."),
                    "\(runner): once the person says it happened, the repeat is answered from that and nothing runs again")
    }

    static func errorFieldResult() async throws {
        let probe = HandedOffProbe()
        probe.set(.value(.object(["ok": .bool(false), "error": .string("unknown verb water")])))
        let harness = try probeHarness(probe)
        let id = try harness.create("Send the probe")
        let (paused, _) = try await settle(harness, dsh: false)
        let effect = try harness.effects(id).first { $0.proposal.function == "probe_send" }
        try require(asksWhetherItHappened(paused) && effect?.state == .uncertain && effect?.receipt == .object(["reason": .string("failed_result")]),
                    "A write whose result carries an error pauses on the card and is never recorded as done: \(String(describing: effect?.state))")
        _ = try harness.store.recover()
        _ = try? await harness.step()
        let waiting = try harness.store.get(paused.id)
        try require(asksWhetherItHappened(waiting) && probe.runs == 1, "Resuming keeps the card and never runs it again")
        try harness.reply(waiting, "it_happened")
        let (done, _) = try await settle(harness, dsh: false)
        try require(done.state == .completed && probe.runs == 1, "Answering the card finishes with one run")
    }

    static func uncertainKeepsOneRun() async throws {
        for choice in ["it_happened", "it_did_not"] {
            let probe = HandedOffProbe()
            probe.set(.fail(markFirst: true, error: { NativeToolError.failed("The line dropped") }))
            var harness = try NativeCompanionHarness(rules: [.networkSends: .act]) { messages in
                NativeCompanionScriptedModel.toolResults(messages).isEmpty
                    ? NativeCompanionScriptedModel.call("probe_send", "{\"to\":\"north\"}", id: "probe") : NativeCompanionScriptedModel.text("Finished.")
            }
            let tools = [probe.definition]
            let thread = harness.thread
            harness.environment.context = { _, _, _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread.current, tools: tools) }
            _ = try harness.create("Send the probe")
            let (paused, _) = try await settle(harness, dsh: false)
            try require(asksWhetherItHappened(paused) && probe.runs == 1, "An error after the step started waits on the card")
            _ = try harness.store.recover()
            _ = try? await harness.step()
            let waiting = try harness.store.get(paused.id)
            try require(asksWhetherItHappened(waiting) && probe.runs == 1, "Recovering while the card waits keeps the card and never runs the step again")
            try harness.reply(waiting, choice)
            let (done, _) = try await settle(harness, dsh: false)
            try require(done.state == .completed && probe.runs == 1, "Answering \(choice) finishes without running the step again")
        }
    }

    static func assignmentNamesFolders() async throws {
        let fixture = try folders()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let none = try folderHarness(HandedOffGrantBox([])) { _ in .text("Nothing to do.") }
        _ = try none.create("Look around")
        _ = try await settle(none, dsh: false)
        let noneSystem = none.model.allRequests.first?.first?.content ?? ""
        try require(noneSystem.contains(NativeFolderTools.workNoFolders), "With no folders the assignment says file paths can't be used")

        let grants = HandedOffGrantBox([fixture.grant, fixture.second])
        let target = fixture.second.path + "/later.txt"
        let unshare = fixture.grant
        let harness = try folderHarness(grants) { messages in
            if NativeCompanionScriptedModel.toolResults(messages).isEmpty {
                grants.set([unshare])
                return NativeCompanionScriptedModel.call(NativeFolderTools.writeName, arguments(["path": target, "content": "x"]), id: "later")
            }
            return .text("The folder was no longer shared.")
        }
        let id = try harness.create("Save a note in the second folder")
        let (done, asked) = try await settle(harness, dsh: false)
        let system = harness.model.allRequests.first?.first?.content ?? ""
        try require(system.contains(NativeFolderTools.workFolderNote([fixture.grant, fixture.second])) && system.contains(fixture.second.path)
                    && !system.contains(NativeFolderTools.workNoFolders),
                    "The assignment lists the folders the work can use")
        let effects = try harness.effects(id)
        try require(done.state == .completed && !asked && !FileManager.default.fileExists(atPath: target)
                    && effects.first { $0.proposal.argumentsJSON.contains(target) }?.receipt == .object(["observed": .string("absent")]),
                    "A folder named in the assignment and then un-shared is still refused")
        try require(errorText(answer(harness.model, call: "later")) == RefusalCopy.forModel(NativeRuleWhy.folder(.fileEdits, path: target)),
                    "The un-shared folder's refusal reaches the model in chat's words")
        let later = harness.model.allRequests.last?.first?.content ?? ""
        try require(!later.contains(fixture.second.path), "The next round's assignment no longer lists the un-shared folder")

        let all = HandedOffGrantBox([fixture.grant])
        let lost = fixture.grant.path + "/gone.txt"
        let emptied = try folderHarness(all, alwaysAvailable: true) { messages in
            if NativeCompanionScriptedModel.toolResults(messages).isEmpty {
                all.set([])
                return NativeCompanionScriptedModel.call(NativeFolderTools.writeName, arguments(["path": lost, "content": "x"]), id: "gone")
            }
            return .text("No folder was shared any more.")
        }
        let emptiedID = try emptied.create("Save a note")
        let (emptiedDone, emptiedAsked) = try await settle(emptied, dsh: false)
        try require(emptiedDone.state == .completed && !emptiedAsked && !FileManager.default.fileExists(atPath: lost)
                    && (try emptied.effects(emptiedID)).first { $0.proposal.argumentsJSON.contains(lost) }?.receipt == .object(["observed": .string("absent")])
                    && errorText(answer(emptied.model, call: "gone")) == "Not done: " + (NativeFolderAccessError.noGrants.errorDescription ?? ""),
                    "Un-sharing every folder mid-run makes the next file step not done, with no card: \(answer(emptied.model, call: "gone") ?? "none")")
    }

    static func copySweep() throws {
        let grant = FolderGrant(path: "/Volumes/Example/Projects", name: "Projects", readOnly: true)
        let texts = [NativeFolderTools.workNoFolders, NativeFolderTools.workFolderNote([grant]), NativeFolderTools.workFolderNote([])]
        let pronouns = ["he", "she", "his", "her", "hers", "him"]
        for text in texts {
            let words = text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
            try require(!text.contains("Ve" + "ra") && !text.contains("\u{2014}") && !words.contains(where: pronouns.contains),
                        "The new wording stays plain: \(text)")
        }
    }
}
