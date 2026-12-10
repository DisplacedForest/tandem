import Foundation
import GRDB

@MainActor
enum NativeAskedRequestSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Whole request: " + message) }
    }

    nonisolated static let last = "Put the spare seed packets on the last table."
    nonisolated static let typed = "Plan the seed swap for Saturday: the tables, the sign-up sheet and the volunteers. " + last + " Don't email the garden club."
    nonisolated static let refused = "email the garden club"
    nonisolated static let objective = "Plan the seed swap"
    nonisolated static let summary = "The seed swap needs tables, with spare packets on the last one."
    nonisolated static let contextTokens = 32_768

    static func run() async throws {
        try savedShape()
        try await lookup()
        for kind in ["research", "document"] {
            try await reaches(kind, typed, relaunch: false)
            try await reaches(kind, String(repeating: "Keep the garden notes. ", count: 13_000) + typed, relaunch: false)
            try await reaches(kind, String(repeating: "Keep the garden notes. ", count: 13_000) + typed, relaunch: true)
            try await unmarked(kind)
            try await edited(kind)
            try await hugeMessage(kind)
            try await savedRules(kind)
        }
        try await outlineRoom()
        try await companion()
        for place in [ReplyClaimEveryChatSelftest.Place.ordinary, .project] { try await handedOff(place) }
        print("  whole request in handed-off work OK (research, documents and companion work read the typed message and what it ruled out, long messages are shortened or left out, a restart keeps both, older work and messages nobody typed are unchanged)")
    }

    static func encoded(_ request: NativeResearchTaskRequest) throws -> Data {
        try NativeTaskCreateRequest(request: request, idempotencyKey: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!).encoded()
    }

    static func savedShape() throws {
        for kind in ["research", "document"] {
            let plain = try NativeResearchTaskRequest(objective: objective, deliverables: ["Tables"], workerType: kind)
            try require(!String(decoding: try encoded(plain), as: UTF8.self).contains("refusals"), "\(kind) work without the list is saved as before")
            let marked = try plain.ruling(out: NativeCarriedRefusals(items: [refused]))
            let body = try encoded(marked)
            let read = try JSONDecoder().decode(NativeTaskCreateRequest.self, from: body)
            try require(read.payload.refusals?.items == [refused] && !String(decoding: body, as: UTF8.self).contains(last), "\(kind) work saves what was ruled out and never the message")
            try require(try JSONDecoder().decode(NativeResearchTaskRequest.self, from: nativeTaskEncoded(marked)) == marked
                        && JSONDecoder().decode(NativeResearchTaskRequest.self, from: nativeTaskEncoded(plain)) == plain, "both shapes read back as they were saved")
            let shown = read.payload.reading(typed)
            try require(try nativeTaskEncoded(shown).range(of: Data("\"words\"".utf8)) == nil, "the message has no saved field of its own")
        }
        let old = try NativeCompanionTaskPayload(assignment: objective, mode: "manual", said: typed, refusals: NativeCarriedRefusals(items: [refused]))
        let new = try NativeCompanionTaskPayload(assignment: objective, mode: "manual", said: typed, readsMessage: true)
        try require(!String(decoding: try nativeTaskEncoded(old), as: UTF8.self).contains("reads_message"), "older companion work is saved as before")
        try require(try JSONDecoder().decode(NativeCompanionTaskPayload.self, from: nativeTaskEncoded(new)).readsMessage, "new companion work is marked")
        let scheduled = try NativeCompanionTaskPayload(assignment: objective, mode: "scheduled", scheduleID: UUID().uuidString, readsMessage: true)
        try require(!scheduled.readsMessage, "scheduled work has no typed message to read")
    }

    static func origin(_ repository: LocalChatRepository, _ text: String, eligible: Bool = true) throws -> NativeTaskOrigin {
        let conversation = Conversation(id: UUID().uuidString, title: "Seed swap", messages: [], updatedAt: Date())
        let user = Message(role: .user, text: text)
        let assistant = Message(role: .assistant, text: "", state: .streaming)
        try repository.saveConversation(conversation)
        try repository.saveMessage(user, conversationID: conversation.id, ordinal: 0)
        try repository.saveMessage(assistant, conversationID: conversation.id, ordinal: 1)
        try repository.database.write { db in
            try db.execute(sql: """
                INSERT INTO native_conversation_turns (id, conversation_id, user_message_id, assistant_message_id, mode, state, created_at, record_json)
                VALUES (?, ?, ?, ?, 'chat', 'complete', 0, ?)
                """, arguments: [UUID().uuidString, conversation.id, user.id.uuidString, assistant.id.uuidString, "{\"preferenceEligible\":\(eligible)}"])
        }
        return NativeTaskOrigin(conversationID: conversation.id, userMessageID: user.id, assistantMessageID: assistant.id)
    }

    static func harness(_ repository: LocalChatRepository, _ recorder: NativeTaskJobRecorder, tokens: Int = contextTokens, output: Int? = nil,
                        rules: String? = nil, verbose: Bool = false, outline: [NativeDocumentSection]? = nil) throws -> NativeTaskEngineHarness {
        let database = repository.database
        let search = NativeResearchSearch { _, _ in
            [NativeResearchSource(n: 0, title: "Seed swap guide", url: "https://garden.test/swap", content: "Volunteers need a table.")]
        }
        return try NativeTaskEngineHarness.makeTurns(repository: repository, counter: NativeTaskEngineCounter(), search: search, identity: { task in
            var base = NativeWorkerIdentity(assistantName: nil, ownerName: nil)
            if let rules { base.readRules = { rules } }
            return NativeAskedRequest.identity(base, payload: try? JSONDecoder().decode(NativeResearchTaskPayload.self, from: task.payload),
                                        taskID: task.id, database: database)
        }, profileOutputLimit: output, profileContextTokens: tokens) { job in
            await recorder.record(job)
            if verbose, job.phase.hasPrefix("condense") {
                let long = String(repeating: "Keep every note. ", count: 320)
                return .text(job.messages.first?.content.contains("JSON") == true || job.messages.first?.content.contains("{\"text\"") == true ? "{\"text\":\"" + long + "\"}" : long)
            }
            if job.phase.hasPrefix("condense") { return .text(job.messages.first?.content.contains("JSON") == true ? "{\"text\":\"" + summary + "\"}" : summary) }
            if job.phase == "plan" { return .text(#"{"subquestions":["Which tables are needed?"]}"#) }
            if job.phase == "review" { return .text("{}") }
            if job.phase == "outline" {
                if let outline { return .text(String(decoding: try nativeTaskEncoded(["sections": outline]), as: UTF8.self)) }
                return SectionTextFixture.plan(["Tables"])
            }
            if job.phase.hasPrefix("draft") || job.phase.hasPrefix("revise") { return .text("Set out six tables and a sign-up sheet.") }
            return .text("Volunteers need a table [1].")
        }
    }

    static func lookup() async throws {
        for (eligible, removed) in [(true, false), (false, false), (true, true)] {
            let repository = try LocalChatRepository(inMemory: true)
            let recorder = NativeTaskJobRecorder()
            let active = try harness(repository, recorder)
            try await active.start()
            let origin = try origin(repository, typed, eligible: eligible)
            let request = try NativeResearchTaskRequest(objective: objective, deliverables: []).ruling(out: NativeCarriedRefusals(items: [refused]))
            let reference = try await active.service.submit(origin: origin, request: request, profile: active.profile)
            try require(try await active.wait { try active.state(reference) == .completed }, "the work finishes")
            await active.stop()
            guard let id = try repository.taskReference(id: reference.id)?.remoteTaskID else { throw NativeTaskFixture.Failure.assertion("The work has an id") }
            if removed { try repository.deleteConversation(origin.conversationID) }
            let found = NativeAskedRequest.typed(taskID: id, database: repository.database)
            try require(found == (eligible && !removed ? typed : nil), "only a message the person typed, in a chat that still exists, is read: \(String(describing: found))")
        }
    }

    static func reaches(_ kind: String, _ words: String, relaunch: Bool) async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let recorder = NativeTaskJobRecorder()
        let first = try harness(repository, recorder)
        try await first.start()
        let request = try NativeResearchTaskRequest(objective: objective, deliverables: ["A table plan"], workerType: kind).ruling(out: NativeCarriedRefusals(items: [refused]))
        let reference = try await first.service.submit(origin: try origin(repository, words), request: request, profile: first.profile)
        var active = first
        if relaunch {
            let started = ContinuousClock.now
            while await recorder.all().isEmpty, started.duration(to: .now) < .seconds(30) { try await Task.sleep(for: .milliseconds(5)) }
            await first.crash()
            active = try harness(repository, recorder)
            try await active.start()
            try require(try await active.wait { [.completed, .needsDecision].contains(try active.state(reference)) }, "\(kind) settles after a restart")
            if try active.state(reference) == .needsDecision { await active.tracker.retry(reference.id) }
        }
        try require(try await active.wait { try active.state(reference) == .completed }, "\(kind) finishes")
        await active.stop()
        let jobs = await recorder.all()
        let long = words.utf8.count > 100_000
        let parts = jobs.filter { $0.phase.hasPrefix("condense") }
        let writing = jobs.filter { ["plan", "synthesize", "outline"].contains($0.phase) || $0.phase.hasPrefix("draft") || $0.phase.hasPrefix("revise") }
        func text(_ job: NativeTaskGenerationJob) -> String { job.messages.map(\.content).joined(separator: "\n") }
        try require(writing.count >= 2 && writing.allSatisfy { text($0).contains(refused) }, "every planning and writing request in \(kind) says what was ruled out")
        if long {
            try require(parts.map(text).joined().contains(last) && writing.allSatisfy { text($0).contains(summary) && !text($0).contains("Keep the garden notes. Keep") },
                        "a long message is shortened for \(kind), its last sentence included, and never sent whole again")
        } else {
            try require(parts.isEmpty && writing.allSatisfy { text($0).contains(last) }, "every planning and writing request in \(kind) has the whole message")
            try require(writing.allSatisfy { job in
                guard kind == "document" else { return !text(job).contains("- " + NativeAskedRequest.wordsLead) }
                let context = job.messages.last.flatMap { try? JSONSerialization.jsonObject(with: Data($0.content.utf8)) as? [String: Any] }
                return context?["inputs"] as? [String] == ["A table plan"] && (context?["request"] as? String)?.hasPrefix(NativeAskedRequest.wordsLead) == true
            }, "the message has its own place in \(kind), outside what's listed to deliver or write from")
        }
        let policy = NativeResourcePolicy(contextTokens: contextTokens, outputTokens: nil, reasoning: false)
        try require(jobs.allSatisfy { policy.fits($0.messages) }, "every \(kind) request fits the model")
        let saved = try repository.taskReference(id: reference.id)?.snapshot?.result
        try require(saved?.report.contains("Keep the garden notes") == false && saved?.report.contains(NativeAskedRequest.wordsLead) == false, "the result doesn't repeat the message")
    }

    static func edited(_ kind: String) async throws {
        let marked = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(objective: objective, deliverables: [], workerType: kind).ruling(out: .unread))
        let before = marked.reading(typed)
        try require(before.key("one") == marked.reading(typed).key("one") && before.key("one") != marked.reading(typed + " On Sunday.").key("one") && marked.reading(nil).key("one") == "one",
                    "an edited message asks again instead of clashing with the saved answer, and work without a message keeps its key")
        try require(before.key(UUID().uuidString).utf8.count == before.key("one").utf8.count && before.key("one") != before.key("two"), "the key keeps its length after a retry and still tells tries apart")
        let huge = String(repeating: "a", count: 760_000)
        try require(marked.reading(huge).deliverables.isEmpty && marked.reading(huge).words == nil, "a message too big for saved progress is left out, as on older work")
    }

    static func hugeMessage(_ kind: String) async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let recorder = NativeTaskJobRecorder()
        let active = try harness(repository, recorder)
        try await active.start()
        for (size, notes) in [(400_000, 0), (425_000, 240_000), (458_000, 240_000), (760_000, 0)] {
            let request = try NativeResearchTaskRequest(objective: objective, deliverables: notes == 0 ? [] : [String(repeating: "b", count: notes)], workerType: kind)
                .ruling(out: NativeCarriedRefusals(items: [refused]))
            let reference = try await active.service.submit(origin: try origin(repository, String(repeating: "a", count: size) + typed), request: request, profile: active.profile)
            try require(try await active.wait { try active.state(reference) == .completed }, "\(kind) with a \(size) byte message and \(notes) bytes of notes finishes")
        }
        await active.stop()
        if kind == "document" {
            let crowded = NativeTaskStepResult(state: .queued, checkpoint: Data(repeating: 32, count: NativeTaskStore.maximumCheckpointBytes), event: "progress")
            let task = try NativeTaskStore(database: repository.database).create(workerType: "document",
                payload: nativeTaskEncoded(NativeResearchTaskPayload(request: NativeResearchTaskRequest(objective: objective, deliverables: [], workerType: "document"))), idempotencyKey: UUID().uuidString)
            let again = try NativeDocumentWorker.guarded(crowded, task: task, reading: true)
            let left = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: again.checkpoint).messageLeftOut
            try require(again.state == .queued && left == true, "progress that grew too large with the message starts over without it")
            try require(try NativeDocumentWorker.guarded(crowded, task: task).state == .failed, "without a message it ends as before")
        }
    }

    static func savedRules(_ kind: String) async throws {
        let rules = NativeRulePrompt.header + "\n- " + String(repeating: "Never order seeds without asking. ", count: 60)
        for (words, deliverables, verbose) in [(560, 0, false), (260, 10_000, false), (1_300, 0, false), (1_300, 0, true)] {
            let repository = try LocalChatRepository(inMemory: true)
            let recorder = NativeTaskJobRecorder()
            let active = try harness(repository, recorder, tokens: 8_192, output: 2_048, rules: rules, verbose: verbose)
            try await active.start()
            let request = try NativeResearchTaskRequest(objective: objective, deliverables: deliverables == 0 ? [] : [String(repeating: "Six tables. ", count: deliverables / 12)], workerType: kind)
                .ruling(out: NativeCarriedRefusals(items: [refused]))
            let reference = try await active.service.submit(origin: try origin(repository, String(repeating: "Keep the garden notes. ", count: words) + typed), request: request, profile: active.profile)
            let finished = try await active.wait(seconds: 30) { try active.state(reference) == .completed }
            await active.stop()
            let jobs = await recorder.all()
            try require(finished, "\(kind) with saved rules finishes on a small model: \(words), \(deliverables), \(verbose), \(jobs.map(\.phase).suffix(6))")
            try require(jobs.contains { $0.phase.hasPrefix("condense") }, "the message is shortened sooner when rules need the room: \(kind), \(words), \(deliverables), \(jobs.map { $0.phase + " " + String($0.messages.map(\.content).joined().utf8.count) })")
            let final = jobs.last { ["synthesize", "outline"].contains($0.phase) }?.messages.map(\.content).joined() ?? ""
            try require(final.contains(refused) && (!verbose || !final.contains(NativeAskedRequest.wordsLead)), "a message that can't be shortened enough is dropped, and what was ruled out stays")
        }
    }

    static func outlineRoom() async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let recorder = NativeTaskJobRecorder()
        let words = String(repeating: "a", count: 4_000)
        let outline = [NativeDocumentSection(heading: "Plan", instructions: String(repeating: "b", count: 21_000))]
        let active = try harness(repository, recorder, tokens: 8_192, output: 4_096, outline: outline)
        try await active.start()
        let request = try NativeResearchTaskRequest(objective: "Write a plan", deliverables: [], workerType: "document", title: "Plan")
            .ruling(out: NativeCarriedRefusals(items: [refused]))
        let reference = try await active.service.submit(origin: try origin(repository, words), request: request, profile: active.profile)
        let finished = try await active.wait { try active.state(reference) == .completed }
        await active.stop()
        try require(finished, "a plan that fits only without the message finishes")
        guard let id = try repository.taskReference(id: reference.id)?.remoteTaskID else { throw NativeTaskFixture.Failure.assertion("The work has an id") }
        let task = try active.engine.store.get(id)
        let payload = try JSONDecoder().decode(NativeResearchTaskPayload.self, from: task.payload)
        let identity = NativeAskedRequest.identity(NativeWorkerIdentity(assistantName: nil, ownerName: nil), payload: payload, taskID: id, database: repository.database)
        let policy = NativeResourcePolicy(payload.nativeBinding)
        var planned = NativeDocumentCheckpoint()
        planned.outline = outline
        planned.phase = NativeDocumentPhase.draft.rawValue
        try require(!NativeDocumentWorker.sendable(payload: payload.reading(words), checkpoint: planned, identity: identity, fits: policy.fits)
                    && NativeDocumentWorker.sendable(payload: payload, checkpoint: planned, identity: identity, fits: policy.fits),
                    "the same accepted outline fits drafting only without the message")
        let checkpoint = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: task.checkpoint)
        let jobs = await recorder.all()
        func text(_ job: NativeTaskGenerationJob) -> String { job.messages.map(\.content).joined(separator: "\n") }
        try require(checkpoint.messageLeftOut == true && jobs.map(\.phase) == ["outline", "outline", "draft-0", "revise-0"],
                    "the document restarts once before drafting, without asking for a shorter outline")
        try require(jobs.first.map(text)?.contains(words) == true && jobs.allSatisfy { text($0).contains(refused) }
                    && jobs.dropFirst().allSatisfy { !text($0).contains(words) && !text($0).contains(NativeAskedRequest.wordsLead) },
                    "the final planning and writing requests keep what was ruled out and leave out the message")
        try require(jobs.allSatisfy { policy.fits($0.messages) }, "every request in the restarted document fits")
    }

    static func unmarked(_ kind: String) async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let recorder = NativeTaskJobRecorder()
        let active = try harness(repository, recorder)
        try await active.start()
        let reference = try await active.service.submit(origin: try origin(repository, typed), request: NativeResearchTaskRequest(objective: objective, deliverables: [], workerType: kind),
                                                        profile: active.profile)
        try require(try await active.wait { try active.state(reference) == .completed }, "older \(kind) finishes")
        await active.stop()
        let all = await recorder.all().flatMap { $0.messages.map(\.content) }.joined()
        try require(!all.contains(last) && !all.contains(NativeAskedRequest.ruledOutLead), "\(kind) started before this keeps the requests it had")
    }

    static func handedOff(_ place: ReplyClaimEveryChatSelftest.Place) async throws {
        typealias Talk = CompanionAskedWorkTransport
        for fromBox in [true, false] {
            let harness = try CompanionAskedWorkFixture.harness { _, messages, _ in
                Talk.answered(messages) ? Talk.say("I've started on it.") : Talk.hand([Talk.call(NativeTaskTools.toolName, ["worker_type": .string("research"), "objective": .string(objective), NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)])])
            }
            defer { harness.store.conversationTurnLoop?.cancel() }
            harness.transport.answerRestrictions { _ in NativeRequestAuthorizer.refusalsReply([refused]) }
            harness.transport.answerRefusalChecks(NativeRequestAuthorizer.refusalCheckReply(.notRuledOut))
            let id = try ReplyClaimEveryChatSelftest.chat(harness, place)
            _ = try await CompanionAskedWorkFixture.send(harness, typed, conversationID: id, typed: fromBox)
            let saved = try CompanionAskedWorkFixture.references(harness)
            try require(saved.count == 1 && saved[0].request.refusals?.items == (fromBox ? [refused] : nil),
                        "research from \(place.rawValue) saves what a typed message ruled out: \(String(describing: saved.first?.request.refusals))")
        }
    }

    static func companion() async throws {
        let harness = try NativeCompanionHarness(rules: [.networkSends: .ask]) { _ in .text("Done.") }
        guard let context = await harness.environment.context("manual") else { throw NativeTaskFixture.Failure.assertion("The companion context is ready") }
        var binding = NativeTaskAdmissionBinding(id: "garden-binding", admissionBase: URL(string: "https://provider.test/v1")!, enrollmentDigest: String(repeating: "a", count: 64))
        func assignment(_ dot: NativeCompanionTaskPayload, context tokens: Int = contextTokens) async throws -> String {
            binding.contextTokens = tokens
            let id = try harness.store.create(workerType: "companion", payload: nativeTaskEncoded(NativeResearchTaskPayload(request: NativeResearchTaskRequest(dot: dot), nativeBinding: binding)),
                                              idempotencyKey: UUID().uuidString).id
            let run = NativeCompanionRun(task: try harness.store.get(id), dot: dot, context: context, environment: harness.environment, model: { _, _, _, _, _, _ in .text("Done.") })
            await run.readTyped()
            return run.assignmentText(NativeCompanionCheckpoint())
        }
        let list = NativeCarriedRefusals(items: [refused])
        let whole = try await assignment(NativeCompanionTaskPayload(assignment: objective, mode: "manual", said: typed, refusals: list, readsMessage: true))
        try require(whole.hasPrefix("Assignment:\n" + objective) && whole.contains(last) && whole.contains("- \"" + refused + "\""), "companion work has the whole message and what was ruled out: \(whole)")
        for filler in ["a", "\\", "\""] {
            let long = String(repeating: filler, count: 70_000) + typed
            let short = try await assignment(NativeCompanionTaskPayload(assignment: objective, mode: "manual", said: long, refusals: list, readsMessage: true))
            try require(!short.contains(last) && short.contains(refused) && short.utf8.count < 2_000, "a message that would crowd out the work is left out, and what was ruled out stays")
        }
        let roomy = try await assignment(NativeCompanionTaskPayload(assignment: objective, mode: "manual", said: String(repeating: "a", count: 70_000) + typed, refusals: list, readsMessage: true), context: 262_144)
        try require(roomy.contains(last) && roomy.contains(refused), "a model with more room gets the same message whole")
        let change = "Make it Sunday instead, and leave out the sign-up sheet."
        guard let changed = ChatStore.fittedChange("Plan the seed swap for Sunday", said: change, carried: NativeCompanionCarried(request: typed), refusals: list)?.request.dot else {
            throw NativeTaskFixture.Failure.assertion("The change fits")
        }
        let placed = ChatStore.fittedChange("Plan the seed swap for Sunday", said: change, carried: NativeCompanionCarried(request: typed),
                                            refusals: list, inReply: true)?.request.dot
        try require(changed.inReply == false && placed?.inReply == true && placed?.assignment == changed.assignment && placed?.said == changed.said,
                    "A change keeps where the first one was asked for, and nothing else about it moves")
        let after = try await assignment(changed)
        try require(after.contains(change) && after.contains(last) && after.contains(refused) && after.components(separatedBy: NativeAskedRequest.wordsLead).count == 2,
                    "changed work reads the message that changed it, with the first request carried as before: \(after)")
        let crowded = NativeCompanionCarried(request: String(repeating: "Earlier notes. ", count: 2_400))
        let tight = try await assignment(NativeCompanionTaskPayload(assignment: objective, mode: "manual", said: String(repeating: "a", count: 8_000) + typed, carried: crowded, refusals: list, readsMessage: true))
        try require(!tight.contains(last) && tight.contains(refused) && tight.contains("Earlier notes."), "a message that fits alone is left out when the rest of the request needs the room")
        let old = try await assignment(NativeCompanionTaskPayload(assignment: objective, mode: "manual", said: typed, refusals: list))
        try require(old == "Assignment:\n" + objective, "companion work started before this keeps its assignment: \(old)")
        let same = try await assignment(NativeCompanionTaskPayload(assignment: typed, mode: "manual", said: typed, readsMessage: true))
        try require(same == "Assignment:\n" + typed, "a message that is the assignment isn't said twice")
    }
}
