import Foundation

@MainActor
extension SelfTest {
    static func runDocumentEmptySection() async throws {
        try emptySectionBodies()
        try emptySectionRestatedHeading()
        try emptySectionAccount()
        try await emptySectionFilledOnRetry()
        try await emptySectionStaysEmpty()
        try await emptySectionHeadingOnly()
        try await emptySectionCoveredSent()
        try await emptySectionFinalGate()
        try await emptySectionRewriteFinishes()
        try emptySectionRewritePrompt()
        try emptySectionFitted()
        try emptySectionSplitFits()
        try emptySectionCardFits()
        print("  document empty section OK (headings with nothing under them refused, a section that opens by restating its heading in other words keeps its text, a short account of each written section, an empty section asked again and filled, one that stays empty names its section and keeps the rest, earlier sections sent with each section, the finished document checked before it's ready, a saved empty section rewritten through the broker and finished, a rewrite asks for that section only, accounts dropped oldest first when the prompt doesn't fit, a split judged by the prompt that would be sent, a card naming sections always fits)")
    }

    private static func emptySectionBodies() throws {
        let require = NativeTaskFixture.require
        let refused: [(String, String)] = [
            ("only the section's heading in other words", "### Seasonal Care Shifts: Through the Year"),
            ("only sub-headings", "### Spring\n\n### Summer\n\n### Autumn"),
            ("a rule and nothing else", "---"),
            ("the next section's heading at the end", "Water when the top inch is dry.\n\n## Seasonal Care Shifts"),
            ("a sub-heading with nothing under it at the end", "Water when the top inch is dry.\n\n### Winter"),
            ("only a hidden comment", "<!-- seasonal notes go here -->"),
            ("an empty quote", ">"),
            ("a quoted heading with nothing under it", "> ### Winter"),
            ("a quote whose heading is empty before its text ends", "Water less.\n\n> Note\n>\n> ### Winter"),
            ("an empty list item", "-"),
            ("a list item that is only a heading", "- ### Winter"),
            ("an empty code fence", "```sh\n```"),
        ]
        for (name, body) in refused {
            try require(NativeDocumentWorker.parseSectionText(body, heading: "Seasonal Care Shifts") == .rejected("empty_heading"),
                        "A section body with \(name) is refused")
        }
        let kept: [(String, String)] = [
            ("a paragraph", "Water less in winter."),
            ("sub-headings with text under each", "### Spring\n\nRepot now.\n\n### Winter\n\nWater less."),
            ("a list", "- Pothos\n- Snake plant"),
            ("a table", "| Plant | Light |\n| --- | --- |\n| Pothos | Low |"),
            ("a code block", "```sh\nwater --weekly\n```"),
            ("text then a rule", "Water less in winter.\n\n---"),
            ("a sub-heading ending in a hash", "### C#\n\nLanguage-specific details."),
            ("a quote", "> Water less in winter."),
            ("a quoted heading with text under it", "> ### Winter\n>\n> Water less."),
            ("a list item with a heading and text", "- ### Winter\n\n  Water less."),
            ("an image without alt text", "![](https://example.com/diagram.png)"),
            ("a sub-heading with only an image", "### Diagram\n\n![](https://example.com/diagram.png)"),
            ("text then a setext heading with text", "Water less.\n\nWinter\n------\n\nKeep it cool."),
        ]
        for (name, body) in kept {
            try require(NativeDocumentWorker.parseSectionText(body, heading: "Seasonal Care Shifts") == .accepted(body), "A section body with \(name) is kept")
        }
        try require(NativeDocumentWorker.parseSectionText("### Spring\n\n### Summer") == .accepted("### Spring\n\n### Summer"),
                    "Without a section heading the reader keeps the text as before")
        try require(DocumentBody.emptyHeadings("# Handbook\n\n## Watering\n\nWater weekly.\n\n## Seasons\n\n## Pests\n\nCheck leaves.") == ["Seasons"],
                    "The whole document check names the heading with nothing under it")
        try require(DocumentBody.emptyHeadings("# Handbook\n\n## Watering\n\nWater weekly.").isEmpty, "A complete document has no empty heading")
    }

    private static func emptySectionRestatedHeading() throws {
        let require = NativeTaskFixture.require
        let restated: [(String, String, String)] = [
            ("3. Tools and the shed", "## Tools and the Shed", "Hang every tool back on its hook."),
            ("Stage 3 - Fermenting the Seed Pulp", "## Stage 3: Fermenting the Seed Pulp", "Scoop the pulp into a jar and leave it three days."),
            ("Introduction & How to Use This Calendar", "## Introduction and How to Use This Calendar", "Find your last frost date first."),
            ("Thursday - Packing for the Sister's Move (Afternoon)", "## Thursday: Packing for the Sister's Move", "Bring the tape and the marker."),
            ("Watering", "# Watering Your Plants", "Water when the top inch is dry."),
            ("Watering", "Watering your plants\n--------------------", "Water when the top inch is dry."),
        ]
        let wrong = restated.compactMap { heading, opening, text -> String? in
            let parsed = NativeDocumentWorker.parseSectionText("\(opening)\n\n\(text)", heading: heading)
            return parsed == .accepted(text) ? nil : "\(heading) gave \(parsed)"
        }
        try require(wrong.isEmpty, "A section that opens by restating its heading in other words keeps its text: \(wrong)")
        let nested = NativeDocumentWorker.parseSectionText("## Tools and the Shed\n\n### Hooks\n\nHang every tool back.", heading: "3. Tools and the shed")
        try require(nested == .accepted("### Hooks\n\nHang every tool back."), "A restated heading is dropped and the sub-headings under it stay: \(nested)")
        for underline in ["---", "==="] {
            let tight = NativeDocumentWorker.parseSectionText("Watering your plants\n\(underline)\nWater weekly.\nCheck the soil first.", heading: "Watering")
            try require(tight == .accepted("Water weekly.\nCheck the soil first."), "An underlined restated heading keeps the line right under it: \(tight)")
        }
        let hashtag = NativeDocumentWorker.parseSectionText("#garden tips\n---\nWater weekly.", heading: "Watering")
        try require(hashtag == .accepted("Water weekly."), "An underlined heading that starts with a hash is taken whole: \(hashtag)")
        let tightDefinition = NativeDocumentWorker.parseSectionText("[guide]: https://example.com/guide\nWatering advice\n---\nRead [guide].", heading: "Watering")
        try require(tightDefinition == .accepted("[guide]: https://example.com/guide\nRead [guide]."), "A link definition right above an underlined heading is kept: \(tightDefinition)")
        let boldFirst = NativeDocumentWorker.parseSectionText("**Watering**\nYour plants\n---\nWater weekly.", heading: "Watering")
        try require(boldFirst == .accepted("Water weekly."), "An underlined heading whose first line restates the heading in bold is taken whole: \(boldFirst)")
        let twice = NativeDocumentWorker.parseSectionText("## Watering\n\n## Winter\n\nWater less.", heading: "Watering")
        try require(twice == .rejected("empty_heading"), "Only one opening heading is taken as the restated one: \(twice)")
        let referenced = NativeDocumentWorker.parseSectionText("[guide]: https://example.com/guide\n\n## Watering advice\n\nRead [guide].", heading: "Watering")
        try require(referenced.value?.contains("[guide]: https://example.com/guide") == true, "A link definition before the heading is kept: \(referenced)")
        let bare = NativeDocumentWorker.parseSectionText("## Tools and the Shed", heading: "3. Tools and the shed")
        try require(bare != .accepted("## Tools and the Shed") && bare != .accepted(""), "A restated heading with nothing after it is still an empty section: \(bare)")
        let deeper = NativeDocumentWorker.parseSectionText("### Tools and the Shed\n\nHang every tool back.", heading: "3. Tools and the shed")
        try require(deeper == .accepted("### Tools and the Shed\n\nHang every tool back."), "A deeper sub-heading first is part of the section's text: \(deeper)")
    }

    private static func emptySectionAccount() throws {
        let require = NativeTaskFixture.require
        let body = "Most houseplants die from too much water. Check the soil first.\n\n### Signs\n\n- Yellow leaves mean too much. Let it dry.\n- Crisp edges mean too little.\n\n| Plant | Every |\n| --- | --- |\n| Pothos | Week |\n\n```\nnot summarized\n```"
        let account = DocumentBody.account(body)
        try require(account == ["Most houseplants die from too much water.", "Signs", "Yellow leaves mean too much.", "Crisp edges mean too little.", "A table of Plant, Every", "Code starting not summarized"],
                    "The account is the sub-headings and each block's first sentence: \(account)")
        try require(DocumentBody.account("").isEmpty, "An empty body has no account")
        try require(DocumentBody.account("```sh\n\nbrew install pothos\nbrew upgrade\n```") == ["Code starting brew install pothos"], "A code block is accounted by its first line")
        try require(DocumentBody.account("1. ~~~sh\n   brew install jq\n   ~~~\n2. Then run it.") == ["Code starting brew install jq", "Then run it."],
                    "A list item that is only code is accounted by its first line")
        try require(DocumentBody.account("- [ ] Inspect leaves. Look underneath.\n- [x] Water roots.") == ["Inspect leaves.", "Water roots."],
                    "Checklist items are part of the account")
        try require(NativeDocumentWorker.parseSectionText("- [ ] Inspect leaves.", heading: "Seasons") == .accepted("- [ ] Inspect leaves."),
                    "A checklist counts as a section's text")
    }

    private static func emptySectionHarness(_ repository: LocalChatRepository, _ counter: NativeTaskEngineCounter,
                                            reply: @escaping @Sendable (NativeTaskGenerationJob) async throws -> NativeTaskGenerationCompletion) throws -> NativeTaskEngineHarness {
        try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter,
                                              identity: { _ in NativeWorkerIdentity(assistantName: nil, ownerName: nil) }, complete: reply)
    }

    private static func emptySectionContext(_ job: NativeTaskGenerationJob) -> [String: Any] {
        guard let user = job.messages.last?.content, let data = user.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    private static func emptySectionFilledOnRetry() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let recorder = NativeTaskJobRecorder()
        let harness = try emptySectionHarness(repository, NativeTaskEngineCounter()) { job in
            await recorder.record(job)
            if job.phase == "outline" { return SectionTextFixture.plan(["Watering", "Seasons"]) }
            if job.phase == "draft-1" {
                let earlier = await recorder.all().filter { $0.phase == "draft-1" }.count
                return .text(earlier == 1 ? "### Spring\n\n### Winter" : "### Spring\n\nRepot now.\n\n### Winter\n\nWater less.")
            }
            if job.phase.hasPrefix("revise") { return .text(SectionTextFixture.draft(in: job) ?? "") }
            return .text("Water when the top inch is dry.")
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Handbook", brief: SectionTextFixture.brief, inputs: SectionTextFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "A section filled on the second ask finishes")
        let drafts = await recorder.all().filter { $0.phase == "draft-1" }
        try require(drafts.count == 2 && SectionTextFixture.system(drafts[1]).contains(NativeDocumentWorker.emptyHeadingReason),
                    "The empty section was asked for again with the reason")
        let report = try repository.taskProjection(id: reference.id)?.snapshot?.result?.report ?? ""
        try require(report.contains("## Seasons\n\n### Spring\n\nRepot now.") && DocumentBody.emptyHeadings(report).isEmpty, "The saved document has text under every heading")
        await harness.stop()
    }

    private static func emptySectionStaysEmpty() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let recorder = NativeTaskJobRecorder()
        let harness = try emptySectionHarness(repository, NativeTaskEngineCounter()) { job in
            await recorder.record(job)
            if job.phase == "outline" { return SectionTextFixture.plan(["Watering", "Seasonal Care Shifts", "Pests"]) }
            if job.phase == "draft-1" { return .text("### Spring\n\n### Summer") }
            return .text("Water when the top inch is dry.")
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Handbook", brief: SectionTextFixture.brief, inputs: SectionTextFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .needsDecision }, "A section that stays empty stops at a card")
        let snapshot = try repository.taskProjection(id: reference.id)?.snapshot
        let expected = NativeTaskWorkerFailures.retryPrompt(NativeDocumentWorker.sectionMissingMessage("Seasonal Care Shifts"))
        try require(snapshot?.decision?.prompt == expected, "The card names the section: \(String(describing: snapshot?.decision?.prompt))")
        try require(expected.contains("“Seasonal Care Shifts”") && expected.contains("The other sections are kept"), "The card says the rest is kept")
        try require(snapshot?.checkpoint.drafts == ["Water when the top inch is dry."], "The written section is kept")
        try require(snapshot?.result == nil && snapshot?.state != .completed, "The document isn't ready")
        try require(await recorder.all().filter { $0.phase == "draft-2" }.isEmpty, "Writing doesn't skip past the empty section")
        await harness.stop()
    }

    private static func emptySectionHeadingOnly() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let recorder = NativeTaskJobRecorder()
        let harness = try emptySectionHarness(repository, NativeTaskEngineCounter()) { job in
            await recorder.record(job)
            if job.phase == "outline" { return SectionTextFixture.plan(["Seasons"]) }
            return .text("## Seasons")
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Handbook", brief: SectionTextFixture.brief, inputs: SectionTextFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .needsDecision }, "A reply that is only its heading stops at a card")
        let drafts = await recorder.all().filter { $0.phase == "draft-0" }
        try require(drafts.count == 3 && SectionTextFixture.system(drafts[1]).contains(NativeDocumentWorker.emptyReason), "Only its heading reads as empty and is asked again")
        let snapshot = try repository.taskProjection(id: reference.id)?.snapshot
        try require(snapshot?.decision?.prompt == NativeTaskWorkerFailures.retryPrompt(NativeDocumentWorker.sectionMissingMessage("Seasons")), "The card names the section")
        await harness.stop()
    }

    private static func emptySectionCoveredSent() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let recorder = NativeTaskJobRecorder()
        let harness = try emptySectionHarness(repository, NativeTaskEngineCounter()) { job in
            await recorder.record(job)
            if job.phase == "outline" { return SectionTextFixture.plan(["Watering", "Light", "Closing"]) }
            if job.phase.hasPrefix("revise") { return .text(SectionTextFixture.draft(in: job) ?? "") }
            let index = SectionTextFixture.index(job.phase)
            return .text(["Water when the top inch is dry. Never let pots stand in water.", "Bright indirect light suits most plants.", "Start with a pothos."][index])
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Handbook", brief: SectionTextFixture.brief, inputs: SectionTextFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "The document finishes")
        let jobs = await recorder.all()
        let first = jobs.first { $0.phase == "draft-0" }
        let third = jobs.first { $0.phase == "draft-2" }
        let lastRevision = jobs.first { $0.phase == "revise-2" }
        try require(first.map { emptySectionContext($0)["covered"] == nil } == true, "The first section has nothing before it")
        let covered = third.flatMap { emptySectionContext($0)["covered"] as? [[String: Any]] } ?? []
        try require(covered.map { $0["heading"] as? String } == ["Watering", "Light"], "The third section is told which sections came before")
        try require((covered.first?["points"] as? [String]) == ["Water when the top inch is dry."], "Each earlier section comes with a short account")
        try require(third.map { SectionTextFixture.system($0).contains("Do not repeat it.") } == true, "The instruction says not to repeat what came before")
        let revised = lastRevision.flatMap { emptySectionContext($0)["covered"] as? [[String: Any]] } ?? []
        try require(revised.map { $0["heading"] as? String } == ["Watering", "Light"], "A revision is told what the revised sections before it say")
        await harness.stop()
    }

    private static func emptySectionPayload(contextTokens: Int? = nil) throws -> Data {
        let request = try NativeResearchTaskRequest(objective: SectionTextFixture.brief, deliverables: SectionTextFixture.inputs, workerType: "document", title: "Handbook")
        var binding = NativeTaskAdmissionBinding(id: "fixture", admissionBase: URL(string: "http://127.0.0.1:9")!, enrollmentDigest: "fixture")
        binding.contextTokens = contextTokens
        return try JSONEncoder().encode(NativeResearchTaskPayload(request: request, nativeBinding: binding))
    }

    private static func emptySectionRecord(_ checkpoint: NativeDocumentCheckpoint, reply: Data? = nil, contextTokens: Int? = nil) throws -> NativeTaskRecord {
        NativeTaskRecord(id: "fixture", workerType: "document", payload: try emptySectionPayload(contextTokens: contextTokens), state: .running, checkpoint: try checkpoint.encoded(),
                         result: nil, decision: nil, decisionReply: reply, cancelRequested: false, generation: 1, createdAt: 0, updatedAt: 0)
    }

    private static func emptySectionFinalGate() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let exchange = NativeTaskGenerationExchange(store: NativeTaskStore(database: repository.database), admission: { .local(NativeInferenceArbiter(cooldown: 0)) })
        let identity = NativeWorkerIdentity(assistantName: nil, ownerName: nil)
        var saved = NativeDocumentCheckpoint()
        saved.phase = NativeDocumentPhase.assemble.rawValue
        saved.outline = ["Watering", "Seasonal Care Shifts", "Pests"].map { NativeDocumentSection(heading: $0, instructions: "Cover " + $0) }
        saved.drafts = ["", "", ""]
        saved.revisions = ["Water weekly.", "### Spring\n\n### Winter", "Check the leaves."]
        let paused = try await NativeDocumentWorker.step(try emptySectionRecord(saved), exchange: exchange, identity: identity)
        try require(paused.state == .needsDecision && paused.result == nil, "A saved document with an empty section isn't finished")
        let prompt = (try? NativeTaskStore.object(paused.decision ?? Data()))?["prompt"] as? String
        try require(prompt == NativeDocumentWorker.sectionsMissingMessage(["Seasonal Care Shifts"]), "The card names the section: \(String(describing: prompt))")
        try require(prompt?.hasSuffix("Write it again?") == true && prompt?.contains("The other sections are kept") == true, "The card offers to write it again and keeps the rest")
        let held = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: paused.checkpoint)
        try require(held.rewrite == [1] && held.revisions == saved.revisions, "Only that section is marked to write again and every section is kept")
        let projected = try JSONDecoder().decode(NativeTaskCheckpoint.self, from: paused.checkpoint)
        try require(NativeTaskProjection.documentMilestone(projected) == "Writing section 2 of 3 again.", "The progress line names the section being written again")
        try require(NativeDocumentWorker.sectionsMissingMessage(["A", "B", "C"]).hasPrefix("The sections “A”, “B” and “C” have nothing under the heading")
                    && NativeDocumentWorker.sectionsMissingMessage(["A", "B"]).hasSuffix("Write them again?"), "Several sections read as a list")
        let retry = try NativeTaskStore.canonical(["action": "retry"])
        let crowded = try await NativeDocumentWorker.step(try emptySectionRecord(held, reply: retry, contextTokens: 1), exchange: exchange, identity: identity)
        let crowdedPrompt = (try? NativeTaskStore.object(crowded.decision ?? Data()))?["prompt"] as? String
        try require(crowded.state == .needsDecision && crowdedPrompt == NativeTaskWorkerFailures.retryPrompt(NativeTaskWorkerFailures.planGrewMessage),
                    "A rewrite too big to send says so instead of calling the section empty: \(String(describing: crowdedPrompt))")
        let kept = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: crowded.checkpoint)
        try require(kept.rewrite == [1] && kept.revisions == saved.revisions, "The section and the rewrite are kept for the next try")
        var bullets = NativeDocumentCheckpoint()
        bullets.phase = NativeDocumentPhase.assemble.rawValue
        bullets.bulletCount = 1
        bullets.outline = [NativeDocumentSection(heading: "Handbook", instructions: "Write the complete requested list.")]
        bullets.drafts = [""]
        bullets.revisions = ["- &nbsp;"]
        let blank = try await NativeDocumentWorker.step(try emptySectionRecord(bullets), exchange: exchange, identity: identity)
        let blankHeld = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: blank.checkpoint)
        try require(blank.state == .needsDecision && blank.result == nil && blankHeld.rewrite == [0], "A saved list with no text under it isn't finished either")
        var finished = saved
        finished.revisions[1] = "Water less in winter."
        let done = try await NativeDocumentWorker.step(try emptySectionRecord(finished), exchange: exchange, identity: identity)
        try require(done.state == .completed, "A complete saved document finishes as before")
    }

    private static func emptySectionRewritePrompt() throws {
        let require = NativeTaskFixture.require
        let request = try NativeResearchTaskRequest(objective: SectionTextFixture.brief, deliverables: SectionTextFixture.inputs, workerType: "document", title: "Handbook")
        let payload = NativeResearchTaskPayload(request: request, nativeBinding: nil)
        let identity = NativeWorkerIdentity(assistantName: nil, ownerName: nil)
        var checkpoint = NativeDocumentCheckpoint()
        checkpoint.phase = NativeDocumentPhase.revise.rawValue
        checkpoint.outline = ["Watering", "Seasons", "Pests"].map { NativeDocumentSection(heading: $0, instructions: "Cover " + $0) }
        checkpoint.drafts = ["", "", ""]
        checkpoint.revisions = ["Water weekly.", "### Spring", "Check the leaves."]
        checkpoint.rewrite = [1]
        try require(checkpoint.rewriting == 1 && checkpoint.sectionIndex == 1 && checkpoint.stepKey == "revise:rewrite:1", "The rewrite step is its own step")
        let messages = NativeDocumentWorker.messages(payload: payload, checkpoint: checkpoint, identity: identity)
        let system = messages.first?.content ?? ""
        let context = (try? JSONSerialization.jsonObject(with: Data((messages.last?.content ?? "").utf8)) as? [String: Any]) ?? [:]
        try require(system.contains("Write this section again.") && !system.contains("Your last reply"), "The rewrite asks for the section again without blaming a reply")
        try require(context["section"] as? Int == 2 && context["draft"] == nil, "The rewrite is for the empty section")
        let covered = (context["covered"] as? [[String: Any]])?.map { $0["heading"] as? String } ?? []
        try require(covered == ["Watering", "Pests"], "The rewrite knows what every other section says")
        var checklist = checkpoint
        checklist.revisions[0] = "- [ ] Inspect leaves.\n- [x] Water roots."
        let listed = NativeDocumentWorker.messages(payload: payload, checkpoint: checklist, identity: identity)
        let listedContext = (try? JSONSerialization.jsonObject(with: Data((listed.last?.content ?? "").utf8)) as? [String: Any]) ?? [:]
        let first = (listedContext["covered"] as? [[String: Any]])?.first
        try require(first?["heading"] as? String == "Watering" && first?["points"] as? [String] == ["Inspect leaves.", "Water roots."],
                    "A checklist section is in the covered list sent with the section")
        var pictured = checkpoint
        pictured.revisions[0] = "![](https://example.com/diagram.png)"
        let pictureContext = (try? JSONSerialization.jsonObject(with: Data((NativeDocumentWorker.messages(payload: payload, checkpoint: pictured, identity: identity).last?.content ?? "").utf8)) as? [String: Any]) ?? [:]
        let pictureEntry = (pictureContext["covered"] as? [[String: Any]])?.first
        try require(pictureEntry?["heading"] as? String == "Watering" && (pictureEntry?["points"] as? [String])?.isEmpty == true,
                    "A section with nothing to summarize still appears in the covered list by its heading")
        try require(NativeDocumentWorker.parseSectionText("### Spring", heading: "Seasons") == .rejected("empty_heading"), "The rewrite is held to the same check")
    }

    private static func emptySectionFitted() throws {
        let require = NativeTaskFixture.require
        let request = try NativeResearchTaskRequest(objective: SectionTextFixture.brief, deliverables: SectionTextFixture.inputs, workerType: "document", title: "Handbook")
        let payload = NativeResearchTaskPayload(request: request, nativeBinding: nil)
        let identity = NativeWorkerIdentity(assistantName: nil, ownerName: nil)
        var checkpoint = NativeDocumentCheckpoint()
        checkpoint.phase = NativeDocumentPhase.draft.rawValue
        checkpoint.outline = ["Watering", "Light", "Pests"].map { NativeDocumentSection(heading: $0, instructions: "Cover " + $0) }
        checkpoint.drafts = ["Water weekly.", "Bright indirect light."]
        let full = NativeDocumentWorker.messages(payload: payload, checkpoint: checkpoint, identity: identity)
        let one = NativeDocumentWorker.messages(payload: payload, checkpoint: checkpoint, identity: identity, skipCovered: 1)
        let none = NativeDocumentWorker.messages(payload: payload, checkpoint: checkpoint, identity: identity, skipCovered: 2)
        let oneSize = NativeResourcePolicy.encodedSize(one)
        let fitted = NativeDocumentWorker.fitted(payload: payload, checkpoint: checkpoint, identity: identity) { NativeResourcePolicy.encodedSize($0) <= oneSize }
        try require(fitted == one && fitted != full, "The oldest account is dropped first when the prompt doesn't fit")
        let headings = ((try? JSONSerialization.jsonObject(with: Data((one.last?.content ?? "").utf8)) as? [String: Any])?["covered"] as? [[String: Any]])?.map { $0["heading"] as? String }
        try require(headings == ["Light"], "The newest account is the one kept")
        try require(!(none.first?.content ?? "").contains("Do not repeat it.") && (full.first?.content ?? "").contains("Do not repeat it."),
                    "The instruction about the covered list goes when the list does")
        let stuck = NativeDocumentWorker.fitted(payload: payload, checkpoint: checkpoint, identity: identity) { _ in false }
        try require(stuck == full, "When nothing fits the full prompt is returned for the existing too-long path")
    }

    private static func emptySectionSplitFits() throws {
        let require = NativeTaskFixture.require
        let request = try NativeResearchTaskRequest(objective: SectionTextFixture.brief, deliverables: SectionTextFixture.inputs, workerType: "document", title: "Handbook")
        let payload = NativeResearchTaskPayload(request: request, nativeBinding: nil)
        let identity = NativeWorkerIdentity(assistantName: nil, ownerName: nil)
        var proposed = NativeDocumentCheckpoint()
        proposed.phase = NativeDocumentPhase.draft.rawValue
        proposed.outline = ["Watering", "Light", "Pests one", "Pests two"].map { NativeDocumentSection(heading: $0, instructions: "Cover " + $0) }
        proposed.drafts = [String(repeating: "Water when the top inch is dry. ", count: 200), "Bright indirect light."]
        let bare = NativeDocumentWorker.messages(payload: payload, checkpoint: proposed, identity: identity, skipCovered: 1)
        let room = NativeResourcePolicy.encodedSize(bare)
        let fits: ([NativeTaskGenerationMessage]) -> Bool = { NativeResourcePolicy.encodedSize($0) <= room }
        try require(!fits(NativeDocumentWorker.messages(payload: payload, checkpoint: proposed, identity: identity)), "With every account the prompt is too big")
        try require(NativeDocumentWorker.sendable(payload: payload, checkpoint: proposed, identity: identity, fits: fits),
                    "A split is accepted when its sections can be sent without the oldest accounts")
        try require(!NativeDocumentWorker.sendable(payload: payload, checkpoint: proposed, identity: identity) { _ in false }, "A split that can't be sent at all is still refused")
    }

    private static func emptySectionCardFits() throws {
        let require = NativeTaskFixture.require
        let limit = NativeTaskProjection.decisionPromptScalars
        let long = String(repeating: "Seasonal care through the long winter ", count: 80)
        let single = NativeTaskWorkerFailures.retryPrompt(NativeDocumentWorker.sectionMissingMessage(long))
        try require(single.unicodeScalars.count <= limit && single.contains("…”") && single.contains("The other sections are kept"),
                    "A very long heading is shortened so the card still shows: \(single.unicodeScalars.count)")
        let many = (1...120).map { "Section heading number \($0) about plants" }
        let several = NativeDocumentWorker.sectionsMissingMessage(many)
        try require(several.unicodeScalars.count <= limit && several.contains("“Section heading number 1 about plants”") && several.contains(" more have nothing under the heading"),
                    "Many empty sections name as many as fit and count the rest: \(several.unicodeScalars.count)")
        let gate = NativeDocumentWorker.sectionsMissingMessage([long, "Pests"])
        try require(gate.unicodeScalars.count <= limit && gate.contains("1 more"), "A long first heading with others still fits")
        try require(NativeDocumentWorker.sectionsMissingMessage(["A", "B"]) == "The sections “A” and “B” have nothing under the heading, so the document isn't finished. The other sections are kept. Write them again?",
                    "Short headings are all named")
    }

    private static func emptySectionRewriteFinishes() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let recorder = NativeTaskJobRecorder()
        let harness = try emptySectionHarness(repository, NativeTaskEngineCounter()) { job in
            await recorder.record(job)
            if job.phase == "outline" { return SectionTextFixture.plan(["Watering", "Seasons", "Pests"]) }
            if job.phase == "draft-1" { return .text(" ") }
            if job.phase == "revise-1" { return .text("Water less in winter and move pots away from cold glass.") }
            return .text("Water when the top inch is dry.")
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Handbook", brief: SectionTextFixture.brief, inputs: SectionTextFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .needsDecision }, "The document pauses on its empty draft")
        guard let engineID = try repository.taskReference(id: reference.id)?.remoteTaskID else {
            throw NativeTaskFixture.Failure.assertion("The paused document has a saved id")
        }
        var saved = NativeDocumentCheckpoint()
        saved.phase = NativeDocumentPhase.assemble.rawValue
        saved.outline = ["Watering", "Seasons", "Pests"].map { NativeDocumentSection(heading: $0, instructions: "Cover " + $0) }
        saved.drafts = ["", "", ""]
        saved.revisions = ["Water when the top inch is dry.", "### Spring\n\n### Winter", "Check under the leaves."]
        saved.retry = true
        let encoded = String(decoding: try saved.encoded(), as: UTF8.self)
        try await repository.database.write { db in
            try db.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ? WHERE id = ?", arguments: [encoded, engineID])
        }
        await harness.tracker.retry(reference.id)
        let named = NativeTaskWorkerFailures.retryPrompt(NativeDocumentWorker.sectionsMissingMessage(["Seasons"]))
        try require(try await harness.wait(seconds: 120) {
            try harness.state(reference) == .needsDecision && repository.taskProjection(id: reference.id)?.snapshot?.decision?.prompt == named
        }, "Saved work with an empty section stops at the card naming it")
        await harness.tracker.retry(reference.id)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "Writing it again finishes the document")
        let rewrites = await recorder.all().filter { $0.phase == "revise-1" }
        try require(rewrites.count == 1 && SectionTextFixture.system(rewrites[0]).contains("Write this section again."), "Only the empty section was asked for again")
        let report = try repository.taskProjection(id: reference.id)?.snapshot?.result?.report ?? ""
        try require(report.contains("## Watering\n\nWater when the top inch is dry.") && report.contains("## Seasons\n\nWater less in winter")
                    && report.contains("## Pests\n\nCheck under the leaves.") && DocumentBody.emptyHeadings(report).isEmpty,
                    "The rewritten section sits between its kept neighbours: \(report)")
        await harness.stop()
    }
}
