import Foundation
import GRDB

enum UncappedFixture {
    static let identity = NativeWorkerIdentity(assistantName: nil, ownerName: nil)
    static let brief = "Write a guide to the workshop bench."
    static let inputs: [String] = ["The bench runs along the north wall."]

    static func text(_ value: String) -> NativeTaskGenerationCompletion {
        ResourcePolicyFixture.text(value)
    }

    static func plan(_ count: Int, scope: String = "Cover this part") -> NativeTaskGenerationCompletion {
        let sections: [[String: String]] = (1...count).map { ["heading": "Part \($0)", "instructions": scope] }
        let data: Data = (try? JSONSerialization.data(withJSONObject: ["sections": sections])) ?? Data()
        return .text(String(decoding: data, as: UTF8.self))
    }

    static func plan(_ headings: [String]) -> NativeTaskGenerationCompletion {
        let sections: [[String: String]] = headings.map { ["heading": $0, "instructions": "Cover " + $0] }
        let data: Data = (try? JSONSerialization.data(withJSONObject: ["sections": sections])) ?? Data()
        return .text(String(decoding: data, as: UTF8.self))
    }

    static func isOutline(_ job: NativeTaskGenerationJob) -> Bool {
        job.phase == "outline" && !SelfTest.isSplit(job)
    }

    static func system(_ job: NativeTaskGenerationJob) -> String {
        job.messages.first?.content ?? ""
    }

    static func draft(_ job: NativeTaskGenerationJob) -> NativeTaskGenerationCompletion {
        text("Draft for \(job.phase).")
    }

    static func revised(_ job: NativeTaskGenerationJob) -> NativeTaskGenerationCompletion {
        text("Revised \(job.phase).")
    }

    static func ordinary(_ job: NativeTaskGenerationJob) -> NativeTaskGenerationCompletion {
        if job.phase.hasPrefix("draft") { return draft(job) }
        if job.phase.hasPrefix("revise") { return revised(job) }
        return ResourcePolicyFixture.document(job)
    }

    static func inOrder(_ report: String, _ parts: [String]) -> Bool {
        var from: String.Index = report.startIndex
        for part in parts {
            guard let found = report.range(of: part, range: from..<report.endIndex) else { return false }
            from = found.upperBound
        }
        return true
    }

    static func binding(context: Int?, output: Int? = nil, reasoning: Bool = false) -> NativeTaskAdmissionBinding {
        NativeTaskAdmissionBinding(id: "uncapped-binding", admissionBase: URL(string: "https://provider.test/v1")!,
                                   enrollmentDigest: String(repeating: "a", count: 64), outputTokens: output,
                                   reasoning: reasoning, contextTokens: context)
    }
}

@MainActor
extension SelfTest {
    static func runDocumentUncapped() async throws {
        try await uncappedLongSections()
        try await uncappedManySections(25)
        try await uncappedManySections(100)
        try await uncappedUnusableOnce()
        try await uncappedNeverUsable()
        try await uncappedMalformed()
        try await uncappedSplit()
        try await uncappedSplitBounded()
        try await uncappedSplitReplyUnusable()
        try await uncappedRevisionKept()
        try await uncappedPlanTooLong()
        try uncappedSweep()
        try uncappedEnvelopes()
        try await uncappedReplyLevelMix()
        try await uncappedRevisionEmpty()
        try await uncappedSplitFits()
        try await uncappedConflictAfterUpgrade()
        try await uncappedProgressLimit()
        try await uncappedOldCheckpoint()
        try await uncappedLargeResult()
        print("  document uncapped OK (long sections, many sections, asking again, splitting, kept drafts, plan room, request sweep, reply envelopes, reply problems share the tries, split room, requests from an earlier version, saved progress, old progress, large result)")
    }

    private static func uncappedHarness(_ repository: LocalChatRepository, _ counter: NativeTaskEngineCounter, context: Int? = nil,
                                        reply: @escaping @Sendable (NativeTaskGenerationJob) async throws -> NativeTaskGenerationCompletion) throws -> NativeTaskEngineHarness {
        try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter, identity: { _ in UncappedFixture.identity },
                                              profileContextTokens: context, complete: reply)
    }

    private static func uncappedCheckpoint(_ harness: NativeTaskEngineHarness, _ reference: NativeTaskReference) throws -> NativeDocumentCheckpoint {
        let record = try harness.engine.store.get(reference.remoteTaskID!)
        return try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: record.checkpoint)
    }

    private static func uncappedReport(_ repository: LocalChatRepository, _ reference: NativeTaskReference) throws -> String {
        let snapshot = try repository.taskProjection(id: reference.id)?.snapshot
        return snapshot?.result?.report ?? ""
    }

    private static func uncappedAsked(_ harness: NativeTaskEngineHarness, _ reference: NativeTaskReference) throws -> Bool {
        let events = try harness.engine.store.events(taskID: reference.remoteTaskID!)
        let answered: Bool = events.contains { $0.kind == "decision_received" }
        let paused: Bool = try uncappedCheckpoint(harness, reference).pauseCause != nil
        return answered || paused
    }

    private static func uncappedPaused(_ harness: NativeTaskEngineHarness, _ reference: NativeTaskReference) throws -> Bool {
        let checkpoint = try uncappedCheckpoint(harness, reference)
        return checkpoint.retry || checkpoint.pauseCause != nil
    }

    private static func uncappedLongSections() async throws {
        let require = NativeTaskFixture.require
        let sizes: [Int] = [3_001, 10_000, 50_000]
        let letters: [String] = ["a", "b", "c"]
        let bodies: [String] = zip(sizes, letters).map { String(repeating: $1, count: $0) }
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let harness = try uncappedHarness(repository, counter) { job in
            if job.phase == "outline" { return UncappedFixture.plan(["Short", "Medium", "Long"]) }
            let index: Int = Int(job.phase.split(separator: "-").last ?? "") ?? 0
            return UncappedFixture.text(bodies[min(index, bodies.count - 1)])
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Bench", brief: UncappedFixture.brief, inputs: UncappedFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "Long sections finish")
        let report = try uncappedReport(repository, reference)
        for body in bodies {
            try require(report.contains(body), "A section of \(body.count) characters is in the finished document")
        }
        let checkpoint = try uncappedCheckpoint(harness, reference)
        let saved: [Int] = checkpoint.revisions.map(\.count)
        try require(saved == sizes && checkpoint.unrevised.isEmpty, "Each long section is saved as written: \(saved)")
        try require(!(try uncappedPaused(harness, reference)), "Nothing paused")
        await harness.stop()
    }

    private static func uncappedManySections(_ count: Int) async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let harness = try uncappedHarness(repository, counter) { job in
            if job.phase == "outline" { return UncappedFixture.plan(count) }
            return UncappedFixture.ordinary(job)
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Many", brief: UncappedFixture.brief, inputs: UncappedFixture.inputs)
        try require(try await harness.wait(seconds: 240) { try harness.state(reference) == .completed }, "A \(count) section plan is written in full")
        let drafted: Int = await counter.count(prefix: "generate:draft")
        let revised: Int = await counter.count(prefix: "generate:revise")
        try require(drafted == count && revised == count, "Every section is drafted and revised once: \(drafted) \(revised)")
        let report = try uncappedReport(repository, reference)
        var expected: [String] = []
        for index in 0..<count {
            expected.append("## Part \(index + 1)\n\nRevised revise-\(index).")
        }
        try require(UncappedFixture.inOrder(report, expected), "Every section is present in order")
        await harness.stop()
    }

    private static func uncappedUnusableOnce() async throws {
        let require = NativeTaskFixture.require
        let cases: [(String, String, String)] = [
            ("draft-0", "\t \t", NativeDocumentWorker.emptyReason),
            ("revise-0", "{\"text\":\"Revised, but the text never closes", NativeDocumentWorker.sectionShapeReason),
            ("outline", "{\"sections\":[]}", NativeDocumentWorker.emptyReason),
            ("condense-0", "{\"text\":\"\"}", NativeDocumentWorker.emptyReason),
            ("condense-0", "I will summarize the supplied material next.", NativeDocumentWorker.notJSONReason),
        ]
        for (phase, bad, reason) in cases {
            let repository = try LocalChatRepository(inMemory: true)
            let counter = NativeTaskEngineCounter()
            let recorder = NativeTaskJobRecorder()
            let small: Int? = phase.hasPrefix("condense") ? 6_000 : nil
            let harness = try uncappedHarness(repository, counter, context: small) { job in
                await recorder.record(job)
                let seen: Int = await counter.count("generate:\(job.phase)")
                if job.phase == phase, seen == 1 { return .text(bad) }
                return UncappedFixture.ordinary(job)
            }
            try await harness.start()
            let inputs: [String] = small == nil ? UncappedFixture.inputs : Array(ResourcePolicyFixture.inputs.prefix(10))
            let reference = try await harness.submitDocument(title: "Once", brief: UncappedFixture.brief, inputs: inputs)
            try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "One unusable \(phase) reply still finishes")
            let tries: [NativeTaskGenerationJob] = await recorder.all().filter { $0.phase == phase }
            try require(tries.count == 2, "The \(phase) step was asked twice: \(tries.count)")
            let first: String = UncappedFixture.system(tries[0])
            let second: String = UncappedFixture.system(tries[1])
            try require(!first.contains(reason) && second.contains(reason), "The second \(phase) request says why the first was rejected")
            try require(!(try uncappedAsked(harness, reference)), "No card was shown for \(phase)")
            let report = try uncappedReport(repository, reference)
            try require(!report.contains(bad), "The unusable \(phase) reply is not kept")
            await harness.stop()
        }
    }

    private static func uncappedNeverUsable() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let release = NativeTaskEngineCounter()
        let harness = try uncappedHarness(repository, counter) { job in
            await recorder.record(job)
            if job.phase == "outline" { return UncappedFixture.plan(["Layout", "Tools"]) }
            let released: Int = await release.count("retry")
            if job.phase == "draft-1", released == 0 { return .text("\t \t") }
            return UncappedFixture.ordinary(job)
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Never", brief: UncappedFixture.brief, inputs: UncappedFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .needsDecision }, "A draft never usable stops at a card")
        let snapshot = try repository.taskProjection(id: reference.id)!.snapshot!
        let expected: String = NativeTaskWorkerFailures.retryPrompt(NativeDocumentWorker.sectionMissingMessage("Tools"))
        try require(snapshot.decision?.prompt == expected, "The card names the empty section: \(String(describing: snapshot.decision?.prompt))")
        let card = try NativeTaskProjection.display(reference: try repository.taskReference(id: reference.id)!, snapshot: snapshot).card
        try require(card.milestone == expected && card.canRetry && card.status == .needsInput, "The card shows the sentence with Retry")
        let checkpoint = try uncappedCheckpoint(harness, reference)
        try require(checkpoint.drafts == ["Draft for draft-0."] && checkpoint.pauseCause == "section_empty", "The earlier section is kept")
        let tries: [NativeTaskGenerationJob] = await recorder.all().filter { $0.phase == "draft-1" }
        try require(tries.count == 3, "The step was asked exactly three times: \(tries.count)")
        await release.bump("retry")
        await harness.tracker.retry(reference.id)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "Retry finishes the document")
        let after: [NativeTaskGenerationJob] = await recorder.all().filter { $0.phase == "draft-1" }
        try require(after.count == 4, "Retry asked once more and was answered: \(after.count)")
        let firstSystem: String = UncappedFixture.system(after[0])
        let retried: String = UncappedFixture.system(after[3])
        try require(retried != firstSystem && retried.contains(NativeDocumentWorker.emptyReason), "Retry sends a request that differs from the first")
        await harness.stop()
    }

    private static func uncappedMalformed() async throws {
        let require = NativeTaskFixture.require
        let kept: [(String, String)] = [
            ("Short.", "Short."),
            ("```markdown\nA fenced section body.\n```", "A fenced section body."),
            ("{\"body\":\"No text field here.\"}", "{\"body\":\"No text field here.\"}"),
            ("{\"text\":\"First line\nsecond line\"}", "First line\nsecond line"),
            (String(repeating: "Long raw words. ", count: 4_000), String(repeating: "Long raw words. ", count: 4_000).trimmingCharacters(in: .whitespaces)),
        ]
        for (reply, expected) in kept {
            let parsed = NativeDocumentWorker.parseSectionText(reply)
            try require(parsed == .accepted(expected), "A reply in another shape is kept as its section: \(reply.prefix(40))")
        }
        for (reply, expected) in kept {
            let repository = try LocalChatRepository(inMemory: true)
            let counter = NativeTaskEngineCounter()
            let recorder = NativeTaskJobRecorder()
            let harness = try uncappedHarness(repository, counter) { job in
                await recorder.record(job)
                if job.phase == "outline" { return UncappedFixture.plan(["Layout"]) }
                if job.phase == "draft-0" { return .text(reply) }
                if job.phase == "revise-0" { return .text(expected) }
                return UncappedFixture.ordinary(job)
            }
            try await harness.start()
            let reference = try await harness.submitDocument(title: "Shapes", brief: UncappedFixture.brief, inputs: UncappedFixture.inputs)
            try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "A draft in another shape finishes")
            let tries: [NativeTaskGenerationJob] = await recorder.all().filter { $0.phase == "draft-0" }
            try require(tries.count == 1, "The draft was asked once: \(tries.count)")
            try require(try uncappedReport(repository, reference).contains(expected), "The section is in the document as written")
            await harness.stop()
        }
    }

    private static func uncappedSplit() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let harness = try uncappedHarness(repository, counter) { job in
            await recorder.record(job)
            if SelfTest.isSplit(job) { return UncappedFixture.plan(["Bench height", "Bench depth"]) }
            if job.phase == "outline" { return UncappedFixture.plan(["Layout", "Bench", "Tools"]) }
            let seen: Int = await counter.count("generate:\(job.phase)")
            if job.phase == "draft-1", seen == 1 { return try await TaskReplyCauseWire.complete("length", job: job) }
            return UncappedFixture.ordinary(job)
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Split", brief: UncappedFixture.brief, inputs: UncappedFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "A cut-off draft is split and the document finishes")
        let all: [NativeTaskGenerationJob] = await recorder.all()
        let splits: [NativeTaskGenerationJob] = all.filter(SelfTest.isSplit)
        try require(splits.count == 1, "One split request was sent")
        let splitText: String = UncappedFixture.system(splits[0])
        try require(splitText.contains("Do not repeat what the other sections in the outline cover."), "The split request says not to repeat other sections")
        let checkpoint = try uncappedCheckpoint(harness, reference)
        let headings: [String] = checkpoint.outline.map(\.heading)
        try require(headings == ["Layout", "Bench height", "Bench depth", "Tools"], "The new sections replace the old one in place: \(headings)")
        let first: Int = await counter.count("generate:draft-0")
        let second: Int = await counter.count("generate:draft-1")
        let third: Int = await counter.count("generate:draft-2")
        let fourth: Int = await counter.count("generate:draft-3")
        try require(first == 1 && second == 2 && third == 1 && fourth == 1, "Each section is drafted once, plus the one cut off")
        let revise: NativeTaskGenerationJob? = all.first { $0.phase == "revise-0" }
        let carried: Bool = revise?.messages.last?.content.contains("Draft for draft-0.") == true
        try require(carried, "The section before the split keeps its draft")
        let report = try uncappedReport(repository, reference)
        let order: [String] = ["## Layout", "## Bench height", "## Bench depth", "## Tools"]
        try require(UncappedFixture.inOrder(report, order) && !report.contains("## Bench\n"), "The finished document has the sections in order")
        try require(!(try uncappedAsked(harness, reference)), "No card was shown")
        await harness.stop()
    }

    private static func uncappedSplitBounded() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let harness = try uncappedHarness(repository, counter) { job in
            await recorder.record(job)
            if SelfTest.isSplit(job) {
                let asked: Int = await counter.count("generate:outline")
                return UncappedFixture.plan(["Narrow \(asked)", "Narrower \(asked)"])
            }
            if job.phase == "outline" { return UncappedFixture.plan(["Layout", "Tools"]) }
            if job.phase.hasPrefix("draft") { return try await TaskReplyCauseWire.complete("length", job: job) }
            return UncappedFixture.ordinary(job)
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Forever", brief: UncappedFixture.brief, inputs: UncappedFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .needsDecision }, "Cut off after two splits stops at a card")
        try await Task.sleep(for: .milliseconds(600))
        let total: Int = await recorder.all().count
        let splits: Int = await recorder.all().filter(SelfTest.isSplit).count
        try require(total == 6 && splits == 2, "One plan, three drafts and two splits, then nothing more: \(total) \(splits)")
        let snapshot = try repository.taskProjection(id: reference.id)!.snapshot!
        let expected: String = NativeTaskWorkerFailures.retryPrompt(NativeTaskWorkerFailures.sectionTooLongMessage)
        try require(snapshot.decision?.prompt == expected, "The card says the section is too long for one reply")
        let checkpoint = try uncappedCheckpoint(harness, reference)
        try require(checkpoint.outline.count == 4 && checkpoint.drafts.isEmpty, "The plan with both splits is kept: \(checkpoint.outline.map(\.heading))")
        await harness.tracker.retry(reference.id)
        try require(try await harness.waitAsync(seconds: 30) { await recorder.all().count > total }, "Retry asks again")
        let next: NativeTaskGenerationJob = await recorder.all()[total]
        try require(SelfTest.isSplit(next), "Retry splits again instead of resending the draft")
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .needsDecision }, "Cut off forever stops at a card again")
        try await Task.sleep(for: .milliseconds(600))
        let again: Int = await recorder.all().count
        try require(again == 12, "Retry gives three more splits and three more drafts: \(again)")
        await harness.stop()
    }

    private static func uncappedSplitReplyUnusable() async throws {
        let require = NativeTaskFixture.require
        let replies: [(String, String, Bool)] = [
            ("{\"sections\":[{\"heading\":\"Only\",\"instructions\":\"Only one\"}]}", NativeDocumentWorker.oneSectionReason, false),
            ("Not a plan at all.", NativeDocumentWorker.notJSONReason, true),
        ]
        for (bad, reason, recovers) in replies {
            let repository = try LocalChatRepository(inMemory: true)
            let counter = NativeTaskEngineCounter()
            let recorder = NativeTaskJobRecorder()
            let harness = try uncappedHarness(repository, counter) { job in
                await recorder.record(job)
                if SelfTest.isSplit(job) {
                    let asked: Int = await counter.count("generate:outline")
                    if recovers, asked > 2 { return UncappedFixture.plan(["Left", "Right"]) }
                    return .text(bad)
                }
                if job.phase == "outline" { return UncappedFixture.plan(["Layout"]) }
                let seen: Int = await counter.count("generate:\(job.phase)")
                if job.phase == "draft-0", seen == 1 { return try await TaskReplyCauseWire.complete("length", job: job) }
                return UncappedFixture.ordinary(job)
            }
            try await harness.start()
            let reference = try await harness.submitDocument(title: "Split reply", brief: UncappedFixture.brief, inputs: UncappedFixture.inputs)
            let goal: NativeTaskState = recovers ? .completed : .needsDecision
            try require(try await harness.wait(seconds: 120) { try harness.state(reference) == goal }, "The split reply settles: \(bad.prefix(20))")
            let splits: [NativeTaskGenerationJob] = await recorder.all().filter(SelfTest.isSplit)
            try require(splits.count == 2, "The split was asked twice, the second counting toward the same limit: \(splits.count)")
            let second: String = UncappedFixture.system(splits[1])
            try require(second.contains(reason), "The second split request says why the first was rejected")
            if !recovers {
                let prompt: String? = try repository.taskProjection(id: reference.id)?.snapshot?.decision?.prompt
                let expected: String = NativeTaskWorkerFailures.retryPrompt(NativeTaskWorkerFailures.sectionUnusableAgainMessage)
                try require(prompt == expected, "A split reply never usable ends at the card")
            }
            await harness.stop()
        }
    }

    private static func uncappedRevisionKept() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let harness = try uncappedHarness(repository, counter) { job in
            await recorder.record(job)
            if job.phase == "outline" { return UncappedFixture.plan(["Layout", "Tools"]) }
            if job.phase == "revise-0" { return try await TaskReplyCauseWire.complete("length", job: job) }
            if job.phase == "revise-1" { return .text("{\"text\":\"A revision whose text never closes") }
            return UncappedFixture.ordinary(job)
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Kept", brief: UncappedFixture.brief, inputs: UncappedFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "Failed revisions keep the drafts and finish")
        let checkpoint = try uncappedCheckpoint(harness, reference)
        try require(checkpoint.unrevised == [0, 1], "Both sections are recorded as not revised: \(checkpoint.unrevised)")
        let report = try uncappedReport(repository, reference)
        try require(report.contains("Draft for draft-0.") && report.contains("Draft for draft-1."), "The drafts are kept as written")
        let cut: [NativeTaskGenerationJob] = await recorder.all().filter { $0.phase == "revise-0" }
        let plain: [NativeTaskGenerationJob] = await recorder.all().filter { $0.phase == "revise-1" }
        try require(cut.count == 3 && plain.count == 3, "Each revision was asked three times: \(cut.count) \(plain.count)")
        let cutLast: String = UncappedFixture.system(cut[2])
        let plainLast: String = UncappedFixture.system(plain[2])
        try require(cutLast.contains(NativeDocumentWorker.reviseCutOffReason) && plainLast.contains(NativeDocumentWorker.sectionShapeReason),
                    "Each revision was asked again with its reason")
        try require(!(try uncappedAsked(harness, reference)), "No card was shown for a revision")
        await harness.stop()
    }

    private static func uncappedExpectedRoom(_ payload: NativeResearchTaskPayload) -> Int {
        var empty = NativeDocumentCheckpoint()
        empty.phase = "draft"
        let prompt = NativeDocumentWorker.messages(payload: payload, checkpoint: empty, identity: UncappedFixture.identity)
        let policy = NativeResourcePolicy(payload.nativeBinding)
        let used: Int = policy.legacy ? NativeResourcePolicy.promptSize(prompt) : NativeResourcePolicy.encodedSize(prompt)
        let room: Int = policy.legacy ? policy.promptBytes : policy.wireBytes
        return max(1, (room - used) / NativeResourcePolicy.wireEncodingMultiple)
    }

    private static func uncappedPlanTooLong() async throws {
        let require = NativeTaskFixture.require
        let wide: String = String(repeating: "Cover the bench, the tools and the wall in full detail. ", count: 8)
        let modes: [String] = ["recovers", "never-fits", "never-usable"]
        for mode in modes {
            let repository = try LocalChatRepository(inMemory: true)
            let counter = NativeTaskEngineCounter()
            let recorder = NativeTaskJobRecorder()
            let harness = try uncappedHarness(repository, counter, context: 3_000) { job in
                await recorder.record(job)
                if UncappedFixture.isOutline(job) {
                    let asked: Int = await counter.count("generate:outline")
                    if mode == "never-usable" { return .text("No plan here.") }
                    if mode == "recovers", asked > 1 { return UncappedFixture.plan(["Layout", "Tools"]) }
                    return UncappedFixture.plan(30, scope: wide)
                }
                return UncappedFixture.ordinary(job)
            }
            try await harness.start()
            let reference = try await harness.submitDocument(title: "Room", brief: UncappedFixture.brief, inputs: UncappedFixture.inputs)
            let goal: NativeTaskState = mode == "recovers" ? .completed : .needsDecision
            try require(try await harness.wait(seconds: 120) { try harness.state(reference) == goal }, "The plan settles for \(mode)")
            let outlines: [NativeTaskGenerationJob] = await recorder.all().filter(UncappedFixture.isOutline)
            let expectedCount: Int = mode == "recovers" ? 2 : 3
            try require(outlines.count == expectedCount, "The plan was asked \(outlines.count) times for \(mode)")
            if mode != "never-usable" {
                let room: Int = uncappedExpectedRoom(reference.createRequest.payload)
                let sentence: String = NativeDocumentWorker.planFitReason(room)
                let second: String = UncappedFixture.system(outlines[1])
                try require(room > 1 && second.contains(sentence), "The plan is asked again with the room the policy gives: \(room)")
            }
            if mode != "recovers" {
                let message: String = mode == "never-fits" ? NativeTaskWorkerFailures.planTooLongMessage : NativeTaskWorkerFailures.planUnusableMessage
                let prompt: String? = try repository.taskProjection(id: reference.id)?.snapshot?.decision?.prompt
                try require(prompt == NativeTaskWorkerFailures.retryPrompt(message), "The plan ends at one card for \(mode): \(String(describing: prompt))")
                let cause: String? = try uncappedCheckpoint(harness, reference).pauseCause
                let expectedCause: String = mode == "never-fits" ? "plan_too_long" : "plan_unusable"
                try require(cause == expectedCause, "The cause is recorded: \(String(describing: cause))")
            }
            await harness.stop()
        }
    }

    private static func uncappedSweep() throws {
        let require = NativeTaskFixture.require
        let patterns: [String] = ["at most \\d", "under \\d", "no more than \\d", "up to \\d", "\\d+ sections", "\\d+ characters"]
        let bindings: [NativeTaskAdmissionBinding] = [
            UncappedFixture.binding(context: nil),
            UncappedFixture.binding(context: nil, output: 1_024),
            UncappedFixture.binding(context: 32_000, reasoning: true),
            UncappedFixture.binding(context: 32_000, output: 1_024),
            UncappedFixture.binding(context: 3_000),
            UncappedFixture.binding(context: 1_000_000, output: 4_096, reasoning: true),
        ]
        let request = try NativeResearchTaskRequest(objective: UncappedFixture.brief, deliverables: UncappedFixture.inputs, workerType: "document", title: "Sweep")
        let identity = UncappedFixture.identity
        let outline: [NativeDocumentSection] = [NativeDocumentSection(heading: "Layout", instructions: "Cover the layout"),
                                                 NativeDocumentSection(heading: "Tools", instructions: "Cover the tools")]
        var checked = 0
        func clean(_ messages: [NativeTaskGenerationMessage], allowed: String?) throws {
            var text: String = messages.map(\.content).joined(separator: "\n")
            if let allowed {
                try require(text.contains(allowed), "The request carries the number the policy gives: \(allowed)")
                text = text.replacingOccurrences(of: allowed, with: "")
            }
            for pattern in patterns {
                let found: [String] = ResourcePolicyFixture.found("(?i)" + pattern, in: text)
                try require(found.isEmpty, "No made-up size reaches the model: \(found)")
            }
            checked += 1
        }
        for binding in bindings {
            let payload = NativeResearchTaskPayload(request: request, nativeBinding: binding)
            let room: Int = uncappedExpectedRoom(payload)
            for reason in [nil, "not_json", "empty", "characters", "cut_off", "too_long", "reply_tools", "reply_unreadable"] as [String?] {
                var plan = NativeDocumentCheckpoint()
                plan.reaskReason = reason
                plan.shrinkStep = plan.stepKey
                plan.shrinks = reason == nil ? 0 : 1
                let allowed: String? = reason == "too_long" ? NativeDocumentWorker.planFitReason(room) : nil
                try clean(NativeDocumentWorker.messages(payload: payload, checkpoint: plan, identity: identity), allowed: allowed)
                guard reason != nil else { continue }
                var bare = plan
                bare.reaskReason = nil
                let plainSize: Int = NativeResourcePolicy.encodedSize(NativeDocumentWorker.messages(payload: payload, checkpoint: bare, identity: identity))
                let fullSize: Int = NativeResourcePolicy.encodedSize(NativeDocumentWorker.messages(payload: payload, checkpoint: plan, identity: identity))
                try require(fullSize > plainSize, "A second request is longer by its sentence")
                let tight = NativeDocumentWorker.fitted(payload: payload, checkpoint: plan, identity: identity) { NativeResourcePolicy.encodedSize($0) <= plainSize }
                let roomy = NativeDocumentWorker.fitted(payload: payload, checkpoint: plan, identity: identity) { NativeResourcePolicy.encodedSize($0) <= fullSize }
                let none = NativeDocumentWorker.fitted(payload: payload, checkpoint: plan, identity: identity) { _ in false }
                try require(NativeResourcePolicy.encodedSize(tight) == plainSize, "With room only for the first request, the sentence is left out")
                try require(NativeResourcePolicy.encodedSize(roomy) == fullSize && NativeResourcePolicy.encodedSize(none) == fullSize,
                            "The sentence stays when it fits, and when nothing fits")
            }
            for phase in ["draft", "revise"] {
                for bullets in [nil, 5] as [Int?] {
                    for reason in [nil, "not_json", "empty", "characters", "bullets", "cut_off", "reply_finish", "reply_too_large"] as [String?] {
                        var step = NativeDocumentCheckpoint()
                        step.phase = phase
                        step.outline = bullets == nil ? outline : [outline[0]]
                        step.bulletCount = bullets
                        if phase == "revise" { step.drafts = step.outline.map { "Draft of " + $0.heading } }
                        step.reaskReason = reason
                        step.shrinkStep = step.stepKey
                        try clean(NativeDocumentWorker.messages(payload: payload, checkpoint: step, identity: identity), allowed: nil)
                    }
                }
            }
            let others: Int = outline[1].heading.count + outline[1].instructions.count
            let splitRoom: Int = max(1, room - others)
            let splitReasons: [String?] = [nil, "cut_off", "not_json", "one_section", "split_cut_off", "too_long", "empty", "reply_tools",
                                           "reply_finish", "reply_unreadable", "reply_too_large"]
            for reason in splitReasons {
                var split = NativeDocumentCheckpoint()
                split.phase = "draft"
                split.outline = outline
                split.splitting = true
                split.reaskReason = reason
                split.shrinkStep = split.stepKey
                let messages = NativeDocumentWorker.messages(payload: payload, checkpoint: split, identity: identity)
                try require(messages.first?.content.contains(NativeDocumentWorker.splitRequest) == true, "A split request is built")
                let allowed: String? = reason == "too_long" ? NativeDocumentWorker.splitFitReason(splitRoom) : nil
                try clean(messages, allowed: allowed)
            }
            for shrinks in 0...NativeResourcePolicy.maximumShrinks {
                for reason in [nil, "not_json", "empty", "characters", "too_long"] as [String?] {
                    var notes = NativeDocumentCheckpoint()
                    notes.phase = "condense"
                    notes.shrinkStep = notes.stepKey
                    notes.shrinks = shrinks
                    notes.reaskReason = reason
                    let allowance: Int = NativeDocumentWorker.condenseAllowance(notes, binding: binding)
                    var expected: Int = NativeResourcePolicy(binding).replyCharacters
                    for _ in 0..<shrinks { expected = max(NativeResourcePolicy.shortestSectionCharacters, expected / 2) }
                    try require(allowance == expected, "The notes allowance comes from the reply room: \(allowance) \(expected)")
                    let sentence: String? = NativeDocumentWorker.reaskSentence(payload: payload, checkpoint: notes, identity: identity)
                    let messages = NativeDocumentWorker.condenseMessages(payload: payload, part: "Part of the material.", allowance: allowance,
                                                                         identity: identity, reason: sentence)
                    try clean(messages, allowed: "at most \(allowance) characters")
                }
            }
        }
        try require(checked >= 300, "Every kind of request was checked: \(checked)")
    }

    private static func uncappedProgressLimit() async throws {
        let require = NativeTaskFixture.require
        let size = 95_000
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let harness = try uncappedHarness(repository, counter) { job in
            if job.phase == "outline" { return UncappedFixture.plan(8) }
            if job.phase.hasPrefix("draft") {
                let index: Int = Int(job.phase.split(separator: "-").last ?? "") ?? 0
                let letter: String = String(UnicodeScalar(UInt8(97 + index)))
                return UncappedFixture.text(String(repeating: letter, count: size))
            }
            return UncappedFixture.ordinary(job)
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Huge", brief: UncappedFixture.brief, inputs: UncappedFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .failed }, "A document past the saved-progress limit stops")
        let snapshot = try repository.taskProjection(id: reference.id)!.snapshot!
        let shown = try NativeTaskProjection.display(reference: try repository.taskReference(id: reference.id)!, snapshot: snapshot)
        try require(shown.card.status == .failed && shown.card.milestone == NativeDocumentWorker.progressTooLargeMessage,
                    "The person reads the saved-progress sentence: \(shown.card.milestone)")
        try require(shown.1 == nil && shown.card.answer == nil, "No document is attached to the card")
        let checkpoint = try uncappedCheckpoint(harness, reference)
        let written: [Int] = checkpoint.drafts.map(\.count)
        try require(checkpoint.failureReason == "progress_too_large" && written == Array(repeating: size, count: 7),
                    "The progress saved before the limit keeps the written sections: \(written.count)")
        await harness.stop()
    }

    private static func uncappedOldCheckpoint() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let release = NativeTaskEngineCounter()
        let harness = try uncappedHarness(repository, counter) { job in
            if job.phase == "outline" { return UncappedFixture.plan(["Layout", "Tools"]) }
            let released: Int = await release.count("retry")
            if job.phase == "draft-1", released == 0 { return .text("\t \t") }
            return UncappedFixture.ordinary(job)
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Old", brief: UncappedFixture.brief, inputs: UncappedFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .needsDecision }, "The document reaches a card")
        let old = "{\"attempt\":\"oldattempt\",\"drafts\":[\"Draft for draft-0.\"],\"errors\":[],\"outline\":[{\"heading\":\"Layout\",\"instructions\":\"Cover Layout\"},{\"heading\":\"Tools\",\"instructions\":\"Cover Tools\"}],\"outline_attempts\":2,\"outline_limit\":1500,\"pause_cause\":\"response_cut_short\",\"phase\":\"draft\",\"retry\":true,\"revisions\":[],\"shrink_step\":\"draft:1:0\",\"shrinks\":2}"
        let decoded = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: Data(old.utf8))
        try require(decoded.outlineAttempts == 2 && decoded.outlineLimit == 1_500 && decoded.currentShrinks == 2 && decoded.reaskReason == nil,
                    "Progress saved before this change loads")
        let remote: String = reference.remoteTaskID!
        try await repository.database.write { db in
            try db.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ? WHERE id = ?", arguments: [old, remote])
        }
        await release.bump("retry")
        await harness.tracker.retry(reference.id)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "Retry continues old progress to the end")
        let report = try uncappedReport(repository, reference)
        try require(UncappedFixture.inOrder(report, ["## Layout", "## Tools"]), "The finished document has both sections")
        await harness.stop()
    }

    private static func uncappedLargeResult() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let harness = try uncappedHarness(repository, counter) { job in
            if job.phase == "outline" { return UncappedFixture.plan(4) }
            if job.phase.hasPrefix("draft") { return UncappedFixture.text(String(repeating: "w", count: 70_000)) }
            let index: Int = Int(job.phase.split(separator: "-").last ?? "") ?? 0
            return UncappedFixture.text(String(repeating: String(index), count: 70_000))
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Large", brief: UncappedFixture.brief, inputs: UncappedFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "A large finished document is saved")
        let report = try uncappedReport(repository, reference)
        let bytes: Int = report.utf8.count
        let scalars: Int = report.unicodeScalars.count
        try require(bytes > NativeTaskStore.maximumJSONBytes && scalars > 240_000, "The document is larger than the old limits: \(bytes)")
        let snapshot = try repository.taskProjection(id: reference.id)!.snapshot!
        let shown = try NativeTaskProjection.display(reference: try repository.taskReference(id: reference.id)!, snapshot: snapshot)
        try require(shown.card.status == .completed && shown.1?.report == report, "The card accepts the large document and attaches it")
        await harness.stop()
    }

    private static func uncappedEnvelopes() throws {
        let require = NativeTaskFixture.require
        let section: String = "{\"text\":\"A good section.\"}"
        let plan: String = "{\"sections\":[{\"heading\":\"Layout\",\"instructions\":\"Cover the layout\"}]}"
        let unreadable: [String] = [section + section, "{\"text\":\"A good section.\"} Hope that helps.", "{\"text\":\"Never closes", "{\"text\":12}",
                                    "{\"text\":\"A good section.\",\"extra\":true,\"more\":", "```\n" + section + section + "\n```"]
        for reply in unreadable {
            try require(NativeDocumentWorker.parseSectionText(reply) == .rejected("not_json"), "An object that can't be read is asked for again: \(reply)")
        }
        let asWritten: [String] = ["[" + section + ",", "[" + section + "]", "Here is the section: " + section + " Hope that helps.",
                                   "```json\n" + section + "\nHope that helps.```", "```json and more\n" + section + "\n```", "```{}\n" + section + "\n```",
                                   "```json\n" + section + "\n```", "```json\n" + section, "```json\n" + section + ",\n```", "Here it is.\n" + section,
                                   "```json\n" + section + section + "\n```"]
        for reply in asWritten {
            try require(NativeDocumentWorker.parseSectionText(reply) == .accepted(reply), "A reply that doesn't open as the object is kept as written: \(reply)")
        }
        let goodSections: [String] = ["\n  " + section + "\n", section, section + ",", "```\n" + section + "\n```", "```markdown\n" + section + ",\n```"]
        for reply in goodSections {
            try require(NativeDocumentWorker.parseSectionText(reply) == .accepted("A good section."), "A section object, alone or in a wrapper fence, is accepted: \(reply)")
        }
        let wrappedPlans: [String] = ["[" + plan + ",", "[" + plan + "]", "```json\n[" + plan + "]\n```"]
        let loosePlans: [String] = [plan + ",", "Here is the plan:\n" + plan + "\nThat covers it.", "```\n" + plan, "```\n" + plan + "\nDone.```"]
        let badPlans: [String] = wrappedPlans + loosePlans
        for reply in badPlans {
            try require(NativeDocumentWorker.parseOutline(reply) == .rejected("not_json"), "A wrapped plan is rejected: \(reply)")
        }
        let expected: [NativeDocumentSection] = [NativeDocumentSection(heading: "Layout", instructions: "Cover the layout")]
        let goodPlans: [String] = [plan, "```\n" + plan + "\n```"]
        for reply in goodPlans {
            try require(NativeDocumentWorker.parseOutline(reply) == .accepted(expected), "A whole plan object, fenced or not, is accepted: \(reply)")
        }
    }

    private static func uncappedReplyLevelMix() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let harness = try uncappedHarness(repository, counter) { job in
            await recorder.record(job)
            if job.phase == "outline" { return UncappedFixture.plan(["Layout", "Tools"]) }
            if job.phase == "draft-1" {
                let seen: Int = await counter.count("generate:draft-1")
                if seen < 3 { return .text("{\"text\":\"Never closes") }
                return try await TaskReplyCauseWire.complete("empty", job: job)
            }
            return UncappedFixture.ordinary(job)
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Mix", brief: UncappedFixture.brief, inputs: UncappedFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .needsDecision }, "Mixed reply problems end at a card")
        try await Task.sleep(for: .milliseconds(400))
        let tries: Int = await recorder.all().filter { $0.phase == "draft-1" }.count
        try require(tries == 3, "Exactly three requests for the step: \(tries)")
        let prompt: String? = try repository.taskProjection(id: reference.id)?.snapshot?.decision?.prompt
        let expected: String = NativeTaskWorkerFailures.retryPrompt(NativeDocumentWorker.sectionMissingMessage("Tools"))
        try require(prompt == expected, "The last reply was empty, so the card names the section: \(String(describing: prompt))")
        await harness.stop()
    }

    private static func uncappedRevisionEmpty() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let harness = try uncappedHarness(repository, counter) { job in
            await recorder.record(job)
            if job.phase == "outline" { return UncappedFixture.plan(["Layout"]) }
            if job.phase.hasPrefix("revise") { return try await TaskReplyCauseWire.complete("empty", job: job) }
            return UncappedFixture.ordinary(job)
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Empty", brief: UncappedFixture.brief, inputs: UncappedFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "Empty revisions keep the draft and finish")
        let tries: [NativeTaskGenerationJob] = await recorder.all().filter { $0.phase == "revise-0" }
        try require(tries.count == 3, "The revision was asked three times: \(tries.count)")
        let last: String = UncappedFixture.system(tries[2])
        try require(last.contains(NativeDocumentWorker.emptyReason), "The revision was asked again saying it was empty")
        let report = try uncappedReport(repository, reference)
        let checkpoint = try uncappedCheckpoint(harness, reference)
        try require(report.contains("Draft for draft-0.") && checkpoint.unrevised == [0], "The draft is kept and recorded as not revised")
        try require(!(try uncappedAsked(harness, reference)), "No card was shown")
        await harness.stop()
    }

    private static func uncappedSplitFits() async throws {
        let require = NativeTaskFixture.require
        let wide: String = String(repeating: "Cover the bench, the tools and the wall in full detail. ", count: 8)
        for recovers in [true, false] {
            let repository = try LocalChatRepository(inMemory: true)
            let counter = NativeTaskEngineCounter()
            let recorder = NativeTaskJobRecorder()
            let harness = try uncappedHarness(repository, counter, context: 3_000) { job in
                await recorder.record(job)
                if SelfTest.isSplit(job) {
                    let asked: Int = await counter.count("generate:outline")
                    if recovers, asked > 2 { return UncappedFixture.plan(["Bench height", "Bench depth"]) }
                    return UncappedFixture.plan(30, scope: wide)
                }
                if job.phase == "outline" { return UncappedFixture.plan(["Layout", "Bench", "Tools"]) }
                let seen: Int = await counter.count("generate:\(job.phase)")
                if job.phase == "draft-1", seen == 1 { return try await TaskReplyCauseWire.complete("length", job: job) }
                return UncappedFixture.ordinary(job)
            }
            try await harness.start()
            let reference = try await harness.submitDocument(title: "Fit", brief: UncappedFixture.brief, inputs: UncappedFixture.inputs)
            let goal: NativeTaskState = recovers ? .completed : .needsDecision
            try require(try await harness.wait(seconds: 120) { try harness.state(reference) == goal }, "The split settles, recovers \(recovers)")
            let splits: [NativeTaskGenerationJob] = await recorder.all().filter(SelfTest.isSplit)
            try require(splits.count == 2, "The split was asked twice: \(splits.count)")
            var expected = NativeDocumentCheckpoint()
            expected.phase = "draft"
            expected.drafts = ["Draft for draft-0."]
            expected.outline = [NativeDocumentSection(heading: "Layout", instructions: "Cover Layout"),
                                NativeDocumentSection(heading: "Bench", instructions: "Cover Bench"),
                                NativeDocumentSection(heading: "Tools", instructions: "Cover Tools")]
            let planRoom: Int = uncappedExpectedRoom(reference.createRequest.payload)
            let others: Int = "LayoutCover Layout".count + "ToolsCover Tools".count
            let sentence: String = NativeDocumentWorker.splitFitReason(max(1, planRoom - others))
            let second: String = UncappedFixture.system(splits[1])
            try require(second.contains(sentence), "The second split carries the room left for the new sections")
            let checkpoint = try uncappedCheckpoint(harness, reference)
            if recovers {
                let headings: [String] = checkpoint.outline.map(\.heading)
                try require(headings == ["Layout", "Bench height", "Bench depth", "Tools"], "The good split is used: \(headings)")
            } else {
                let prompt: String? = try repository.taskProjection(id: reference.id)?.snapshot?.decision?.prompt
                let card: String = NativeTaskWorkerFailures.retryPrompt(NativeTaskWorkerFailures.sectionTooLongMessage)
                try require(prompt == card && checkpoint.failureReason == nil, "Splits that never fit end at one card: \(String(describing: prompt))")
                try require(checkpoint.drafts == ["Draft for draft-0."] && checkpoint.outline.count == 3, "Earlier sections and the plan are kept")
            }
            await harness.stop()
        }
    }

    private static func uncappedConflictAfterUpgrade() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let release = NativeTaskEngineCounter()
        let harness = try uncappedHarness(repository, counter) { job in
            if job.phase == "outline" { return UncappedFixture.plan(["Layout", "Tools"]) }
            let released: Int = await release.count("retry")
            if job.phase == "draft-1", released == 0 { return .text("\t \t") }
            return UncappedFixture.ordinary(job)
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Upgrade", brief: UncappedFixture.brief, inputs: UncappedFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .needsDecision }, "The document reaches a card")
        let remote: String = reference.remoteTaskID!
        var saved: NativeDocumentCheckpoint = try uncappedCheckpoint(harness, reference)
        let attempt: String = saved.attempt
        saved.automaticRetryStep = saved.stepKey
        let stored: String = String(decoding: try saved.encoded(), as: UTF8.self)
        let key: String = "\(remote):draft-1:\(attempt)-0"
        let request: String = reference.id.uuidString
        try await repository.database.write { db in
            try db.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ? WHERE id = ?", arguments: [stored, remote])
            try db.execute(sql: """
                INSERT INTO native_task_generations(request_id, generation_key, messages_digest, reserved_until, state, response)
                VALUES (?, ?, 'sent-by-an-earlier-version', 0, 'completed', '{"text":"Old reply."}')
                """, arguments: [request, key])
        }
        await release.bump("retry")
        await harness.tracker.retry(reference.id)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed },
                    "A request saved by an earlier version with other words is asked again and the document finishes: \(String(describing: try harness.state(reference)))")
        let report = try uncappedReport(repository, reference)
        try require(UncappedFixture.inOrder(report, ["## Layout", "## Tools"]) && !report.contains("Old reply."), "The finished document has both sections")
        await harness.stop()
    }
}
