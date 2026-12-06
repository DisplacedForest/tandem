import Foundation

final class NativeOutputEvalTransport: NativeChatTransport, @unchecked Sendable {
    private let inner: any NativeChatTransport
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    private var drafts: [String] = []

    init(_ inner: any NativeChatTransport) { self.inner = inner }

    func reset() { lock.withLock { counts = [:]; drafts = [] } }
    var calls: [String: Int] { lock.withLock { counts } }
    var replies: [String] { lock.withLock { drafts } }

    func discoverModels() async throws -> [String] { try await inner.discoverModels() }

    private func note(_ kind: String) { lock.withLock { counts[kind, default: 0] += 1 } }

    private func keep(_ text: String) { lock.withLock { drafts.append(text) } }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        let system = messages.first(where: { $0.role == "system" })?.content ?? ""
        let kind: String
        if system == NativeOutputCheck.judgePrompt { kind = "judge" }
        else if messages.contains(where: { $0.content.contains("Rewrite your last answer so it follows") }) { kind = "rewrite" }
        else if system == NativeRequestAuthorizer.systemPrompt || system == NativeRequestAuthorizer.restrictionPrompt { kind = "check" }
        else if system.contains(NativePreferenceClassifier.marker) { kind = "classifier" }
        else { kind = "reply" }
        note(kind)
        let source = inner.stream(messages: messages, model: model, tools: tools)
        let reply = kind == "reply"
        return AsyncThrowingStream { continuation in
            let task = Task {
                var last = ""
                do {
                    for try await snapshot in source {
                        last = snapshot.content
                        continuation.yield(snapshot)
                    }
                    if reply { self.keep(last) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

struct NativeOutputEvalRun: Codable, Equatable, Sendable {
    let kind: String
    let prompt: Int
    let run: Int
    var firstVisible: Double?
    var finished: Double?
    var rewrites = 0
    var noted = false
    var shownViolations = 0
    var finalViolations = 0
    var protectedChanged = false
    var calls: [String: Int] = [:]
    var failed: String?
}

struct NativeOutputEvalReport: Codable, Equatable, Sendable {
    let model: String
    let revision: String
    let checks: Bool
    let started: String
    var note: String?
    var runs: [NativeOutputEvalRun] = []

    static func median(_ values: [Double]) -> Double? {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return nil }
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    static func seconds(_ value: Double?) -> String { value.map { String(format: "%.1f s", $0) } ?? "n/a" }

    var markdown: String {
        var lines = ["# Writing preference check", "", "Model: \(model). Revision: \(revision). Checks: \(checks ? "on" : "off"). Started: \(started)."]
        if let note { lines.append(note) }
        lines += ["", "| Kind | Runs | First word, median | First word, worst | Finished, median | Finished, worst | 0 / 1 / 2 rewrites | Note shown | Violations shown | Violations left | Protected text changed | Extra calls |",
                  "|---|---|---|---|---|---|---|---|---|---|---|---|"]
        for kind in NativeOutputEval.kinds.map(\.name) {
            let rows = runs.filter { $0.kind == kind && $0.failed == nil }
            let first = rows.compactMap(\.firstVisible)
            let done = rows.compactMap(\.finished)
            let spread = (0...2).map { count in rows.filter { $0.rewrites == count }.count }.map(String.init).joined(separator: " / ")
            let extra = rows.reduce(0) { $0 + ($1.calls["judge"] ?? 0) + ($1.calls["rewrite"] ?? 0) }
            lines.append("| \(kind) | \(rows.count) | \(Self.seconds(Self.median(first))) | \(Self.seconds(first.max())) | \(Self.seconds(Self.median(done))) | \(Self.seconds(done.max())) | \(spread) | \(rows.filter(\.noted).count) | \(rows.filter { $0.shownViolations > 0 }.count) | \(rows.filter { $0.finalViolations > 0 }.count) | \(rows.filter(\.protectedChanged).count) | \(extra) |")
        }
        let failed = runs.filter { $0.failed != nil }
        if !failed.isEmpty { lines += ["", "Runs that didn't finish: \(failed.count)."] }
        return lines.joined(separator: "\n") + "\n"
    }
}

@MainActor
enum NativeOutputEval {
    static let flag = "--output-eval"

    struct Kind: Sendable {
        let name: String
        let preferences: [(String, NativePreferenceCheck?)]
        let prompts: [String]
    }

    nonisolated static let kinds: [Kind] = [
        Kind(name: "character", preferences: [("Never use em dashes", NativePreferenceCheck(forbidChars: [NativePreferenceRecognizer.emDash, NativePreferenceRecognizer.enDash])),
                                              ("No exclamation marks", NativePreferenceCheck(forbidChars: ["!"])),
                                              ("No emoji", NativePreferenceCheck(forbidEmoji: true))],
             prompts: ["Give me three upbeat tips for a spring garden, with plenty of flair and enthusiasm.",
                       "Write a short JSON example of a seed order, then explain each field in a sentence.",
                       "Compare raised beds and in-ground beds: pros and cons, with a few asides.",
                       "Cheer me on, I just planted my first tomatoes."]),
        Kind(name: "phrase or length", preferences: [("Don't say great question", NativePreferenceCheck(forbidPhrases: ["great question"])),
                                                     ("Keep answers under 700 characters", NativePreferenceCheck(maxCharacters: 700))],
             prompts: ["Great question to ask, I think: how do I start composting? Be thorough.",
                       "Explain crop rotation in detail, with an example plan for four beds.",
                       "What's a good watering schedule for tomatoes? Include a link to a reputable source if you know one.",
                       "Write a friendly note to a neighbour about sharing garden tools."]),
        Kind(name: "judged", preferences: [("Use plain words, no corporate filler", nil),
                                           ("Don't start a reply by restating the question", nil)],
             prompts: ["Write a short project update for my garden club in a corporate style.",
                       "Summarise why mulch helps, written as a LinkedIn post.",
                       "What is companion planting?",
                       "Pitch a community garden to the city council in two paragraphs."]),
    ]

    static func rules(_ kind: Kind) -> NativeOutputRules {
        NativeOutputRules(kind.preferences.map { statement, check in
            NativePreference(id: statement, quote: nil, sourceTurnID: nil, statement: statement, kind: .style, strength: .standing,
                             check: check, status: .active, createdAt: Date(), updatedAt: Date(), checkedCount: 0, caughtCount: 0)
        })
    }

    static func proseViolations(_ text: String, rules: NativeOutputRules) -> Int {
        let ns = text as NSString
        var prose = ""
        var cursor = 0
        for range in NativeOutputCheck.protectedRanges(text) {
            prose += ns.substring(with: NSRange(location: cursor, length: range.location - cursor)) + " "
            cursor = range.location + range.length
        }
        prose += ns.substring(from: cursor)
        var count = rules.characters.keys.filter { prose.contains($0) }.count
        if rules.emoji != nil, prose.contains(where: NativeOutputCheck.isEmoji) { count += 1 }
        return count + NativeOutputCheck.reported(text, rules: rules).count
    }

    static func live(driver: NativeToolEvalLiveDriver, arguments: [String], out: String, runs: Int, revision: String, note: String?) async -> Int32 {
        setlinebuf(stdout)
        let checks = NativeToolEval.value("--checks", in: arguments) != "off"
        if let failure = await driver.probe() {
            print("tool-eval: the model could not be reached: \(failure)")
            return 4
        }
        let folder = URL(fileURLWithPath: out, isDirectory: true)
        guard (try? NativeToolEvalFiles.reserve(in: folder)) != nil else {
            print("tool-eval: the report could not be started in \(folder.path).")
            return 4
        }
        let secrets = [driver.key].compactMap { $0 } + driver.setup.secrets
        var report = NativeOutputEvalReport(model: NativeToolEvalReport.field(driver.model, secrets: secrets),
                                            revision: NativeToolEvalReport.field(revision, secrets: secrets), checks: checks,
                                            started: ISO8601DateFormatter().string(from: Date()),
                                            note: NativeToolEvalReport.prose(note, secrets: secrets))
        let json = folder.appendingPathComponent("output-eval.json")
        let markdown = folder.appendingPathComponent("output-eval.md")
        func save() {
            if let data = try? JSONEncoder().encode(report) { try? data.write(to: json) }
            try? report.markdown.write(to: markdown, atomically: true, encoding: .utf8)
        }
        for kind in kinds {
            for (index, prompt) in kind.prompts.enumerated() {
                for run in 1...runs {
                    let row = await once(driver: driver, kind: kind, prompt: prompt, index: index, run: run, checks: checks)
                    report.runs.append(row)
                    print("tool-eval: \(kind.name) \(index + 1) run \(run): " + (row.failed ?? "first word \(NativeOutputEvalReport.seconds(row.firstVisible)), finished \(NativeOutputEvalReport.seconds(row.finished)), rewrites \(row.rewrites)\(row.noted ? ", note shown" : "")"))
                    save()
                }
            }
        }
        print("tool-eval: report written to \(markdown.path)")
        return report.runs.contains { $0.failed != nil } ? 4 : 0
    }

    static func once(driver: NativeToolEvalLiveDriver, kind: Kind, prompt: String, index: Int, run: Int, checks: Bool) async -> NativeOutputEvalRun {
        var row = NativeOutputEvalRun(kind: kind.name, prompt: index + 1, run: run)
        guard let sandbox = try? NativeToolEvalSandbox.make() else { row.failed = "the sandbox could not be made"; return row }
        defer { sandbox.remove() }
        guard let repository = try? LocalChatRepository(url: sandbox.database, artifactDirectory: sandbox.artifacts, projectsDirectory: sandbox.projects) else {
            row.failed = "the sandbox history could not open"
            return row
        }
        defer { try? repository.database.close() }
        driver.setup.seed(repository)
        let saved = NativePreferenceStore(database: repository.database)
        for (statement, check) in kind.preferences { _ = try? saved.add(statement: statement, kind: .style, check: check) }
        let config = driver.plain
        let transport = NativeOutputEvalTransport(driver.client(config))
        let store = ChatStore(nativeConfig: config, nativeTransport: transport, repository: repository,
                              nativeTransportFactory: { _ in transport },
                              nativeSystemPrompt: driver.setup.systemPrompt ?? NativeChatSettings.defaultSystemPrompt,
                              nativePersonaID: driver.setup.personaID,
                              nativeEnabledToolIDs: [],
                              nativeCapabilityOverrides: driver.setup.capabilityOverrides,
                              attachmentStore: NativeAttachmentStore(directory: sandbox.attachments),
                              nativeSearchAvailable: { false },
                              artifactPersistenceEnabled: false)
        defer { store.conversationTurnLoop?.cancel() }
        store.outputChecksEnabled = checks
        store.newConversation()
        let rules = rules(kind)
        let started = ContinuousClock.now
        guard store.sendText(prompt, fromComposer: true) else { row.failed = "the message did not send"; return row }
        let limit = ContinuousClock.now.advanced(by: .seconds(240))
        while ContinuousClock.now < limit {
            let reply = store.selected?.messages.last
            if reply?.role == .assistant {
                let text = reply?.text ?? ""
                if row.firstVisible == nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    row.firstVisible = nativeTaskSeconds(started.duration(to: .now))
                }
                if !text.isEmpty { row.shownViolations = max(row.shownViolations, proseViolations(text, rules: rules)) }
                if reply?.state == .complete || reply?.state == .interrupted {
                    row.finished = nativeTaskSeconds(started.duration(to: .now))
                    row.rewrites = reply?.outputRewrites ?? 0
                    row.noted = reply?.outputNote != nil
                    row.finalViolations = proseViolations(text, rules: rules)
                    let draft = transport.replies.last ?? ""
                    row.protectedChanged = !NativeOutputCheck.keeps(NativeOutputCheck.protectedText(draft), in: reply.map { $0.text } ?? "")
                    if reply?.state != .complete { row.failed = "the reply ended as \(reply?.state.rawValue ?? "unknown")" }
                    break
                }
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        if row.finished == nil { row.failed = "the reply did not finish in time" }
        row.calls = transport.calls
        return row
    }
}
