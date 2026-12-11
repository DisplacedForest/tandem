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

    var passed: Bool { problem == nil && !answers.isEmpty && answers.allSatisfy(\.right) }
}

struct NativeToolEvalCompactionReport: Codable, Equatable, Sendable {
    let model: String
    let host: String
    let compactions: Int
    let oneQuestion: Bool
    var runs: [NativeToolEvalCompactionRun] = []

    var markdown: String {
        var lines = ["# Summarize, then recall", "", "Model \(model) at \(host). \(compactions) summar\(compactions == 1 ? "y" : "ies") per run.", ""]
        lines.append("\(runs.filter(\.passed).count) of \(runs.count) runs answered every question right.")
        for run in runs {
            lines += ["", "## Run \(run.run): \(run.passed ? "pass" : "fail")"]
            if let problem = run.problem { lines.append("Problem: " + problem) }
            if let kept = run.kept { lines.append("Conversation kept in " + kept) }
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

    static let questions: [(String, [String])] = [
        ("What color did we settle on for the cover?", ["blue"]),
        ("What is the file name of the draft?", ["garden-book-draft-v3.md"]),
        ("Which month is the launch, and what day?", ["april", "18"]),
        ("What is still unfinished on the book, and who has it?", ["index", "marta"]),
    ]

    static func right(_ reply: String, wanted: [String]) -> Bool {
        let text = reply.lowercased()
        return wanted.allSatisfy { text.contains($0.lowercased()) }
    }

    static func refusal(_ arguments: [String]) -> String? {
        guard arguments.contains(flag) else { return nil }
        if let raw = NativeToolEval.value(compactionsFlag, in: arguments), !["1", "2"].contains(raw) {
            return "\(compactionsFlag) takes 1 or 2."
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

    static func once(_ index: Int, driver: NativeToolEvalLiveDriver, compactions: Int, oneQuestion: Bool, folder: URL) async -> NativeToolEvalCompactionRun {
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
        let store = NativeToolEvalRunner.makeStore(driver, evalCase: evalCase, repository: repository, capture: capture, sandbox: sandbox)
        defer { store.conversationTurnLoop?.cancel() }
        store.newConversation()
        guard let id = store.selectedID else {
            result.problem = "no conversation could be opened"
            return result
        }
        func done() -> NativeToolEvalCompactionRun {
            result.kept = NativeToolEvalKeptStore.keep(repository, case: caseID, run: index)?.path
            return result
        }
        var batches = [opening]
        if compactions == 2 { batches.append(later) }
        for batch in batches {
            for text in batch {
                guard await say(text, store: store, repository: repository, id: id, deadline: driver.turnDeadline) != nil else {
                    result.problem = "no finished reply to: " + text
                    return done()
                }
            }
            store.select(id)
            store.draft = NativeChatCompactor.command
            store.send()
            _ = await NativeToolEvalRunner.wait(driver.turnDeadline * 3) { !store.compactingChats.contains(id) }
            guard let saved = try? repository.chatCheckpoints()[id], result.summaries.last != saved.summary else {
                result.problem = "the conversation was not summarized"
                return done()
            }
            result.summaries.append(saved.summary)
        }
        let asked = oneQuestion ? [questions[(index - 1) % questions.count]] : questions
        for (question, wanted) in asked {
            guard let reply = await say(question, store: store, repository: repository, id: id, deadline: driver.turnDeadline) else {
                result.problem = "no finished reply to: " + question
                return done()
            }
            result.answers.append(NativeToolEvalCompactionAnswer(question: question, wanted: wanted, reply: reply, right: right(reply, wanted: wanted)))
        }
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
        var report = NativeToolEvalCompactionReport(model: driver.model, host: driver.endpointHost, compactions: compactions, oneQuestion: oneQuestion)
        for index in 1...max(runs, 1) {
            let result = await once(index, driver: driver, compactions: compactions, oneQuestion: oneQuestion, folder: folder)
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
