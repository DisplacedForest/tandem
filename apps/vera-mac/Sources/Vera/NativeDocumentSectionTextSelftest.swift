import Foundation

enum SectionTextFixture {
    static let brief = "Write a guide to the workshop bench."
    static let inputs: [String] = ["The bench runs along the north wall."]
    static let longBody: String = (1...300).map { "Line \($0) of the bench guide, with a measured cut and a clamp check." }.joined(separator: "\n")
    static let longEscaped: String = longBody.replacingOccurrences(of: "\n", with: "\\n")

    static let shapes: [(name: String, heading: String, reply: String, body: String)] = [
        ("closed note and no brace", "Clamps",
         "{\"text\":\"## Clamps\\n\\nKeep four bar clamps by the vise.\\n\\nOil the screws each month.\", \"note\":\"I kept the clamp list short.\"",
         "Keep four bar clamps by the vise.\n\nOil the screws each month."),
        ("closed text and no brace", "Saws",
         "{\"text\":\"Hang the saws on the left.\\nThe rip saw goes nearest the door.\"",
         "Hang the saws on the left.\nThe rip saw goes nearest the door."),
        ("text written as an object", "Shelves",
         "{\"text\":{\"heading\":\"Top shelf\",\"body\":\"Glue and tape.\",\"heading\":\"Low shelf\",\"body\":\"Spare offcuts.\"}}",
         "### Top shelf\n\nGlue and tape.\n\n### Low shelf\n\nSpare offcuts."),
        ("trailing comma", "Lighting",
         "{\"text\":\"## Lighting\\n\\nTwo lamps over the bench.\\n\\nNote: swap the bulbs in spring.\",",
         "Two lamps over the bench.\n\nNote: swap the bulbs in spring."),
        ("long text and no brace", "Everything",
         "{\n  \"text\": \"" + longEscaped + "\\n\\n*\"",
         longBody + "\n\n*"),
        ("real line breaks between table rows", "Sizes",
         "{\n  \"text\": \"| Board | Width |\\n| --- | --- |\n| Oak | 6\\\" |\n| Pine | 8\\\" |\"\n}",
         "| Board | Width |\n| --- | --- |\n| Oak | 6\" |\n| Pine | 8\" |"),
        ("note without its opening quote", "Sharpening",
         "{\n  \"text\": \"Hone chisels after each job.\",\n  \"note\": I moved honing before storage.\"\n}",
         "Hone chisels after each job."),
        ("empty note and no brace", "Dust",
         "{\"text\":\"Run the extractor while cutting.\",\"note\":\"\"",
         "Run the extractor while cutting."),
        ("text as pairs with an indented code body", "Shell",
         "{\"text\":{\"heading\":\"Example\",\"body\":\"    echo ready\\n    echo done\"}}",
         "### Example\n\n    echo ready\n    echo done"),
        ("text as pairs whose heading repeats the section's, then an indented code body", "Example",
         "{\"text\":{\"heading\":\"Example\",\"body\":\"\\n    echo ready\\n    echo done\\n\"}}",
         "    echo ready\n    echo done"),
        ("text as pairs with a body ending in CRLF", "Shell",
         "{\"text\":{\"heading\":\"Example\",\"body\":\"    echo ready\\r\\n\"}}",
         "### Example\n\n    echo ready"),
        ("note before text", "Storage",
         "{\n \"note\": \"I grouped the boxes by size.\",\n \"text\": \"**Storage**\\n\\nSmall parts go in the drawers.\"\n}",
         "Small parts go in the drawers."),
    ]

    static let keptAsWritten: [(name: String, heading: String, reply: String)] = [
        ("a sentence before an object", "Finish coats", "I'm adding the finishing steps now.\n{\"text\":\"### Finishing\\n\\nSand to 220, then wipe on oil.\"}"),
        ("an object shown as an example after a sentence", "Format", "The response format is:\n{\"text\":\"hello\"}"),
        ("one swift code block", "Code", "```swift\nlet bench = Bench(length: 2.4)\nbench.clamp()\n```"),
        ("one json code block holding the old object", "Example", "```json\n{\"text\":\"hello\"}\n```"),
        ("two code blocks with prose between", "Blocks", "```\nfirst block\n```\n\nSome prose between them.\n\n```\nsecond block\n```"),
        ("a sub-heading ending in a hash", "C", "### C#\n\nLanguage-specific details."),
    ]

    static let plain: String = """
        {placeholder} is a word some templates use, and that's fine here.

        | Tool | Where | Note |
        | --- | --- | --- |
        | Mallet | "top" hook | {soft face} |
        | Square | drawer 2 | keep it 'true' |

        A line with a backslash \\ and a "quoted phrase".
        {"name": "not the text key"}
        """

    static func system(_ job: NativeTaskGenerationJob) -> String {
        job.messages.first?.content ?? ""
    }

    static func draft(in job: NativeTaskGenerationJob) -> String? {
        guard let user = job.messages.last?.content, let data = user.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["draft"] as? String
    }

    static func plan(_ headings: [String]) -> NativeTaskGenerationCompletion {
        let sections: [[String: String]] = headings.map { ["heading": $0, "instructions": "Cover " + $0] }
        let data: Data = (try? JSONSerialization.data(withJSONObject: ["sections": sections])) ?? Data()
        return .text(String(decoding: data, as: UTF8.self))
    }

    static func index(_ phase: String) -> Int {
        Int(phase.split(separator: "-").last ?? "") ?? 0
    }
}

@MainActor
extension SelfTest {
    static func runDocumentSectionText() async throws {
        try sectionTextShapesRead()
        try await sectionTextShapesSaved()
        try await sectionTextPlainKept()
        try await sectionTextContentKept()
        try sectionTextWrappers()
        try sectionTextOldObject()
        try await sectionTextRequests()
        try await sectionTextEmptyAskedAgain()
        try sectionTextOutline()
        try sectionTextUpgrade()
        print("  document section text OK (ten of the eleven recorded reply shapes and a note first, plain Markdown kept as written apart from trimming and line endings, examples and code kept as content, only a plain or markdown wrapper fence removed, the old object, plain requests, empty asked again then a card naming the section, outline unchanged, saved reasons from before)")
    }

    private static func sectionTextHarness(_ repository: LocalChatRepository, _ counter: NativeTaskEngineCounter,
                                           reply: @escaping @Sendable (NativeTaskGenerationJob) async throws -> NativeTaskGenerationCompletion) throws -> NativeTaskEngineHarness {
        try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter,
                                              identity: { _ in NativeWorkerIdentity(assistantName: nil, ownerName: nil) }, complete: reply)
    }

    private static func sectionTextReport(_ repository: LocalChatRepository, _ reference: NativeTaskReference) throws -> String {
        try repository.taskProjection(id: reference.id)?.snapshot?.result?.report ?? ""
    }

    private static func sectionTextShapesRead() throws {
        let require = NativeTaskFixture.require
        for shape in SectionTextFixture.shapes {
            let parsed = NativeDocumentWorker.parseSectionText(shape.reply, heading: shape.heading)
            try require(parsed == .accepted(shape.body), "A reply with \(shape.name) is read as its section: \(String(describing: parsed.value?.prefix(80)))")
        }
    }

    private static func sectionTextShapesSaved() async throws {
        let require = NativeTaskFixture.require
        let shapes = SectionTextFixture.shapes
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let harness = try sectionTextHarness(repository, counter) { job in
            await recorder.record(job)
            if job.phase == "outline" { return SectionTextFixture.plan(shapes.map(\.heading)) }
            let index = SectionTextFixture.index(job.phase)
            if job.phase.hasPrefix("draft") { return .text(shapes[min(index, shapes.count - 1)].reply) }
            return .text(SectionTextFixture.draft(in: job) ?? "")
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Bench", brief: SectionTextFixture.brief, inputs: SectionTextFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "A document whose sections came back in every recorded shape finishes")
        let drafts: [NativeTaskGenerationJob] = await recorder.all().filter { $0.phase.hasPrefix("draft") }
        try require(drafts.count == shapes.count, "Each section was asked for once: \(drafts.count)")
        let report = try sectionTextReport(repository, reference)
        for shape in shapes {
            try require(report.contains("## \(shape.heading)\n\n\(shape.body)"), "The section with \(shape.name) is saved under its heading")
        }
        try require(!report.contains("\"text\"") && !report.contains("\"note\""), "No wrapper text reaches the document")
        await harness.stop()
    }

    private static func sectionTextPlainKept() async throws {
        let require = NativeTaskFixture.require
        let plain = SectionTextFixture.plain
        try require(NativeDocumentWorker.parseSectionText("\n \n" + plain + "  \n\n", heading: "Tools") == .accepted(plain),
                    "Plain Markdown with a table, quotes, braces and line breaks is kept as written apart from blank lines and trailing spaces at its edges")
        try require(NativeDocumentWorker.parseSectionText("\n    echo ready\n    echo done\n") == .accepted("    echo ready\n    echo done")
                    && NativeDocumentWorker.parseSectionText("```\n\n    echo ready\n```") == .accepted("    echo ready"),
                    "An indented code block at the start of a section keeps its indentation")
        try require(NativeDocumentWorker.parseSectionText("First paragraph.\r\n\r\nSecond paragraph.") == .accepted("First paragraph.\n\nSecond paragraph.")
                    && NativeDocumentWorker.parseSectionText("\r\n    echo ready\r\n    echo done\r\n\r\n") == .accepted("    echo ready\n    echo done")
                    && NativeDocumentWorker.parseSectionText("{\"text\":\"Line one.\\r\\nLine two.\\r\\n\"}") == .accepted("Line one.\nLine two."),
                    "A section is kept as written apart from trimming and line endings, which become LF")
        try require(NativeDocumentWorker.parseSectionText("{\"title\": \"not a section key\"}\n\nBody.") == .accepted("{\"title\": \"not a section key\"}\n\nBody."),
                    "A reply that starts with a brace but not the old object is kept as written")
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let harness = try sectionTextHarness(repository, counter) { job in
            if job.phase == "outline" { return SectionTextFixture.plan(["Tools"]) }
            if job.phase.hasPrefix("draft") { return .text(plain + "\n") }
            return .text(SectionTextFixture.draft(in: job) ?? "")
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Plain", brief: SectionTextFixture.brief, inputs: SectionTextFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "A plain section finishes")
        try require(try sectionTextReport(repository, reference) == "# Plain\n\n## Tools\n\n" + plain + "\n", "The saved document holds the section exactly as written")
        await harness.stop()
    }

    private static func sectionTextContentKept() async throws {
        let require = NativeTaskFixture.require
        let kept = SectionTextFixture.keptAsWritten
        for example in kept {
            let parsed = NativeDocumentWorker.parseSectionText(example.reply, heading: example.heading)
            try require(parsed == .accepted(example.reply), "A section with \(example.name) is kept as written: \(String(describing: parsed.value))")
        }
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let harness = try sectionTextHarness(repository, counter) { job in
            await recorder.record(job)
            if job.phase == "outline" { return SectionTextFixture.plan(kept.map(\.heading)) }
            let index = SectionTextFixture.index(job.phase)
            if job.phase.hasPrefix("draft") { return .text(kept[min(index, kept.count - 1)].reply) }
            return .text(SectionTextFixture.draft(in: job) ?? "")
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Content", brief: SectionTextFixture.brief, inputs: SectionTextFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "A document of examples and code finishes")
        let drafts: [NativeTaskGenerationJob] = await recorder.all().filter { $0.phase.hasPrefix("draft") }
        try require(drafts.count == kept.count, "Each section was asked for once: \(drafts.count)")
        let report = try sectionTextReport(repository, reference)
        for example in kept {
            try require(report.contains("## \(example.heading)\n\n\(example.reply)"), "The section with \(example.name) is saved as written")
        }
        await harness.stop()
    }

    private static func sectionTextWrappers() throws {
        let require = NativeTaskFixture.require
        try require(NativeDocumentWorker.parseSectionText("```\nA wrapped body.\n```") == .accepted("A wrapped body.")
                    && NativeDocumentWorker.parseSectionText("```markdown\nA wrapped body.\n```") == .accepted("A wrapped body.")
                    && NativeDocumentWorker.parseSectionText("```md\nA wrapped body.\n```") == .accepted("A wrapped body."),
                    "A wrapper fence with no tag, or tagged markdown or md, is removed")
        try require(NativeDocumentWorker.parseSectionText("### Bench ###\n\nBody.", heading: "Bench") == .accepted("Body.")
                    && NativeDocumentWorker.parseSectionText("## Bench\n\nBody.", heading: "bench") == .accepted("Body."),
                    "A repeated heading with or without a closing hash run is removed")
        try require(NativeDocumentWorker.parseCondensedText("I will summarize the supplied material next.") == .rejected("not_json")
                    && NativeDocumentWorker.parseCondensedText("{\"text\":\"Notes on the bench.\"}") == .accepted("Notes on the bench."),
                    "Condensing still needs the object it asks for")
    }

    private static func sectionTextOldObject() throws {
        let require = NativeTaskFixture.require
        let old = "{\"text\":\"Body with a \\\"quote\\\" and a \\u00e9 and \\ud83d\\ude00.\",\"note\":\"Done.\"}"
        try require(NativeDocumentWorker.parseSectionText(old) == .accepted("Body with a \"quote\" and a \u{e9} and \u{1F600}."),
                    "The old object with escapes is still read")
        try require(NativeDocumentWorker.parseSectionText("```\n" + old + "\n```") == .accepted("Body with a \"quote\" and a \u{e9} and \u{1F600}.")
                    && NativeDocumentWorker.parseSectionText("```markdown\n" + old + "\n```") == .accepted("Body with a \"quote\" and a \u{e9} and \u{1F600}."),
                    "The old object in a plain or markdown wrapper fence is still read")
        try require(NativeDocumentWorker.parseSectionText("{\"text\":\"Unfinished") == .rejected("not_json"), "An old object whose text never closes is asked for again")
        try require(NativeDocumentWorker.parseSectionText("   \n\t ") == .rejected("empty"), "An empty reply is unusable")
    }

    private static func sectionTextRequests() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let harness = try sectionTextHarness(repository, counter) { job in
            await recorder.record(job)
            if job.phase == "outline" { return SectionTextFixture.plan(["Layout"]) }
            if job.phase.hasPrefix("draft") { return .text("A plain draft.") }
            return .text("A plain revision.")
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Requests", brief: SectionTextFixture.brief, inputs: SectionTextFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "A plain document finishes")
        let jobs = await recorder.all()
        let sections = jobs.filter { $0.phase.hasPrefix("draft") || $0.phase.hasPrefix("revise") }
        try require(sections.count == 2, "One draft and one revision were asked for: \(sections.count)")
        for job in sections {
            let system = SectionTextFixture.system(job)
            try require(!system.contains("JSON") && !system.contains("{\"text\"") && !system.contains("\"note\"")
                        && !system.contains(NativeTaskDelivery.notePrompt) && system.contains(NativeDocumentWorker.sectionRequest),
                        "The \(job.phase) request asks for the Markdown body only: \(system)")
        }
        let outline = jobs.first { $0.phase == "outline" }.map(SectionTextFixture.system) ?? ""
        try require(outline.contains("JSON") && outline.contains(NativeTaskDelivery.notePrompt), "The plan request still asks for the object and may carry a note")
        try require(try sectionTextReport(repository, reference).contains("## Layout\n\nA plain revision."), "The plain revision is the saved section")
        await harness.stop()
    }

    private static func sectionTextEmptyAskedAgain() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let harness = try sectionTextHarness(repository, counter) { job in
            await recorder.record(job)
            if job.phase == "outline" { return SectionTextFixture.plan(["Layout"]) }
            return .text(" \n ")
        }
        try await harness.start()
        let reference = try await harness.submitDocument(title: "Empty", brief: SectionTextFixture.brief, inputs: SectionTextFixture.inputs)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .needsDecision }, "A section that keeps coming back empty stops at a card")
        let drafts = await recorder.all().filter { $0.phase == "draft-0" }
        try require(drafts.count == 3, "The empty draft was asked for the existing three times: \(drafts.count)")
        try require(!SectionTextFixture.system(drafts[0]).contains(NativeDocumentWorker.emptyReason)
                    && SectionTextFixture.system(drafts[1]).contains(NativeDocumentWorker.emptyReason), "Asking again says the reply was empty")
        let snapshot = try repository.taskProjection(id: reference.id)?.snapshot
        let expected = NativeTaskWorkerFailures.retryPrompt(NativeDocumentWorker.sectionMissingMessage("Layout"))
        try require(snapshot?.decision?.prompt == expected, "The card names the empty section: \(String(describing: snapshot?.decision?.prompt))")
        await harness.stop()
    }

    private static func sectionTextOutline() throws {
        let require = NativeTaskFixture.require
        let plan = "{\"sections\":[{\"heading\":\"Layout\",\"instructions\":\"Cover the layout\"}],\"note\":\"\"}"
        try require(NativeDocumentWorker.parseOutline(plan) == .accepted([NativeDocumentSection(heading: "Layout", instructions: "Cover the layout")]),
                    "A recorded plan shape is read")
        try require(NativeDocumentWorker.parseOutline("Here is the plan.\n" + plan) == .rejected("not_json")
                    && NativeDocumentWorker.parseOutline(String(plan.dropLast())) == .rejected("not_json"), "The plan reader stays strict")
    }

    private static func sectionTextUpgrade() throws {
        let require = NativeTaskFixture.require
        let request = try NativeResearchTaskRequest(objective: SectionTextFixture.brief, deliverables: SectionTextFixture.inputs, workerType: "document", title: "Upgrade")
        let payload = NativeResearchTaskPayload(request: request, nativeBinding: nil)
        let identity = NativeWorkerIdentity(assistantName: nil, ownerName: nil)
        for phase in [NativeDocumentPhase.draft.rawValue, NativeDocumentPhase.revise.rawValue] {
            var checkpoint = NativeDocumentCheckpoint()
            checkpoint.phase = phase
            checkpoint.outline = [NativeDocumentSection(heading: "Layout", instructions: "Cover the layout")]
            checkpoint.drafts = phase == NativeDocumentPhase.revise.rawValue ? ["A draft saved before."] : []
            checkpoint.reaskReason = "not_json"
            checkpoint.shrinkStep = checkpoint.stepKey
            let saved = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: try checkpoint.encoded())
            let system = NativeDocumentWorker.messages(payload: payload, checkpoint: saved, identity: identity).first?.content ?? ""
            try require(system.contains(NativeDocumentWorker.sectionShapeReason) && !system.contains("JSON"),
                        "A \(phase) step saved while asking again before the upgrade now asks for the Markdown body")
        }
    }
}
