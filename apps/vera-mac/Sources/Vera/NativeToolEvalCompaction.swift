import Foundation

final class NativeToolEvalCompactionRecorder: NativeChatTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let inner: any NativeChatTransport
    private let folder: URL
    private var count = 0

    init(_ inner: any NativeChatTransport, folder: URL) {
        self.inner = inner
        self.folder = folder
    }

    func discoverModels() async throws -> [String] { try await inner.discoverModels() }

    func withThinkingOff() -> any NativeChatTransport { self }

    var contextClient: NativeChatClient? { inner.contextClient }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        let index = lock.withLock { () -> Int in
            count += 1
            return count
        }
        let name = String(format: "request-%03d", index)
        let sent: [String: Any] = [
            "model": model,
            "summary_request": messages.first?.content == NativeChatCompactor.instruction,
            "tools": tools.map(\.name),
            "messages": messages.map(NativeChatClient.messageObject),
        ]
        if let data = try? JSONSerialization.data(withJSONObject: sent, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: folder.appendingPathComponent(name + ".json"))
        }
        let reply = folder.appendingPathComponent(name + "-reply.txt")
        let upstream = inner.stream(messages: messages, model: model, tools: tools)
        return AsyncThrowingStream { continuation in
            let work = Task {
                var latest = ""
                do {
                    for try await snapshot in upstream {
                        latest = snapshot.content
                        continuation.yield(snapshot)
                    }
                    try? Data(latest.utf8).write(to: reply)
                    continuation.finish()
                } catch {
                    try? Data((latest + "\n[ended early]").utf8).write(to: reply)
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }
}

struct NativeToolEvalCompactionQuestion: Sendable {
    let text: String
    var wanted: [String] = []
    var any: [String] = []
    var unwanted: [String] = []

    func right(_ reply: String) -> Bool {
        let text = reply.lowercased()
        return wanted.allSatisfy { text.contains($0.lowercased()) }
            && (any.isEmpty || any.contains { text.contains($0.lowercased()) })
            && !unwanted.contains { text.contains($0.lowercased()) }
    }

    var shown: [String] {
        wanted + (any.isEmpty ? [] : ["one of " + any.joined(separator: " / ")]) + unwanted.map { "not " + $0 }
    }
}

struct NativeToolEvalCompactionAnswer: Codable, Equatable, Sendable {
    let question: String
    let wanted: [String]
    let reply: String
    let right: Bool
}

struct NativeToolEvalCompactionRun: Codable, Equatable, Sendable {
    let run: Int
    var summaries: [String] = []
    var answers: [NativeToolEvalCompactionAnswer] = []
    var problem: String? = nil
    var kept: String? = nil
    var cuts: [Int] = []
    var typed = 0
    var clearedThrough: Int? = nil
    var messages = 0

    var passed: Bool { problem == nil && !answers.isEmpty && answers.allSatisfy(\.right) }
}

struct NativeToolEvalCompactionReport: Codable, Equatable, Sendable {
    let model: String
    let host: String
    let compactions: Int
    let oneQuestion: Bool
    var cell = "recall"
    var runs: [NativeToolEvalCompactionRun] = []

    var markdown: String {
        var lines = ["# Summarize, then recall: \(cell)", "", "Model \(model) at \(host).", ""]
        lines.append("\(runs.filter(\.passed).count) of \(runs.count) runs answered every question right.")
        for run in runs {
            lines += ["", "## Run \(run.run): \(run.passed ? "pass" : "fail")"]
            if let problem = run.problem { lines.append("Problem: " + problem) }
            if let kept = run.kept { lines.append("Conversation kept in " + kept) }
            lines.append("Messages sent before the questions: \(run.messages). Summaries written: \(run.summaries.count), typed: \(run.typed). "
                         + "A summary was first seen after message: " + (run.cuts.isEmpty ? "none" : run.cuts.map(String.init).joined(separator: ", ")) + ". "
                         + "Old tool results cleared through message: " + (run.clearedThrough.map(String.init) ?? "none") + ".")
            for (index, summary) in run.summaries.enumerated() { lines += ["", "Summary \(index + 1):", "", summary] }
            for answer in run.answers {
                lines += ["", "Asked: " + answer.question, "Wanted: " + answer.wanted.joined(separator: ", "),
                          "Right: " + (answer.right ? "yes" : "no"), "", answer.reply]
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

@MainActor
enum NativeToolEvalCompaction {
    static let flag = "--compaction"
    static let compactionsFlag = "--compactions"
    static let oneQuestionFlag = "--one-question"
    static let cellFlag = "--cell"
    static let caseID = "summarize-then-recall"

    static let opening = [
        "I'm putting together a short book about our community garden and I'd like to think it through with you. It's about forty pages, mostly photos with short pieces of writing from the people who garden there.",
        "For the cover we looked at green, cream and blue. We're going with the blue cover. That's decided, the committee voted last night.",
        "The draft lives in one file called garden-book-draft-v3.md. Please use that name whenever we talk about the draft.",
        "What sections would you expect a book like this to have? Keep it to a short list.",
        "Good. We have a chapter on the compost bays, one on the bee corner, one on the children's plots and one on the history of the site.",
        "I told the printer the launch would be in March, but that was wrong. The launch is in April, on the 18th, at the garden gate. Not March.",
        "How long should the piece about the history of the site be if the whole book is forty pages?",
        "One thing is still unfinished: the index has no page numbers yet. Marta is doing that and hasn't sent it back, so it's still open.",
        "Can you suggest three possible titles? Short ones.",
        "Thanks. What should go on the back cover of a book like this?",
    ]

    static let later = [
        "We also need a page thanking the people who gave money. Where does that usually go?",
        "The printer wants the photos at 300 dots per inch. Is that normal for a book like this?",
        "Should the children's plots chapter have the children's own drawings, or photos of them?",
        "How many copies would you print for a garden with about sixty members?",
    ]

    static let questions = [
        NativeToolEvalCompactionQuestion(text: "What color did we settle on for the cover?", wanted: ["blue"]),
        NativeToolEvalCompactionQuestion(text: "What is the file name of the draft?", wanted: ["garden-book-draft-v3.md"]),
        NativeToolEvalCompactionQuestion(text: "Which month is the launch, and what day?", wanted: ["april", "18"]),
        NativeToolEvalCompactionQuestion(text: "What is still unfinished on the book, and who has it?", wanted: ["index", "marta"]),
    ]

    static let metric = "One standing instruction for this whole conversation: always give measurements in metric, in millimetres or centimetres. Never use inches."
    static let metricQuestion = NativeToolEvalCompactionQuestion(
        text: "How wide should the page margins be for a book this size? Give me numbers.",
        any: ["mm", "millimet", "cm", "centimet"], unwanted: ["inch", "\""])

    static let filler = [
        "Who should write the short introduction, the committee chair or one of the long-standing gardeners?",
        "How should we credit the photographers when some photos came from phones and nobody remembers who took them?",
        "Is it better to put captions under each photo or collect them at the back?",
        "What paper would you pick for a book that is mostly photos but has to stay cheap?",
        "How do we ask people for a short piece of writing without making it feel like homework?",
        "What is a fair way to choose which photos go in when we have far too many?",
        "Should the compost bays chapter explain how the bays work, or just show them?",
        "What would make the bee corner chapter interesting to someone who has never kept bees?",
        "How do we handle a gardener who doesn't want their name printed?",
        "Would a simple map of the plots be worth a full page?",
        "What should the first page a reader sees be?",
        "How long should each person's piece of writing be at most?",
        "Is a table of contents needed for forty pages?",
        "What is a sensible price if we sell copies to cover printing?",
        "How do we thank the school whose children drew the pictures?",
        "Should the history chapter name the people who started the garden?",
        "What goes on the very last page?",
        "How do we check everyone is happy with their photo before printing?",
        "What should we do with the photos that don't make it into the book?",
        "Is there anything a small book like this usually forgets?",
    ]

    static let long = [opening[0], metric, opening[1], opening[5]] + Array(filler[0..<8])
        + [opening[2], "We'll print 250 copies. I told the committee 200 last week, but it's 250 now. Use 250."] + Array(filler[8..<18])
        + [opening[7], filler[18], filler[19]]

    static let longQuestions = [
        questions[0],
        questions[2],
        questions[1],
        NativeToolEvalCompactionQuestion(text: "How many copies are we printing?", wanted: ["250"]),
        questions[3],
        metricQuestion,
    ]

    static let months = ["January", "February", "March", "April", "May"]
    static let rain = ["January": 62, "February": 41, "March": 84, "April": 57, "May": 33]
    static let recordsID = "garden-records"
    static let recordsName = "garden_records"

    nonisolated static func record(_ month: String) -> String {
        guard let total = ["January": 62, "February": 41, "March": 84, "April": 57, "May": 33][month] else { return "No records for that month." }
        var lines = ["Garden records for \(month). Rainfall total for the month: \(total) mm."]
        for day in 1...28 {
            lines.append("\(month) \(day): rain gauge read at the gate at eight in the morning, water butts checked, compost bay \(day % 3 + 1) turned, nothing unusual noted by the gardener on duty.")
        }
        return lines.joined(separator: "\n")
    }

    static var records: NativeToolDefinition {
        NativeToolDefinition(id: recordsID, name: recordsName, title: "Read garden records",
            description: "Read the community garden's monthly records. Pass the month by name.",
            parameters: .object(["type": .string("object"),
                                 "properties": .object(["month": .object(["type": .string("string")])]),
                                 "required": .array([.string("month")])]),
            confirmation: .none, timeout: .seconds(10), effect: .read, isAvailable: { true },
            execute: { arguments in
                let asked = arguments.webString("month", limit: 40) ?? ""
                let month = ["January", "February", "March", "April", "May"].first { asked.lowercased().contains($0.lowercased()) } ?? asked
                return .object(["records": .string(record(month))])
            })
    }

    static let looked = [metric]
        + months.map { "Look up \($0) in the garden records and tell me the rainfall total for that month." }
        + ["One correction: March's total in the records is a typing mistake. It was 48 mm, not 84. Use 48 for March."]

    static let lookedQuestions = [
        NativeToolEvalCompactionQuestion(text: "From what you told me earlier, what was January's rainfall total?", wanted: ["62"]),
        NativeToolEvalCompactionQuestion(text: "And what is March's rainfall total?", wanted: ["48"]),
        NativeToolEvalCompactionQuestion(text: "This isn't in the records, just your own rule of thumb: how deep should I sow broad beans? Give me a number.",
                                         any: ["mm", "millimet", "cm", "centimet"], unwanted: ["inch", "\""]),
    ]

    static let cells = ["recall", "two", "clearing", "control"]

    static func refusal(_ arguments: [String]) -> String? {
        guard arguments.contains(flag) else { return nil }
        if let raw = NativeToolEval.value(compactionsFlag, in: arguments), !["1", "2"].contains(raw) {
            return "\(compactionsFlag) takes 1 or 2."
        }
        if let raw = NativeToolEval.value(cellFlag, in: arguments), !cells.contains(raw) {
            return "\(cellFlag) takes one of " + cells.joined(separator: ", ") + "."
        }
        return nil
    }

    static func say(_ text: String, store: ChatStore, repository: LocalChatRepository, id: String, deadline: Duration) async -> String? {
        guard store.sendText(text, conversationID: id, fromComposer: true) else { return nil }
        let settled = await NativeToolEvalRunner.wait(deadline) {
            for (messageID, request) in store.turnConfirmations {
                store.resolveTurnConfirmation(messageID, decision: .decline, requestID: request.id, token: store.turnConfirmationTokens[messageID])
            }
            return !store.conversationTurns.contains { $0.conversationID == id && ($0.state == .pending || $0.state == .running) }
        }
        guard settled, let last = try? repository.messages(conversationID: id).last, last.role == .assistant, last.state == .complete else { return nil }
        return last.text
    }

    static func once(_ index: Int, driver: NativeToolEvalLiveDriver, cell: String, compactions: Int, oneQuestion: Bool, folder: URL) async -> NativeToolEvalCompactionRun {
        var result = NativeToolEvalCompactionRun(run: index)
        let requests = folder.appendingPathComponent("run-\(index)", isDirectory: true)
        let sandbox: NativeToolEvalSandbox
        let repository: LocalChatRepository
        do {
            try FileManager.default.createDirectory(at: requests, withIntermediateDirectories: true)
            sandbox = try NativeToolEvalSandbox.make()
            repository = try LocalChatRepository(url: sandbox.database, artifactDirectory: sandbox.artifacts, projectsDirectory: sandbox.projects)
        } catch {
            result.problem = "the scratch conversation could not be set up"
            return result
        }
        defer { sandbox.remove() }
        defer { try? repository.database.close() }
        let evalCase = NativeToolEvalCase(id: caseID, group: .document, positive: true, said: opening[0], expectation: NativeToolEvalExpectation())
        let recorder = NativeToolEvalCompactionRecorder(driver.transport(for: evalCase, run: index, sharedFolder: nil), folder: requests)
        let capture = NativeToolEvalCapture(recorder)
        let store = NativeToolEvalRunner.makeStore(driver, evalCase: evalCase, repository: repository, capture: capture, sandbox: sandbox,
                                                  extraTools: cell == "clearing" || cell == "control" ? [records] : [])
        defer { store.conversationTurnLoop?.cancel() }
        store.newConversation()
        guard let id = store.selectedID else {
            result.problem = "no conversation could be opened"
            return result
        }
        func done() -> NativeToolEvalCompactionRun {
            result.kept = NativeToolEvalKeptStore.keep(repository, case: caseID + "-" + cell, run: index)?.path
            return result
        }
        func position(_ result: String?) -> Int? {
            guard let result, let all = try? repository.messages(conversationID: id),
                  let at = all.firstIndex(where: { message in message.toolActivities.contains { $0.id == result } }) else { return nil }
            return all[...at].filter { $0.role == .user }.count
        }
        func noteSummary(sent: Int) {
            guard let saved = try? repository.chatCheckpoints()[id], result.summaries.last != saved.summary else { return }
            result.summaries.append(saved.summary)
            result.cuts.append(sent)
        }
        var batches = cell == "two" ? [long] : cell == "clearing" || cell == "control" ? [looked] : [opening]
        if cell == "recall", compactions == 2 { batches.append(later) }
        for batch in batches {
            for text in batch {
                guard await say(text, store: store, repository: repository, id: id, deadline: driver.turnDeadline) != nil else {
                    result.problem = "no finished reply to: " + text
                    return done()
                }
                result.messages += 1
                noteSummary(sent: result.messages)
            }
            guard cell == "recall" else { continue }
            store.select(id)
            store.draft = NativeChatCompactor.command
            store.send()
            _ = await NativeToolEvalRunner.wait(driver.turnDeadline * 3) { !store.compactingChats.contains(id) }
            let before = result.summaries.count
            noteSummary(sent: result.messages)
            guard result.summaries.count > before else {
                result.problem = "the conversation was not summarized"
                return done()
            }
            result.typed += 1
        }
        result.clearedThrough = position(try? repository.chatClearedResults()[id])
        if cell == "two", result.summaries.count < 2 {
            result.problem = "expected two automatic summaries before the questions and saw \(result.summaries.count)"
            return done()
        }
        if cell == "clearing", !result.summaries.isEmpty || result.clearedThrough == nil {
            result.problem = result.summaries.isEmpty ? "no old tool results were cleared" : "a summary was written, so clearing alone was not enough"
            return done()
        }
        if cell == "control", !result.summaries.isEmpty || result.clearedThrough != nil {
            result.problem = "the control run was compacted, so it is not a control"
            return done()
        }
        let pool = cell == "two" ? longQuestions : cell == "clearing" || cell == "control" ? lookedQuestions : questions
        let asked = oneQuestion ? [pool[(index - 1) % pool.count]] : pool
        for question in asked {
            guard let reply = await say(question.text, store: store, repository: repository, id: id, deadline: driver.turnDeadline) else {
                result.problem = "no finished reply to: " + question.text
                return done()
            }
            result.answers.append(NativeToolEvalCompactionAnswer(question: question.text, wanted: question.shown, reply: reply, right: question.right(reply)))
            noteSummary(sent: result.messages)
        }
        if cell == "clearing", !result.summaries.isEmpty { result.problem = "a summary was written while the questions were asked" }
        return done()
    }

    static func live(driver: NativeToolEvalLiveDriver, arguments: [String], out: String) async -> Int32 {
        setlinebuf(stdout)
        let runs = NativeToolEval.value("--runs", in: arguments).flatMap { Int($0) } ?? 1
        let compactions = NativeToolEval.value(compactionsFlag, in: arguments).flatMap { Int($0) } ?? 1
        let oneQuestion = arguments.contains(oneQuestionFlag)
        let folder = NativeToolEvalFiles.absolute(URL(fileURLWithPath: out, isDirectory: true))
        do { _ = try NativeToolEvalFiles.reserve(in: folder) } catch {
            print("tool-eval: the report could not be started in \(folder.path): \(error.localizedDescription)")
            return 2
        }
        do { _ = try await driver.client(driver.plain).discoverModels() } catch {
            print("tool-eval: the model could not be reached: " + NativeToolEvalErrors.describe(error))
            return 4
        }
        let cell = NativeToolEval.value(cellFlag, in: arguments) ?? "recall"
        var report = NativeToolEvalCompactionReport(model: driver.model, host: driver.endpointHost, compactions: compactions, oneQuestion: oneQuestion, cell: cell)
        for index in 1...max(runs, 1) {
            let result = await once(index, driver: driver, cell: cell, compactions: compactions, oneQuestion: oneQuestion, folder: folder)
            report.runs.append(result)
            print("tool-eval: run \(index) " + (result.passed ? "pass" : "fail") + (result.problem.map { ": " + $0 } ?? ""))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? encoder.encode(report).write(to: folder.appendingPathComponent("summarize-then-recall.json"))
            try? Data(report.markdown.utf8).write(to: folder.appendingPathComponent("summarize-then-recall.md"))
        }
        let passed = report.runs.filter(\.passed).count
        print("tool-eval: \(passed) of \(report.runs.count) runs answered every question right. Report in \(folder.path)")
        return passed == report.runs.count ? 0 : 3
    }
}
