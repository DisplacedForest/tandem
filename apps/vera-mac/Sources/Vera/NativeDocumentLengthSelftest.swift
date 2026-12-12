import Foundation

enum DocumentLengthFixture {
    static let identity = NativeWorkerIdentity(assistantName: nil, ownerName: nil)
    static let brief = "Write a short guide to the workshop bench, with a table of clamp sizes."
    static let inputs: [String] = ["The bench runs along the north wall."]
    static let outline: [NativeDocumentSection] = [NativeDocumentSection(heading: "Layout", instructions: "Cover the layout"),
                                                    NativeDocumentSection(heading: "Tools", instructions: "Cover the tools")]

    static func binding() -> NativeTaskAdmissionBinding {
        NativeTaskAdmissionBinding(id: "length-binding", admissionBase: URL(string: "https://provider.test/v1")!,
                                   enrollmentDigest: String(repeating: "b", count: 64), outputTokens: nil, reasoning: false, contextTokens: 32_000)
    }

    static func digest(_ messages: [NativeTaskGenerationMessage]) -> String {
        nativeTaskDigest(Data(messages.map { $0.role + "\n" + $0.content }.joined(separator: "\n\u{1}\n").utf8))
    }

    static func checkpoints() -> [(String, NativeDocumentCheckpoint)] {
        var cases: [(String, NativeDocumentCheckpoint)] = []
        for reason in [nil, "not_json", "cut_off", "too_long", "empty"] as [String?] {
            var plan = NativeDocumentCheckpoint()
            plan.reaskReason = reason
            plan.shrinkStep = plan.stepKey
            plan.shrinks = reason == nil ? 0 : 1
            cases.append(("outline \(reason ?? "first")", plan))
        }
        for index in 0..<2 {
            for reason in [nil, "empty", "cut_off"] as [String?] {
                var draft = NativeDocumentCheckpoint()
                draft.phase = "draft"
                draft.outline = outline
                draft.drafts = Array(repeating: "Draft text for the earlier part.", count: index)
                draft.reaskReason = reason
                draft.shrinkStep = draft.stepKey
                cases.append(("draft \(index) \(reason ?? "first")", draft))
                var revise = NativeDocumentCheckpoint()
                revise.phase = "revise"
                revise.outline = outline
                revise.drafts = outline.map { "Draft of " + $0.heading }
                revise.revisions = Array(repeating: "Revised text for the earlier part.", count: index)
                revise.reaskReason = reason
                revise.shrinkStep = revise.stepKey
                cases.append(("revise \(index) \(reason ?? "first")", revise))
            }
        }
        var rewrite = NativeDocumentCheckpoint()
        rewrite.phase = "revise"
        rewrite.outline = outline
        rewrite.drafts = ["", ""]
        rewrite.revisions = ["Kept layout.", "## Empty"]
        rewrite.rewrite = [1]
        cases.append(("rewrite", rewrite))
        var bullets = NativeDocumentCheckpoint()
        bullets.phase = "draft"
        bullets.outline = [outline[0]]
        bullets.bulletCount = 5
        cases.append(("bullets", bullets))
        var split = NativeDocumentCheckpoint()
        split.phase = "draft"
        split.outline = outline
        split.splitting = true
        split.reaskReason = "cut_off"
        split.shrinkStep = split.stepKey
        cases.append(("split", split))
        return cases
    }

    static func payload(title: String?) throws -> NativeResearchTaskPayload {
        let request = try NativeResearchTaskRequest(objective: brief, deliverables: inputs, workerType: "document", title: title)
        return NativeResearchTaskPayload(request: request, nativeBinding: binding())
    }

    static let today: [String: String] = Dictionary(uniqueKeysWithValues: [
        ("titled outline first", "44c4d99bf22a48e9432a889ee0521af0611f62aabd716dd0cb0191a61b7ff618"),
        ("titled outline not_json", "ece79ce9dbac318db8445b01607ff95cdb3936ab74b3891793ab92349bfdf934"),
        ("titled outline cut_off", "3a038a8bfc122495b8575a61ea17b4b2019f8284339532c6e19783701f8b5896"),
        ("titled outline too_long", "eab5241f1c882f05d1ca7b37fae019f53fe5c9dcc74629b82e3c5e255fcf7466"),
        ("titled outline empty", "036d893c6c106a5a25930baadeee956f8154033217748f2fd01584b12ba010fd"),
        ("titled draft 0 first", "54f0be7d955640e7d6fd43469e1dcc407196a6820f4570b675ae305a1849fd14"),
        ("titled revise 0 first", "95ffc5b83f3f6ae0fdafa514ea4da71c885ddf52fa8b4031e3f25b2a0ae63148"),
        ("titled draft 0 empty", "fe4405fbb3925b7fb83c7abccfcf428efbb13035863b07f6a34ce565d3d6afc4"),
        ("titled revise 0 empty", "f5d451ebb8ffcd76d9db6738fcac70da6710e93621dd2e6ce46cd6f2d92aa59e"),
        ("titled draft 0 cut_off", "54f0be7d955640e7d6fd43469e1dcc407196a6820f4570b675ae305a1849fd14"),
        ("titled revise 0 cut_off", "9ec50fbf135fc99389fa80ef52a6cd4100feab7ec9ac7db11372d3b54a051048"),
        ("titled draft 1 first", "1ca321668559ac246f4e0ece2de6c1c263baee0b2bfa69feb2314e4238988ea2"),
        ("titled revise 1 first", "2720cef8c90f7a7dded7e856b5328e68827b4d974d98fd7d8dfe2872f2fe93cc"),
        ("titled draft 1 empty", "d3cb842f0f3e744ab0a79c222c8d85c602ed5e6ad71e6610f91d537f2cbd4937"),
        ("titled revise 1 empty", "6d917b8effde23eac6e288e60a8c875a8135eeb89c790ad3440f3add4ae82c99"),
        ("titled draft 1 cut_off", "1ca321668559ac246f4e0ece2de6c1c263baee0b2bfa69feb2314e4238988ea2"),
        ("titled revise 1 cut_off", "f5d40b1c685608d05b5816fa36848401bcbcb78693f8869fb78d9148aca1933c"),
        ("titled rewrite", "fa30b3f002ceb28594ada6ab3883e2354118303220b7c0ef166e5f1a8434eddf"),
        ("titled bullets", "8fcad0316e1d8259ee3c5ed2d8badc5e76f16fecf1f37b1f3228fdb02b6557bc"),
        ("titled split", "d2b3059e080ceb4c8d6f653c993714a7107f13557f51c02ff3f601f4563f5609"),
        ("untitled outline first", "abafa5484fba2a7192aed9d2de9b1c5b1659af5e398c5ae0717fe77457074922"),
        ("untitled outline not_json", "b69c46123cda0a002adfa71ed5c47d17cb03b57595435f9d095d6ea57a0e9330"),
        ("untitled outline cut_off", "475e82fed799681c8cb918d9843d3b624b15cb26a664539a94a82ef132f7c13c"),
        ("untitled outline too_long", "5e321315fa33720d8b57d31698e17e3e70eb2c6bc4fc56087a7e4380a9a5d81c"),
        ("untitled outline empty", "914515fd7c72ce51b08f6c35900d34b99feff578be307896fa1db1faa75c9b71"),
        ("untitled draft 0 first", "e4d3591e3d819d4a57013cef69778318798697233f8a9cda679433edbb50e880"),
        ("untitled revise 0 first", "de27e585e6dd90d4624eccbafd4ed01168ad011c86f677819155ed9bef5357a3"),
        ("untitled draft 0 empty", "715a39d3109c7e87a371eb4eb340e9d2242e5c14b6c19505bb4186f21f8cbf80"),
        ("untitled revise 0 empty", "450abd418a74094a4d78a06e92761afe6c79dce4d35beba8a5f7f1994abb86b7"),
        ("untitled draft 0 cut_off", "e4d3591e3d819d4a57013cef69778318798697233f8a9cda679433edbb50e880"),
        ("untitled revise 0 cut_off", "020a0fea51b129c8ec02ad548f1a8a76a679bd16ed1c88c4bf76ddde9741eb7e"),
        ("untitled draft 1 first", "d4cbf8f05e5ddf9f5eb3c198c0014154022350206875d924694b8f28567d6512"),
        ("untitled revise 1 first", "8e917cb283d8bcd8eded09af932d8c7499b99267c96456e14f46a0e592221846"),
        ("untitled draft 1 empty", "3e18ea6fe25b726b12751afa3569feffeb78db4d15c43a925453f9392777b4a2"),
        ("untitled revise 1 empty", "79f13b98db4512189fcc2675ddcb22255b6cdc1a1307cbf3c8ba9b7c380663cb"),
        ("untitled draft 1 cut_off", "d4cbf8f05e5ddf9f5eb3c198c0014154022350206875d924694b8f28567d6512"),
        ("untitled revise 1 cut_off", "834173358967528a95ea6660102f90754bbd334960d4cea9df0efa07f5b14cba"),
        ("untitled rewrite", "60be76cb95c6428aa4b1f2a1f3d138722c06ddd99f93e96dd43361970b35e56a"),
        ("untitled bullets", "2b01af7b44fe46447a31b56c3da449af0eba5b8082784a9135870c7141327440"),
        ("untitled split", "05d1ddf0e45e7b4212d9c7fcfeda58185f1f2bf3ada062688df7c6b23b14b673"),
    ])

    static func plan(name: String?, _ headings: [String] = ["Layout", "Tools"]) -> NativeTaskGenerationCompletion {
        var object: [String: Any] = ["sections": headings.map { ["heading": $0, "instructions": "Cover " + $0] }]
        if let name { object["name"] = name }
        let data: Data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return .text(String(decoding: data, as: UTF8.self))
    }

    static func reply(_ job: NativeTaskGenerationJob, name: String?) -> NativeTaskGenerationCompletion {
        if job.phase == "outline" { return plan(name: name) }
        if job.phase.hasPrefix("draft") { return ResourcePolicyFixture.text("Draft for \(job.phase).") }
        return ResourcePolicyFixture.text("Revised \(job.phase).")
    }

    static func system(_ job: NativeTaskGenerationJob) -> String {
        job.messages.first?.content ?? ""
    }
}

@MainActor
extension SelfTest {
    static func runDocumentLength() async throws {
        try await lengthFromToolCall()
        try lengthSavedShape()
        try lengthPromptsPinned()
        try lengthSweep()
        try await lengthInEveryRequest()
        try await lengthNamedByWriter()
        try await lengthGivenTitleKept()
        try await lengthNameAskedAgain()
        print("  document length and name OK (tool call, saved shape, prompts unchanged without a length, no made-up sizes, length in every request, named by the writer, given title kept, name asked again)")
    }

    private static func lengthTool() throws -> (NativeToolDefinition, LocalChatRepository) {
        let repository = try LocalChatRepository(inMemory: true)
        let engine = NativeTaskLocalEngine(database: repository.database, pollSeconds: 0.05, workers: { _ in
            ["document": NativeTaskWorker(timeoutSeconds: 60) { task in NativeTaskStepResult(checkpoint: task.checkpoint) }]
        })
        let service = NativeTaskHandoffService(repository: repository, client: engine.client, configuredBase: { NativeTaskLocalEngine.identity.base })
        let tool = NativeTaskTools.definition(service: service, origin: try NativeTaskFixture.origin(repository), profile: nil,
                                              searchAvailable: { false }, didSave: { _ in })
        return (tool, repository)
    }

    private static func lengthFromToolCall() async throws {
        let require = NativeTaskFixture.require
        var repository = try lengthTool().1
        func call(_ objective: String, title: String? = nil, length: String? = nil) async throws -> NativeResearchTaskRequest? {
            var arguments: [String: NativeJSONValue] = ["worker_type": .string("document"), "objective": .string(objective),
                                                        NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)]
            if let title { arguments["title"] = .string(title) }
            if let length { arguments["length"] = .string(length) }
            let (tool, fresh) = try lengthTool()
            repository = fresh
            _ = try await tool.execute(arguments)
            return try repository.taskReferences().first { $0.request.objective == objective }?.request
        }
        let paged = try await call("Write a guide to the bench vise.", length: "one page")
        try require(paged?.length == "one page", "A stated length is kept in the person's words: \(String(describing: paged?.length))")
        let plain = try await call("Write a guide to the bench drawers.")
        try require(plain != nil && plain?.length == nil, "No stated length leaves it out")
        let blank = try await call("Write a guide to the bench lamp.", length: "   ")
        try require(blank != nil && blank?.length == nil, "A blank length is left out")
        let expected = "The length must be one line of at most \(NativeResourcePolicy.headingCharacters) characters."
        for bad in [String(repeating: "w", count: NativeResourcePolicy.headingCharacters + 1), "one\npage"] {
            var refused: String?
            do { _ = try await call("Write a guide to the bench stool \(bad.count).", length: bad) } catch { refused = error.localizedDescription }
            try require(refused == expected, "A length that is too long or on two lines is refused like a title: \(String(describing: refused))")
            let saved = try repository.taskReferences().contains { $0.request.objective.hasPrefix("Write a guide to the bench stool") }
            try require(!saved, "Nothing is saved for a refused length")
        }
        let prefixed = try await call("Write a short guide to the bench clamps, with a table.", title: "  write a SHORT guide to the bench ")
        try require(prefixed != nil && prefixed?.title == nil, "A title that only repeats the start of the brief counts as no title")
        let named = try await call("Write a short guide to the bench saws.", title: "Bench saw care")
        try require(named?.title == "Bench saw care", "A real title is kept as given")
        let whole = try await call("Write a short guide to the bench oil.", title: "Write a short guide to the bench oil.")
        try require(whole != nil && whole?.title == nil, "A title equal to the whole brief counts as no title")
    }

    private static func lengthSavedShape() throws {
        let require = NativeTaskFixture.require
        let old = Data("{\"deliverables\":[\"A note\"],\"objective\":\"Write a guide to the bench.\",\"title\":\"Bench\",\"worker_type\":\"document\"}".utf8)
        let decoded = try JSONDecoder().decode(NativeResearchTaskRequest.self, from: old)
        try require(decoded.length == nil && decoded.title == "Bench", "A request saved without a length reads back with none")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let again = try encoder.encode(decoded)
        try require(again == old, "A request with no length saves exactly as before: \(String(decoding: again, as: UTF8.self))")
        let body = try NativeTaskCreateRequest(request: decoded, idempotencyKey: UUID()).encoded()
        try require(!String(decoding: body, as: UTF8.self).contains("length"), "The sent request has no length field when none was stated")
        let sized = try NativeResearchTaskRequest(objective: "Write a guide to the bench.", deliverables: [], workerType: "document", length: "one page")
        let round = try JSONDecoder().decode(NativeResearchTaskRequest.self, from: try encoder.encode(sized))
        try require(round == sized && round.length == "one page", "A stated length saves and reads back")
        let payload = try JSONDecoder().decode(NativeResearchTaskPayload.self, from: try NativeTaskCreateRequest(request: sized, idempotencyKey: UUID()).encoded()
            .withPayloadOnly())
        try require(payload.length == "one page", "The length reaches the writer's saved input")
        let research = try NativeResearchTaskRequest(objective: "Compare bench vises.", deliverables: [], length: "one page")
        try require(research.length == nil, "Only a document carries a length")
    }

    private static func lengthPromptsPinned() throws {
        let require = NativeTaskFixture.require
        let identity = DocumentLengthFixture.identity
        var compared = 0
        for title in ["Bench guide", nil] as [String?] {
            let plain = try DocumentLengthFixture.payload(title: title)
            var sized = plain
            sized.length = "one page"
            let label = title == nil ? "untitled" : "titled"
            for (name, checkpoint) in DocumentLengthFixture.checkpoints() {
                let built = NativeDocumentWorker.messages(payload: plain, checkpoint: checkpoint, identity: identity)
                var today = built
                if title == nil, checkpoint.phase == "outline" {
                    let system = built[0].content
                    try require(system.contains(NativeDocumentWorker.namedPlanRequest), "An untitled plan asks for a name: \(name)")
                    today[0] = NativeTaskGenerationMessage(role: "system", content: system.replacingOccurrences(of: NativeDocumentWorker.namedPlanRequest,
                                                                                                         with: NativeDocumentWorker.planRequest))
                } else {
                    try require(!built[0].content.contains("\"name\""), "No name is asked outside an untitled plan: \(label) \(name)")
                }
                let pinned = DocumentLengthFixture.today["\(label) \(name)"]
                try require(pinned != nil && DocumentLengthFixture.digest(today) == pinned,
                            "With no length the \(label) \(name) request is byte for byte what it was before")
                let longer = NativeDocumentWorker.messages(payload: sized, checkpoint: checkpoint, identity: identity)
                var stripped = longer.map(\.content)
                stripped[0] = stripped[0].replacingOccurrences(of: NativeDocumentWorker.planLength("one page"), with: "")
                    .replacingOccurrences(of: NativeDocumentWorker.sectionLength("one page"), with: "")
                if checkpoint.currentReason == "too_long",
                   let roomy = NativeDocumentWorker.reaskSentence(payload: plain, checkpoint: checkpoint, identity: identity),
                   let tight = NativeDocumentWorker.reaskSentence(payload: sized, checkpoint: checkpoint, identity: identity) {
                    stripped = stripped.map { $0.replacingOccurrences(of: tight, with: roomy) }
                }
                try require(stripped == built.map(\.content), "A length only adds its own sentence: \(label) \(name)")
                compared += 1
            }
        }
        try require(compared == 2 * DocumentLengthFixture.checkpoints().count, "Every request was compared: \(compared)")
    }

    private static func lengthSweep() throws {
        let require = NativeTaskFixture.require
        let patterns: [String] = ["at most \\d", "under \\d", "no more than \\d", "up to \\d", "\\d+ sections", "\\d+ characters"]
        let identity = DocumentLengthFixture.identity
        for title in ["Bench guide", nil] as [String?] {
            var payload = try DocumentLengthFixture.payload(title: title)
            payload.length = "one page"
            for (name, checkpoint) in DocumentLengthFixture.checkpoints() {
                var text = NativeDocumentWorker.messages(payload: payload, checkpoint: checkpoint, identity: identity).map(\.content).joined(separator: "\n")
                if checkpoint.currentReason == "too_long", let allowed = NativeDocumentWorker.reaskSentence(payload: payload, checkpoint: checkpoint, identity: identity) {
                    text = text.replacingOccurrences(of: allowed, with: "")
                }
                for pattern in patterns {
                    let found = ResourcePolicyFixture.found("(?i)" + pattern, in: text)
                    try require(found.isEmpty, "No made-up size reaches the model with a length: \(name) \(found)")
                }
            }
        }
    }

    private static func lengthHarness(_ repository: LocalChatRepository, _ recorder: NativeTaskJobRecorder,
                                      reply: @escaping @Sendable (NativeTaskGenerationJob) async throws -> NativeTaskGenerationCompletion) throws -> NativeTaskEngineHarness {
        try NativeTaskEngineHarness.makeTurns(repository: repository, counter: NativeTaskEngineCounter(),
                                              identity: { _ in DocumentLengthFixture.identity }) { job in
            await recorder.record(job)
            return try await reply(job)
        }
    }

    private static func lengthSubmit(_ harness: NativeTaskEngineHarness, title: String?, length: String?) async throws -> NativeTaskReference {
        let request = try NativeResearchTaskRequest(objective: DocumentLengthFixture.brief, deliverables: DocumentLengthFixture.inputs,
                                                    workerType: "document", title: title, length: length)
        return try await harness.service.submit(origin: try NativeTaskFixture.origin(harness.repository), request: request, profile: harness.profile)
    }

    private static func lengthShown(_ repository: LocalChatRepository, _ reference: NativeTaskReference) throws -> (report: String, result: String?, work: String, artifact: String?) {
        let saved = try repository.taskReference(id: reference.id)!
        let snapshot = try repository.taskProjection(id: reference.id)!.snapshot!
        let shown = try NativeTaskProjection.display(reference: saved, snapshot: snapshot)
        return (snapshot.result?.report ?? "", snapshot.result?.title, NativeTaskDelivery.workTitle(saved, snapshot: snapshot), shown.artifact?.title)
    }

    private static func lengthInEveryRequest() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let recorder = NativeTaskJobRecorder()
        let harness = try lengthHarness(repository, recorder) { DocumentLengthFixture.reply($0, name: "Bench care guide") }
        try await harness.start()
        let reference = try await lengthSubmit(harness, title: nil, length: "one page")
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "A document with a length finishes")
        let jobs = await recorder.all()
        let outlines = jobs.filter { $0.phase == "outline" }
        let sections = jobs.filter { $0.phase.hasPrefix("draft") || $0.phase.hasPrefix("revise") }
        try require(outlines.count == 1 && sections.count == 4, "One plan, two drafts and two revisions: \(outlines.count) \(sections.count)")
        let planText = DocumentLengthFixture.system(outlines[0])
        try require(planText.contains("\"one page\"") && planText.contains(NativeDocumentWorker.planLength("one page")),
                    "The plan request quotes the length and sizes the plan to it")
        for job in sections {
            let text = DocumentLengthFixture.system(job)
            try require(text.contains("\"one page\"") && text.contains(NativeDocumentWorker.sectionLength("one page")),
                        "The \(job.phase) request quotes the length and keeps the section in proportion")
        }
        await harness.stop()
    }

    private static func lengthNamedByWriter() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let recorder = NativeTaskJobRecorder()
        let name = "Bench care guide"
        let harness = try lengthHarness(repository, recorder) { DocumentLengthFixture.reply($0, name: "\"" + name + ".\"") }
        try await harness.start()
        let reference = try await lengthSubmit(harness, title: nil, length: nil)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "An untitled document finishes")
        let shown = try lengthShown(repository, reference)
        try require(shown.report.hasPrefix("# " + name + "\n"), "The document's heading is the writer's name: \(shown.report.prefix(60))")
        try require(shown.result == name && shown.work == name && shown.artifact == name,
                    "The result, the card and the document all use the name: \(String(describing: shown.result)) \(shown.work) \(String(describing: shown.artifact))")
        try require(!DocumentLengthFixture.brief.lowercased().hasPrefix(name.lowercased()), "The name is not the start of the brief")
        let jobs = await recorder.all()
        let outlines = jobs.filter { $0.phase == "outline" }
        try require(outlines.count == 1 && DocumentLengthFixture.system(outlines[0]).contains(NativeDocumentWorker.namedPlanRequest),
                    "The plan was asked once, with a name")
        let drafts = jobs.filter { $0.phase.hasPrefix("draft") }
        try require(drafts.allSatisfy { ($0.messages.last?.content ?? "").contains("\"title\":\"" + name + "\"") }, "Sections are written under the name")
        await harness.stop()
    }

    private static func lengthGivenTitleKept() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let recorder = NativeTaskJobRecorder()
        let harness = try lengthHarness(repository, recorder) { DocumentLengthFixture.reply($0, name: "Something else") }
        try await harness.start()
        let reference = try await lengthSubmit(harness, title: "Bench guide", length: nil)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "A titled document finishes")
        let shown = try lengthShown(repository, reference)
        try require(shown.report.hasPrefix("# Bench guide\n") && shown.result == "Bench guide" && shown.work == "Bench guide" && shown.artifact == "Bench guide",
                    "The given title is kept everywhere: \(shown.work)")
        let outlines = await recorder.all().filter { $0.phase == "outline" }
        try require(outlines.count == 1 && DocumentLengthFixture.digest(outlines[0].messages) == DocumentLengthFixture.today["titled outline first"],
                    "The plan request for a titled document is what it was before")
        await harness.stop()
    }

    private static func lengthNameAskedAgain() async throws {
        let require = NativeTaskFixture.require
        let cases: [(first: String?, second: String?, reason: String, title: String)] = [
            (nil, nil, NativeDocumentWorker.unnamedReason, "Document"),
            ("Write a short guide to the workshop bench", "Bench care guide", NativeDocumentWorker.briefNameReason, "Bench care guide"),
        ]
        for (first, second, reason, title) in cases {
            let repository = try LocalChatRepository(inMemory: true)
            let recorder = NativeTaskJobRecorder()
            let counter = NativeTaskEngineCounter()
            let harness = try lengthHarness(repository, recorder) { job in
                guard job.phase == "outline" else { return DocumentLengthFixture.reply(job, name: nil) }
                await counter.bump("plan")
                let seen = await counter.count("plan")
                return DocumentLengthFixture.plan(name: seen == 1 ? first : second)
            }
            try await harness.start()
            let reference = try await lengthSubmit(harness, title: nil, length: nil)
            try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "The document finishes for \(title)")
            let outlines = await recorder.all().filter { $0.phase == "outline" }
            try require(outlines.count == 2, "The plan was asked exactly twice: \(outlines.count)")
            try require(!DocumentLengthFixture.system(outlines[0]).contains(reason) && DocumentLengthFixture.system(outlines[1]).contains(reason),
                        "The second plan request says why: \(title)")
            let shown = try lengthShown(repository, reference)
            try require(shown.report.hasPrefix("# " + title + "\n") && shown.result == title && shown.work == title && shown.artifact == title,
                        "The finished title is \(title): \(shown.work)")
            try require(!shown.report.hasPrefix("# Write"), "The title never falls back to the start of the brief")
            await harness.stop()
        }
    }
}

private extension Data {
    func withPayloadOnly() throws -> Data {
        guard let object = try JSONSerialization.jsonObject(with: self) as? [String: Any], let payload = object["payload"] else { return self }
        return try JSONSerialization.data(withJSONObject: payload)
    }
}
