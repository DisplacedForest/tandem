import Foundation

enum NativeKeptAssignmentSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Kept assignment: " + message) }
    }

    static let limit = "Don't email anyone about this, not even the neighbours."
    static let assignment = "Find out which seed packets are missing and write up what to reorder."

    @MainActor
    static func run() async throws {
        try text()
        try await bridge()
    }

    static func text() throws {
        let refusals = NativeCarriedRefusals(items: [limit])
        let kept = NativeAskedRequest.kept(assignment: assignment, refusals: refusals) ?? ""
        try require(kept.hasPrefix(NativeAskedRequest.keptLead) && kept.contains(CompanionTalkTools.quoted(assignment))
                    && kept.contains(NativeAskedRequest.ruledOutLead) && kept.contains("- " + CompanionTalkTools.quoted(limit)),
                    "the assignment and each limit are there word for word")
        let plain = NativeAskedRequest.kept(assignment: assignment, refusals: nil) ?? ""
        try require(plain.contains(CompanionTalkTools.quoted(assignment)) && !plain.contains(NativeAskedRequest.ruledOutLead)
                    && NativeAskedRequest.kept(assignment: assignment, refusals: .unread)?.contains(NativeAskedRequest.ruledOutLead) == false,
                    "with no limits the section for them is left out")
        try require(NativeAskedRequest.kept(assignment: "  \n ", refusals: refusals) == nil, "with nothing asked there is no block")
        let long = String(repeating: "Check every shelf. ", count: 600)
        let cut = NativeAskedRequest.kept(assignment: long, refusals: refusals) ?? ""
        try require(cut.contains(NativeAskedRequest.keptAssignmentCut) && cut.utf8.count < NativeAskedRequest.keptAssignmentBytes + 1_024
                    && cut.contains("- " + CompanionTalkTools.quoted(limit)), "a very long assignment is shortened and says so, and the limits stay whole")
    }

    @MainActor
    static func queue(_ harness: NativeCompanionHarness) throws {
        let dot = try NativeCompanionTaskPayload(assignment: assignment, mode: "manual", refusals: NativeCarriedRefusals(items: [limit]), readsMessage: true)
        let binding = NativeTaskAdmissionBinding(id: "reserve", admissionBase: URL(string: "https://provider.test/v1")!, enrollmentDigest: "digest",
                                                 outputTokens: 4096, contextTokens: 32768)
        let payload = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(dot: dot), nativeBinding: binding)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        _ = try harness.store.create(workerType: "companion", payload: try NativeTaskStore.canonical(try encoder.encode(payload)),
                                     idempotencyKey: UUID().uuidString)
    }

    static func request(_ system: String, user: String, purpose: String? = nil, id: String) throws -> Data {
        var object: [String: Any] = ["id": id, "messages": [["role": "system", "content": "Runtime preamble.\n\n" + system + "\n\nRuntime tools."],
                                                            ["role": "user", "content": user]],
                                     "tools": [], "toolChoice": "auto"]
        if let purpose { object["purpose"] = purpose }
        return try JSONSerialization.data(withJSONObject: object)
    }

    @MainActor
    static func bridge() async throws {
        let harness = try NativeCompanionHarness(rules: [:]) { _ in .text("Done.") }
        try queue(harness)
        let seen = NativeRulePromptRecorder()
        let model = harness.model
        guard let task = try harness.store.claim(workerTypes: ["companion"]) else { throw NativeTaskFixture.Failure.assertion("A step is queued") }
        let started = NativeTypedText()
        let first = NativeTypedText()
        let summary = "Summary of earlier steps: the shed was checked and two packets were found."
        let driver: NativeDSHWorker.Driver = { start, call in
            let system = try NativeRulePromptSelftest.capture(start)
            started.value = system
            if let object = try JSONSerialization.jsonObject(with: start) as? [String: Any] { first.value = object["prompt"] as? String }
            _ = try await call(try request(system, user: "Assignment: " + assignment, id: "first"))
            _ = try await call(try request(system, user: "Earlier steps to summarize.", purpose: "compaction", id: "squeeze"))
            _ = try await call(try request(system, user: summary, id: "after"))
            return try JSONSerialization.data(withJSONObject: ["type": "final", "snapshot": ["log": [:]], "content": "Done."])
        }
        let stepped = try await NativeDSHWorker.step(task, environment: harness.environment, driver: driver) { phase, attempt, ordinal, messages, tools, _ in
            seen.note(messages)
            return try model.complete(phase, attempt + "-\(ordinal)", messages, tools)
        }
        let quoted = "- " + CompanionTalkTools.quoted(limit)
        let requests = Array(seen.requests.prefix(3))
        let systems = requests.map { $0.first { $0.role == "system" }?.content ?? "" }
        try require(stepped.state != .failed && requests.count == 3, "every request reaches the model: \(requests.count)")
        try require(started.value?.contains(NativeAskedRequest.keptLead) == true && started.value?.contains(quoted) == true,
                    "each start of the worker, the first and every resume, builds the kept assignment into its instructions")
        try require(first.value?.contains(quoted) == true, "the first message still carries the assignment and its limits as before")
        try require(systems[1].contains(NativeAskedRequest.keptLead) && systems[1].contains(quoted) && systems[1].contains(CompanionTalkTools.quoted(assignment)),
                    "the summarizer's own request holds the assignment and its limits")
        try require(requests[2].last?.content == summary && !requests[2].contains { $0.role == "user" && $0.content.contains(limit) },
                    "after the compaction the conversation holds only the summary, with the limit gone from it")
        try require(systems[2].contains(NativeAskedRequest.keptLead) && systems[2].contains(quoted) && systems[2].contains(CompanionTalkTools.quoted(assignment)),
                    "and the next request still has the assignment and its limits word for word")
    }
}
