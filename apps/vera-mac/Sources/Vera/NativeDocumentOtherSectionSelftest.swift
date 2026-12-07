import Foundation

final class NativeDocumentOtherSectionLog: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [String: Int] = [:]
    private var seen: [(String, [NativeTaskGenerationMessage])] = []
    func next(_ phase: String, _ messages: [NativeTaskGenerationMessage]) -> Int {
        lock.withLock {
            seen.append((phase, messages))
            calls[phase, default: 0] += 1
            return calls[phase] ?? 1
        }
    }
    func count(_ phase: String) -> Int { lock.withLock { calls[phase] ?? 0 } }
    func requests(_ phase: String) -> [[NativeTaskGenerationMessage]] { lock.withLock { seen.filter { $0.0 == phase }.map(\.1) } }
}

enum NativeDocumentOtherSectionSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Section reply: " + message) }
    }

    static let months = ["January", "February", "March"]
    static let outline = ["About this calendar"] + months + ["Closing notes"]

    static func body(_ month: String) -> String {
        "In \(month) the garden asks for \(month.lowercased()) work: check the beds, sow what the \(month) list says and keep notes."
    }

    static var wholeYear: String {
        months.map { "## \($0)\n\n" + body($0) }.joined(separator: "\n\n")
    }

    static var yearWithoutFebruary: String {
        months.filter { $0 != "February" }.map { "## \($0)\n\n" + body($0) }.joined(separator: "\n\n")
    }

    static func others(_ heading: String) -> [String] { outline.filter { $0 != heading } }

    static func run() async throws {
        try parsing()
        try requestsNameTheirSection()
        try laterHeadingsMustFit()
        try await refusedAndAskedAgain()
        try await wholeCalendarKeepsFebruary()
        try await stillWrongIsNotReady(revising: false)
        try await revisionStillWrongKeepsDraft()
        try await stillWrongWhenRewritten()
    }

    static func parsing() throws {
        let accepted = NativeDocumentWorker.parseSectionText(wholeYear, heading: "February")
        try require(accepted.value?.hasPrefix(body("January")) == true,
                    "without the outline, a whole-calendar reply is filed as February with January's text first, as before")
        let kept = NativeDocumentWorker.parseSectionText(wholeYear, heading: "February", others: others("February"))
        try require(kept.value == body("February"), "a reply that writes the whole calendar keeps only February's own part: \(kept.value ?? kept.reason ?? "")")
        let refused = NativeDocumentWorker.parseSectionText(yearWithoutFebruary, heading: "February", others: others("February"))
        try require(refused.value == nil && refused.reason == "other_section", "a reply that writes other sections and not this one is refused")
        let twice = NativeDocumentWorker.parseSectionText("## January\n\nJanuary text.\n\n## February\n\nFirst February text.\n\n## February\n\nSecond February text.\n\n## March\n\nMarch text.",
                                                          heading: "February", others: others("February"))
        try require(twice.value == "First February text.", "when this section's heading appears twice, the first one's part is kept")
        let emptyPart = NativeDocumentWorker.parseSectionText("## January\n\nJanuary text.\n\n## February\n\n## March\n\nMarch text.", heading: "February",
                                                              others: others("February"))
        try require(emptyPart.reason == "other_section", "nothing under this section's own heading is still refused")
        let setextPart = NativeDocumentWorker.parseSectionText("## January\n\nCheck stored seeds.\n\nFebruary\n--------\nSow peppers indoors.\nKeep seedlings warm.\n\n## March\n\nPrepare the beds.",
                                                               heading: "February", others: others("February"))
        try require(setextPart.value == "Sow peppers indoors.\nKeep seedlings warm.", "an underlined heading keeps every line of this section's own part")
        let setextLine = NativeDocumentWorker.parseSectionText("## January\n\nCheck stored seeds.\n\nFebruary\n--------\nSow peppers indoors.\n\n## March\n\nPrepare the beds.",
                                                               heading: "February", others: others("February"))
        try require(setextLine.value == "Sow peppers indoors.", "an underlined heading keeps this section's one-line body")
        let dividerPart = NativeDocumentWorker.parseSectionText("## January\n\nCheck stored seeds.\n\n## February\n\n---\n\n## March\n\nPrepare the beds.",
                                                                heading: "February", others: others("February"))
        try require(dividerPart.reason == "other_section", "a thematic break alone under this section's own heading is still refused")
        let stillMixed = NativeDocumentWorker.parseSectionText("## January\n\nJanuary text.\n\n## February\n\nFebruary text.\n\n### January\n\nMore.\n\n### March\n\nMore.",
                                                               heading: "February", others: others("February"))
        try require(stillMixed.reason == "other_section", "a kept part that still holds other sections is refused")
        let template = NativeDocumentWorker.parseSectionText("## Introduction\n\nThis guide explains the document format.\n\n## Template\n\n```markdown\n## Usage\n\nDescribe how to use your package here.\n```\n\n## Usage\n\nCopy the template into your README.",
                                                             heading: "Template", others: ["Introduction", "Usage"])
        try require(template.value == "```markdown\n## Usage\n\nDescribe how to use your package here.\n```", "a kept fenced Markdown example preserves its fence and outline heading")
        let untouched = ["## February\n\n" + body("February"), body("February"), "**February**\n\n" + body("February"),
                         body("February") + "\n\n### January leftovers\n\nFinish what January left.", "{\"text\":\"## February\\n\\nShort.\"}"]
        for reply in untouched {
            try require(NativeDocumentWorker.parseSectionText(reply, heading: "February", others: others("February"))
                         == NativeDocumentWorker.parseSectionText(reply, heading: "February"), "a reply that is only this section reads exactly as before: \(reply.prefix(40))")
        }
        let openedWrong = NativeDocumentWorker.parseSectionText("## January\n\n" + body("January"), heading: "February", others: others("February"))
        try require(openedWrong.reason == "other_section", "another section's heading at the top is a wrong reply, not a restated heading")
        let underline = NativeDocumentWorker.parseSectionText("March\n-----\n\n" + body("March"), heading: "February", others: others("February"))
        try require(underline.reason == "other_section", "an underlined heading for another section is refused too")
        let numbered = NativeDocumentWorker.parseSectionText("## 1. January\n\n" + body("January"), heading: "February", others: others("February"))
        try require(numbered.reason == "other_section", "a numbered heading for another section is refused, not stripped")
        let numberedOutline = NativeDocumentWorker.parseSectionText("## January\n\n" + body("January"), heading: "2. February",
                                                                     others: ["1. January", "3. March"])
        try require(numberedOutline.reason == "other_section", "an outline numbered differently from the reply still matches")
        let deep = NativeDocumentWorker.parseSectionText(months.map { "### \($0)\n\n" + body($0) }.joined(separator: "\n\n"), heading: "February",
                                                         others: others("February"))
        try require(deep.reason == "other_section", "other sections written as deeper headings are refused too")
        let oneShared = NativeDocumentWorker.parseSectionText(body("February") + "\n\n### March\n\nWhat to get ready for March.", heading: "February",
                                                              others: others("February"))
        try require(oneShared.reason == nil, "a single deeper subsection that shares another section's name stays part of the text")
        let rewordedOther = NativeDocumentWorker.parseSectionText("## January: getting ready\n\n" + body("January"), heading: "February", others: others("February"))
        try require(rewordedOther.reason == "other_section", "a reworded heading for another section is refused, not stripped")
        let plans = ["30-day plan", "60-day plan", "90-day plan"]
        let allPlans = plans.map { "## \($0)\n\nWhat the \($0) covers in practice." }.joined(separator: "\n\n")
        let plansRefused = NativeDocumentWorker.parseSectionText(allPlans, heading: "30-day plan", others: Array(plans.dropFirst()))
        try require(plansRefused.value == "What the 30-day plan covers in practice.", "numbers that are part of a title keep sections apart")
        let year = NativeDocumentWorker.parseSectionText("## 2025 results\n\nLast year's yields were steady.", heading: "Historical context",
                                                         others: ["2026 results", "Next steps"])
        try require(year.reason == nil, "a heading for a different year isn't another section with the same name")
        let plantOutline = ["Introduction", "Plant selection", "Notes"]
        let plantReply = "## Choosing suitable plants\n\nPick plants for the light you have.\n\n## Site notes\n\nNote where the sun falls in the morning."
        let plantParsed = NativeDocumentWorker.parseSectionText(plantReply, heading: "Plant selection", others: ["Introduction", "Notes"])
        try require(plantParsed.reason == nil, "a heading that only shares a word with a short section name is kept: \(plantParsed.reason ?? "")")
        let plantOpening = NativeDocumentWorker.parseSectionText("## Introduction to choosing plants\n\nPick plants for the light you have.",
                                                                 heading: plantOutline[1], others: ["Introduction", "Notes"])
        try require(plantOpening.reason == nil, "an opening heading that starts with a short section's word is still a restatement")
        let winter = NativeDocumentWorker.parseSectionText("## Winter watering\n\nWater less while the plants rest.", heading: "Watering",
                                                           others: ["Winter watering", "Pests"])
        try require(winter.reason == "other_section", "naming another section exactly wins over containing this section's name")
        let release = NativeDocumentWorker.parseSectionText("## 2.0 release\n\nThe second release added sync.", heading: "1.0 release",
                                                            others: ["2.0 release", "Roadmap"])
        try require(release.reason == "other_section", "version numbers in a title keep sections apart")
        let steps = NativeDocumentWorker.parseSectionText("## Step 1\n\nPrepare the beds.\n\n## Step 2\n\nSow the seeds.\n\n## Step 3\n\nWater the soil.",
                                                          heading: "Step 2", others: ["Step 1", "Step 3"])
        try require(steps.value == "Sow the seeds.", "headings made only of numbering keep sections apart")
        let ownStep = NativeDocumentWorker.parseSectionText("## Step 2\n\nSow the seeds.", heading: "Step 2", others: ["Step 1", "Step 3"])
        try require(ownStep.value == "Sow the seeds.", "this section's own numbered heading is still taken off")
        let listed = NativeDocumentWorker.parseSectionText("1. ## January\n\n   " + body("January") + "\n\n2. ## March\n\n   " + body("March"),
                                                           heading: "February", others: others("February"))
        try require(listed.reason == "other_section", "other sections written as headings inside a list are refused too")
        let quoted = NativeDocumentWorker.parseSectionText("> ## January\n>\n> " + body("January"), heading: "February", others: others("February"))
        try require(quoted.reason == "other_section", "another section's heading inside a quote is refused too")
        try require(NativeDocumentWorker.otherSectionReason.filter { $0 == "." }.count == 1, "the re-ask adds one sentence")
        let own = NativeDocumentWorker.parseSectionText("## February\n\n" + body("February"), heading: "February", others: others("February"))
        try require(own.value == body("February"), "this section's own heading is still taken off")
        let reworded = NativeDocumentWorker.parseSectionText("## 2. February: getting ready\n\n" + body("February"), heading: "February", others: others("February"))
        try require(reworded.value == body("February"), "a reworded heading for this section is still taken off")
        let deeper = NativeDocumentWorker.parseSectionText(body("February") + "\n\n### January leftovers\n\nFinish what January left.", heading: "February",
                                                           others: others("February"))
        try require(deeper.value?.contains("### January leftovers") == true, "a deeper heading that mentions another month stays as part of the text")
        let mention = NativeDocumentWorker.parseSectionText(body("February") + " Unlike January, the days get longer.", heading: "February",
                                                            others: others("February"))
        try require(mention.reason == nil, "naming another month in the text is fine")
        try require(NativeDocumentWorker.reaskSentence(payload: payload(), checkpoint: asked("other_section"), identity: .init(assistantName: nil, ownerName: nil))
                    == NativeDocumentWorker.otherSectionReason, "the re-ask says the last reply wrote other sections")
    }

    static func requestsNameTheirSection() throws {
        let identity = NativeWorkerIdentity(assistantName: nil, ownerName: nil)
        for index in [0, outline.count / 2, outline.count - 1] {
            for stage in ["draft", "revision", "rewrite", "reask", "split"] {
                var checkpoint = NativeDocumentCheckpoint()
                checkpoint.outline = outline.map { NativeDocumentSection(heading: $0, instructions: "Cover " + $0) }
                checkpoint.drafts = outline.map(body)
                if stage == "revision" || stage == "rewrite" {
                    checkpoint.phase = NativeDocumentPhase.revise.rawValue
                    checkpoint.revisions = stage == "rewrite" ? outline.map(body) : Array(outline.prefix(index).map(body))
                    if stage == "rewrite" { checkpoint.rewrite = [index] }
                } else {
                    checkpoint.phase = NativeDocumentPhase.draft.rawValue
                    checkpoint.drafts = Array(outline.prefix(index).map(body))
                }
                if stage == "reask" {
                    checkpoint.reaskReason = "other_section"
                    checkpoint.shrinkStep = checkpoint.stepKey
                }
                if stage == "split" { checkpoint.splitting = true }
                try require(checkpoint.sectionIndex == index, "the \(stage) request is for section \(index + 1)")
                let messages = NativeDocumentWorker.messages(payload: try payload(), checkpoint: checkpoint, identity: identity)
                let system = messages.first { $0.role == "system" }?.content ?? ""
                let user = messages.last?.content ?? ""
                let context = (try? JSONSerialization.jsonObject(with: Data(user.utf8))) as? [String: Any] ?? [:]
                try require(system.contains(NativeDocumentWorker.sectionNamed(outline[index])) == (stage != "split"),
                            "the \(stage) request for \(outline[index]) names it as the section to write unless splitting")
                try require(context["heading"] as? String == outline[index] && context["section"] as? Int == index + 1,
                            "the \(stage) request for \(outline[index]) carries its heading and its place counted from 1")
                if stage == "reask" {
                    try require(system.contains(NativeDocumentWorker.otherSectionReason), "the re-ask includes the refusal reason")
                }
            }
        }
        for phase in [NativeDocumentPhase.outline, .condense] {
            var checkpoint = NativeDocumentCheckpoint()
            checkpoint.phase = phase.rawValue
            if phase == .condense { checkpoint.condenseQueue = ["Garden notes."] }
            let messages = NativeDocumentWorker.messages(payload: try payload(), checkpoint: checkpoint, identity: identity)
            let system = messages.first { $0.role == "system" }?.content ?? ""
            let user = messages.last?.content ?? ""
            let context = (try? JSONSerialization.jsonObject(with: Data(user.utf8))) as? [String: Any] ?? [:]
            try require(context["heading"] == nil && !system.contains("The section to write is the one headed"),
                        "the \(phase.rawValue) request carries neither a section heading nor the sentence naming it")
        }
    }

    static func laterHeadingsMustFit() throws {
        let payload = try payload()
        let identity = NativeWorkerIdentity(assistantName: nil, ownerName: nil)
        for splitting in [false, true] {
            var checkpoint = NativeDocumentCheckpoint()
            checkpoint.phase = NativeDocumentPhase.draft.rawValue
            let headings = (splitting ? ["Earlier"] : []) + ["Short", String(repeating: "Long heading ", count: 100)]
            checkpoint.outline = headings.map { NativeDocumentSection(heading: $0, instructions: "Cover this part.") }
            if splitting { checkpoint.drafts = ["Earlier work."] }
            var later = checkpoint
            later.drafts.append("")
            let minimum = NativeDocumentWorker.messages(payload: payload, checkpoint: later, identity: identity, skipCovered: later.drafts.count)
            let size = NativeResourcePolicy.encodedSize(minimum)
            let fits: ([NativeTaskGenerationMessage]) -> Bool = { NativeResourcePolicy.encodedSize($0) < size }
            try require(fits(NativeDocumentWorker.fitted(payload: payload, checkpoint: checkpoint, identity: identity, fits: fits)),
                        "the first section fits just below the later section's minimum request size")
            try require(!fits(NativeDocumentWorker.fitted(payload: payload, checkpoint: later, identity: identity, fits: fits)),
                        "the later section cannot fit even with every covered entry dropped")
            try require(!NativeDocumentWorker.sendable(payload: payload, checkpoint: checkpoint, identity: identity, fits: fits),
                        "an outline or split is not sendable when a later heading cannot fit")
            try require(NativeDocumentWorker.sendable(payload: payload, checkpoint: checkpoint, identity: identity) {
                NativeResourcePolicy.encodedSize($0) <= size
            }, "an outline or split is sendable when every section's minimum request fits")
        }
    }

    static func payload() throws -> NativeResearchTaskPayload {
        NativeResearchTaskPayload(request: try NativeResearchTaskRequest(objective: "A garden calendar", deliverables: [], workerType: "document", title: "Calendar"))
    }

    static func asked(_ reason: String) throws -> NativeDocumentCheckpoint {
        var checkpoint = NativeDocumentCheckpoint()
        checkpoint.outline = outline.map { NativeDocumentSection(heading: $0, instructions: "Cover " + $0) }
        checkpoint.phase = NativeDocumentPhase.draft.rawValue
        checkpoint.drafts = [body("About this calendar")]
        checkpoint.reaskReason = reason
        checkpoint.shrinkStep = checkpoint.stepKey
        return checkpoint
    }

    static func outlineReply() -> String {
        let sections = outline.map { "{\"heading\":\"\($0)\",\"instructions\":\"Cover \($0)\"}" }.joined(separator: ",")
        return "{\"sections\":[\(sections)]}"
    }

    static func reply(_ phase: String, attempt: Int, wrongForever: Bool, revising: Bool = false, keepsFebruary: Bool = false) -> String {
        if phase.hasPrefix("outline") { return outlineReply() }
        let parts = phase.split(separator: "-")
        guard parts.count == 2, let index = Int(parts[1]), outline.indices.contains(index) else { return "{}" }
        let heading = outline[index]
        let wrongPhase = revising ? phase.hasPrefix("revise") : phase.hasPrefix("draft")
        if heading == "February", wrongPhase, attempt == 1 || wrongForever { return keepsFebruary ? wholeYear : yearWithoutFebruary }
        return body(heading)
    }

    @MainActor
    static func document(wrongForever: Bool, revising: Bool = false, keepsFebruary: Bool = false) async throws -> (NativeTaskEngineHarness, NativeTaskReference, NativeDocumentOtherSectionLog) {
        let repository = try LocalChatRepository(inMemory: true)
        let log = NativeDocumentOtherSectionLog()
        let harness = try NativeTaskEngineHarness.make(repository: repository, counter: NativeTaskEngineCounter()) { job in
            let attempt = log.next(job.phase, job.messages)
            return reply(job.phase, attempt: attempt, wrongForever: wrongForever, revising: revising, keepsFebruary: keepsFebruary)
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Garden calendar", brief: "A month by month garden calendar", inputs: [])
        return (harness, reference, log)
    }

    @MainActor
    static func refusedAndAskedAgain() async throws {
        let (harness, reference, log) = try await document(wrongForever: false)
        let done = try await harness.wait(seconds: 60) { try harness.state(reference) == .completed }
        await harness.stop()
        try require(done, "the document finishes after February is asked again")
        try require(log.count("draft-2") == 2, "February was asked twice: \(log.count("draft-2"))")
        let again = log.requests("draft-2").last?.first { $0.role == "system" }?.content ?? ""
        try require(again.contains(NativeDocumentWorker.otherSectionReason), "the second request says why the first reply was refused")
        let march = log.requests("draft-3").first?.last?.content ?? ""
        try require(!march.contains(body("January") + " ") && !march.contains("March work"),
                    "what March is told was covered never comes from the refused reply")
        let snapshot = try harness.repository.taskProjection(id: reference.id)?.snapshot
        let report = snapshot?.result?.report ?? ""
        for month in months {
            guard let range = report.range(of: "## \(month)\n\n") else { throw NativeTaskFixture.Failure.assertion("Section reply: \(month) has a heading") }
            let after = report[range.upperBound...]
            let next = after.range(of: "\n## ").map { after[..<$0.lowerBound] } ?? after
            try require(String(next).trimmingCharacters(in: .whitespacesAndNewlines) == body(month), "\(month)'s own text is under \(month)")
        }
    }

    @MainActor
    static func wholeCalendarKeepsFebruary() async throws {
        let (harness, reference, log) = try await document(wrongForever: true, keepsFebruary: true)
        let done = try await harness.wait(seconds: 60) { try harness.state(reference) == .completed }
        await harness.stop()
        try require(done, "a document whose February replies always write the whole calendar still finishes")
        try require(log.count("draft-2") == 1, "February's own part is kept without asking again: \(log.count("draft-2"))")
        let march = log.requests("draft-3").first?.last?.content ?? ""
        try require(!march.isEmpty && !march.contains(body("March")),
                    "what March is told was covered comes only from February's own part")
        let report = try harness.repository.taskProjection(id: reference.id)?.snapshot?.result?.report ?? ""
        for month in months {
            guard let range = report.range(of: "## \(month)\n\n") else { throw NativeTaskFixture.Failure.assertion("Section reply: \(month) has a heading") }
            let after = report[range.upperBound...]
            let next = after.range(of: "\n## ").map { after[..<$0.lowerBound] } ?? after
            try require(String(next).trimmingCharacters(in: .whitespacesAndNewlines) == body(month), "\(month)'s own text is under \(month), once")
        }
    }

    @MainActor
    static func stillWrongWhenRewritten() async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let sections = ["Watering", "Seasons", "Pests"]
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: NativeTaskEngineCounter(),
                                                            identity: { _ in NativeWorkerIdentity(assistantName: nil, ownerName: nil) }) { job in
            if job.phase == "outline" { return SectionTextFixture.plan(sections) }
            if job.phase == "draft-1" { return .text(" ") }
            if job.phase == "revise-1" { return .text("## Watering\n\nWater when the top inch is dry.\n\n## Pests\n\nCheck under the leaves.") }
            return .text("Water when the top inch is dry.")
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Handbook", brief: SectionTextFixture.brief, inputs: SectionTextFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .needsDecision }, "the document pauses on its empty draft")
        guard let engineID = try repository.taskReference(id: reference.id)?.remoteTaskID else {
            throw NativeTaskFixture.Failure.assertion("Section reply: the paused document has a saved id")
        }
        var saved = NativeDocumentCheckpoint()
        saved.phase = NativeDocumentPhase.assemble.rawValue
        saved.outline = sections.map { NativeDocumentSection(heading: $0, instructions: "Cover " + $0) }
        saved.drafts = ["", "", ""]
        saved.revisions = ["Water when the top inch is dry.", "### Spring\n\n### Winter", "Check under the leaves."]
        saved.retry = true
        let encoded = String(decoding: try saved.encoded(), as: UTF8.self)
        try await repository.database.write { db in
            try db.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ? WHERE id = ?", arguments: [encoded, engineID])
        }
        await harness.tracker.retry(reference.id)
        try require(try await harness.wait(seconds: 120) {
            try harness.state(reference) == .needsDecision
                && repository.taskProjection(id: reference.id)?.snapshot?.decision?.prompt
                    == NativeTaskWorkerFailures.retryPrompt(NativeDocumentWorker.sectionsMissingMessage(["Seasons"]))
        }, "saved work with an empty section stops at the card naming it")
        await harness.tracker.retry(reference.id)
        let named = try await harness.wait(seconds: 120) {
            try harness.state(reference) == .needsDecision
                && repository.taskProjection(id: reference.id)?.snapshot?.decision?.prompt.contains(NativeDocumentWorker.sectionWrongMessage("Seasons")) == true
        }
        let prompt = try repository.taskProjection(id: reference.id)?.snapshot?.decision?.prompt ?? ""
        await harness.stop()
        try require(named, "a rewrite that keeps writing other sections names the section it couldn't write: \(prompt)")
    }

    @MainActor
    static func revisionStillWrongKeepsDraft() async throws {
        let (harness, reference, log) = try await document(wrongForever: true, revising: true)
        let done = try await harness.wait(seconds: 60) { try harness.state(reference) == .completed }
        let report = try harness.repository.taskProjection(id: reference.id)?.snapshot?.result?.report ?? ""
        await harness.stop()
        try require(done, "a revision that keeps coming back with other sections keeps the accepted draft and the document finishes")
        try require(log.count("revise-2") >= 2, "the revision was asked again before the draft was kept: \(log.count("revise-2"))")
        try require(report.contains("## February\n\n" + body("February") + "\n\n## March"), "February's accepted draft is kept as written: \(report)")
        try require(!report.contains("## January\n\n" + body("January") + "\n\n## January"), "nothing from the refused revisions is saved")
    }

    @MainActor
    static func stillWrongIsNotReady(revising: Bool) async throws {
        let (harness, reference, _) = try await document(wrongForever: true, revising: revising)
        let paused = try await harness.wait(seconds: 60) { try harness.state(reference) == .needsDecision }
        let snapshot = try harness.repository.taskProjection(id: reference.id)?.snapshot
        await harness.stop()
        let stage = revising ? "revising" : "drafting"
        try require(paused && snapshot?.state != .completed, "a section that keeps coming back wrong while \(stage) stops the document instead of calling it ready")
        try require(snapshot?.decision?.prompt.contains(NativeDocumentWorker.sectionWrongMessage("February")) == true
                    && snapshot?.decision?.prompt.contains("“February”") == true,
                    "it names the section that couldn't be written while \(stage): \(snapshot?.decision?.prompt ?? "")")
    }
}
