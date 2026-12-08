import Foundation

enum NativeToolEvalArrival: String, Codable, CaseIterable, Sendable {
    case quiet, during, between

    var shown: String {
        switch self {
        case .quiet: return "nothing else running"
        case .during: return "a work request was running"
        case .between: return "a work request had just ended"
        }
    }
}

struct NativeToolEvalWaitSample: Codable, Equatable, Sendable {
    let level: Int
    var arrival: NativeToolEvalArrival
    let question: Int
    var firstWord: Double? = nil
    var complete: Double? = nil
    var requests = 0
    var sideRequests = 0
    var preferenceChecks = 0
    var running = 0
    var busyAtSend = false
    var handedOff = false
    var problem: String? = nil

    var counted: Bool { firstWord != nil && complete != nil && !handedOff && problem == nil }
}

struct NativeToolEvalWaitFigures: Codable, Equatable, Sendable {
    let samples: Int
    let median: Double
    let worst: Double

    static func of(_ values: [Double]) -> NativeToolEvalWaitFigures? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        let median = sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
        return NativeToolEvalWaitFigures(samples: sorted.count, median: median, worst: sorted[sorted.count - 1])
    }
}

struct NativeToolEvalWaitWork: Codable, Equatable, Sendable {
    let level: Int
    var started = 0
    var finished = 0
    var failed = 0
    var unfinished = 0
    var retries = 0
    var automaticRetries = 0
    var gaveUp = 0
    var declined = 0
    var turnsAlone = 0
    var aloneSeconds = 0.0
    var turnsSampled = 0
    var sampledSeconds = 0.0
    var longestGap = 0.0
    var aloneFinished = false
    var rounds = 0
    var problem: String? = nil
    var aloneWindow: Double? = nil
    var aloneStarted: Int? = nil
    var aloneLoaded: Bool? = nil
    var aloneFullSeconds: Double? = nil

    static func rate(_ turns: Int, _ seconds: Double) -> String {
        guard seconds > 0 else { return "not measured" }
        return String(format: "%.1f a minute", Double(turns) * 60 / seconds)
    }

    var aloneRate: String { aloneLoaded == false ? "not measured" : Self.rate(turnsAlone, aloneSeconds) }

    var fullLoad: String {
        guard let aloneFullSeconds else { return "not recorded" }
        return String(format: "%.0f s of %.0f s", aloneFullSeconds, aloneSeconds)
    }
}

struct NativeToolEvalWindowReading: Equatable, Sendable {
    let seconds: Double
    let turns: Int
    let started: Int
    let held: Bool
    let fullSeconds: Double
}

struct NativeToolEvalCheckpoint {
    private(set) var failed = false

    mutating func keep(_ write: () throws -> Void) -> String? {
        do {
            try write()
            return nil
        } catch {
            defer { failed = true }
            return failed ? nil : error.localizedDescription
        }
    }
}

@MainActor
struct NativeToolEvalWindowProbe {
    var settles: [Double]

    func unsettled(at moment: Double) -> Int { settles.filter { $0 > moment }.count }

    static func replace(_ probe: inout NativeToolEvalWindowProbe, clock: NativeToolEvalSetClock,
                        observe: (Int) async -> Void) async -> NativeToolEvalReplacement {
        clock.advance(1)
        probe.settles.append(clock.now + 100)
        await observe(probe.unsettled(at: clock.now))
        while clock.now < 108 {
            clock.advance(1)
            await observe(probe.unsettled(at: clock.now))
        }
        return .started
    }
}

enum NativeToolEvalReplacement: Equatable, Sendable {
    case started
    case cutOff
    case failed
}

struct NativeToolEvalWaitRow: Codable, Equatable, Sendable {
    let level: Int
    let arrival: NativeToolEvalArrival?
    let firstWord: NativeToolEvalWaitFigures?
    let complete: NativeToolEvalWaitFigures?
}

struct NativeToolEvalWaitReport: Codable, Equatable, Sendable {
    static let barMedian = 3.0
    static let barWorst = 10.0
    static let barLevel = 1
    static let levels = [0, 1, 3]
    static let timerLimit = 0.025

    var schema = 1
    let model: String
    let host: String
    let revision: String
    let started: String
    let needed: Int
    var note: String? = nil
    var timerLate: Double? = nil
    let samples: [NativeToolEvalWaitSample]
    let work: [NativeToolEvalWaitWork]
    var levelsDone: [Int]? = nil

    var attemptedLevels: [Int] { Self.levels.filter { (levelsDone ?? Self.levels).contains($0) } }

    var partial: Bool { attemptedLevels != Self.levels }

    func measured(_ level: Int) -> Bool { attemptedLevels.contains(level) && !counted(level).isEmpty }

    static func running(_ level: Int) -> String { "with \(load(level)) running" }

    static func listed(_ items: [String]) -> String {
        guard let last = items.last else { return "nothing" }
        return items.count == 1 ? last : items.dropLast().joined(separator: ", ") + " and " + last
    }

    var partialLine: String? {
        guard partial else { return nil }
        let measuredNames = attemptedLevels.filter(measured).map(Self.load)
        let failed = attemptedLevels.filter { !measured($0) }
        let left = Self.levels.filter { !attemptedLevels.contains($0) }.map(Self.load)
        var line = "Partial: " + Self.listed(measuredNames) + " measured so far, " + Self.listed(left) + " still to run."
        if !failed.isEmpty { line += " Nothing could be measured " + Self.listed(failed.map(Self.running)) + "." }
        let unloaded = attemptedLevels.filter { level in measured(level) && work.contains { $0.level == level && $0.aloneLoaded == false } }
        if !unloaded.isEmpty { line += " The no-chat window lost its load " + Self.listed(unloaded.map(Self.running)) + ", so it has no rate." }
        return line
    }

    func counted(_ level: Int, _ arrival: NativeToolEvalArrival? = nil) -> [NativeToolEvalWaitSample] {
        samples.filter { $0.level == level && $0.counted && (arrival == nil || $0.arrival == arrival) }
    }

    func row(_ level: Int, _ arrival: NativeToolEvalArrival? = nil) -> NativeToolEvalWaitRow {
        let kept = counted(level, arrival)
        return NativeToolEvalWaitRow(level: level, arrival: arrival, firstWord: NativeToolEvalWaitFigures.of(kept.compactMap(\.firstWord)),
                                     complete: NativeToolEvalWaitFigures.of(kept.compactMap(\.complete)))
    }

    var rows: [NativeToolEvalWaitRow] {
        attemptedLevels.flatMap { level -> [NativeToolEvalWaitRow] in
            level == 0 ? [row(level)] : [row(level), row(level, .during), row(level, .between)]
        }
    }

    var timersHeld: Bool { (timerLate ?? 0) <= Self.timerLimit }

    var complete: Bool {
        !partial && timersHeld && Self.levels.allSatisfy { level in
            guard counted(level).count >= needed else { return false }
            return level == 0 || (counted(level, .during).count >= needed && counted(level, .between).count >= needed)
        }
    }

    var barMet: Bool? {
        guard timersHeld, attemptedLevels.contains(Self.barLevel) else { return nil }
        guard let figures = row(Self.barLevel).firstWord, counted(Self.barLevel, .during).count >= needed,
              counted(Self.barLevel, .between).count >= needed else { return nil }
        return figures.median <= Self.barMedian && figures.worst <= Self.barWorst
    }

    var exitStatus: Int32 {
        guard complete, let barMet else { return 4 }
        return barMet ? 0 : 1
    }

    static func seconds(_ value: Double?) -> String {
        value.map { String(format: "%.2f s", $0) } ?? "none"
    }

    static func span(_ seconds: Double) -> String {
        if seconds >= 60, seconds.truncatingRemainder(dividingBy: 60) == 0 { return "\(Int(seconds / 60)) minute" }
        return String(format: "%g second", seconds)
    }

    static func load(_ level: Int) -> String {
        switch level {
        case 0: return "no work"
        case 1: return "one piece of work"
        default: return "\(level) pieces of work"
        }
    }

    var verdict: String {
        let bar = "first word within \(Int(Self.barMedian)) seconds at the median and \(Int(Self.barWorst)) seconds worst case with one piece of work running"
        guard timersHeld else {
            return "Not a scored run: short waits on this Mac were running \(Int(((timerLate ?? 0) * 1000).rounded())) ms late, so its timing can't be trusted. The bar (\(bar)) is not judged."
        }
        guard attemptedLevels.contains(Self.barLevel) else { return "The bar (\(bar)) is judged once \(Self.load(Self.barLevel)) has been measured." }
        if partial, !measured(Self.barLevel) {
            return "The bar (\(bar)) could not be judged because nothing could be measured \(Self.running(Self.barLevel))."
        }
        guard let barMet else { return "The bar (\(bar)) could not be judged: too few samples were kept." }
        let figures = row(Self.barLevel).firstWord
        let measured = "median \(Self.seconds(figures?.median)), worst \(Self.seconds(figures?.worst)) over \(figures?.samples ?? 0) samples"
        return barMet ? "The bar is met: \(bar). Measured \(measured)." : "The bar is missed: \(bar). Measured \(measured)."
    }

    var summary: String {
        "tool-eval: chat wait " + (complete ? "complete" : "incomplete") + ". " + verdict
    }

    var markdown: String {
        var lines = ["# Chat wait while handed-off work runs", ""]
        if let partialLine { lines += [partialLine, ""] }
        lines += ["Model \(model) at \(host). Revision \(revision). Started \(started).", ""]
        if let note, !note.isEmpty { lines += [note, ""] }
        lines += [verdict, "", "| Load | When the message arrived | Samples | First word, median | First word, worst | Whole reply, median | Whole reply, worst |",
                  "|---|---|---|---|---|---|---|"]
        for row in rows {
            let when = row.arrival?.shown ?? (row.level == 0 ? NativeToolEvalArrival.quiet.shown : "all samples")
            lines.append("| \(Self.load(row.level)) | \(when) | \(row.firstWord?.samples ?? 0) | \(Self.seconds(row.firstWord?.median)) | "
                + "\(Self.seconds(row.firstWord?.worst)) | \(Self.seconds(row.complete?.median)) | \(Self.seconds(row.complete?.worst)) |")
        }
        lines += ["", "## What the work lost", "",
                  "| Load | Pieces started | Finished | Failed | Still running at the end | Retries asked for | Retries the work made itself | Left stopped after too many retries | Model turns with no chat | Time at full load in the no-chat window | Pieces started during the no-chat window | Model turns while chat was sampled | Longest gap between turns |",
                  "|---|---|---|---|---|---|---|---|---|---|---|---|---|"]
        for entry in work where entry.level > 0 {
            lines.append("| \(Self.load(entry.level)) | \(entry.started) | \(entry.finished) | \(entry.failed) | \(entry.unfinished) | \(entry.retries) | \(entry.automaticRetries) | \(entry.gaveUp) | "
                + "\(entry.aloneRate) | \(entry.fullLoad) | \(entry.aloneStarted.map(String.init) ?? "not counted") | \(NativeToolEvalWaitWork.rate(entry.turnsSampled, entry.sampledSeconds)) | "
                + "\(Self.seconds(entry.longestGap)) |")
        }
        if let window = work.compactMap(\.aloneWindow).first {
            lines += ["", "Turns with no chat are counted over a fixed \(Self.span(window)) window at each load, and work that ends inside it is replaced so the load holds, with the time the window spent at full load shown beside it. "
                + "Both rates are model turns divided by the seconds they were counted over."]
        }
        let dropped = samples.filter { !$0.counted }
        if !dropped.isEmpty {
            lines += ["", "## Samples left out", ""]
            for sample in dropped {
                let why = sample.problem ?? (sample.handedOff ? "the question was handed off instead of answered" : "no reply text arrived")
                lines.append("- \(Self.load(sample.level)), question \(sample.question + 1): \(why)")
            }
        }
        for entry in work {
            if let problem = entry.problem { lines += ["", "\(Self.load(entry.level)): \(problem)"] }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

final class NativeToolEvalTimedTransport: NativeChatTransport, @unchecked Sendable {
    struct Reading: Equatable, Sendable {
        var firstWord: Double?
        var complete: Double?
        var requests = 0
        var sideRequests = 0
        var preferenceChecks = 0
        var busyAtRequest: Bool? = nil
        var requestStart: Double? = nil
    }

    private let inner: any NativeChatTransport
    private let quick: any NativeChatTransport
    private let now: @Sendable () -> Double
    private let lock = NSLock()
    private var started: Double?
    private var first: Double?
    private var last: Double?
    private var count = 0
    private var sideCount = 0
    private var loaded: Bool?
    private var opened: Double?
    private var preferenceCount = 0
    private let probe: (@Sendable () async -> Bool)?

    init(_ inner: any NativeChatTransport, now: @escaping @Sendable () -> Double, probe: (@Sendable () async -> Bool)? = nil) {
        self.inner = inner
        quick = inner.withThinkingOff()
        self.now = now
        self.probe = probe
    }

    static func preference(_ messages: [NativeChatMessage]) -> Bool {
        messages.first?.content == NativePreferenceClassifier.instructions
    }

    static let sidePrompts = [NativeRequestAuthorizer.systemPrompt, NativeRequestAuthorizer.restrictionPrompt,
                              NativeRequestAuthorizer.refusalCheckPrompt, NativeCompanionShape.classifierPrompt,
                              NativeCompanionPromise.judgePrompt, NativeCompanionClaim.judgePrompt,
                              NativeCompanionClaim.keptPrompt, NativeCompanionClaim.aboutPrompt, NativeReplyMatch.claimPrompt, NativeReplyMatch.correctedPrompt]

    static func side(_ messages: [NativeChatMessage]) -> Bool {
        guard let lead = messages.first?.content else { return false }
        return preference(messages) || sidePrompts.contains(lead)
    }

    func arm() {
        let moment = now()
        lock.withLock {
            started = moment
            first = nil
            last = nil
            count = 0
            sideCount = 0
            loaded = nil
            opened = nil
            preferenceCount = 0
        }
    }

    var reading: Reading {
        lock.withLock {
            guard let started else { return Reading() }
            return Reading(firstWord: first.map { $0 - started }, complete: last.map { $0 - started }, requests: count, sideRequests: sideCount,
                           preferenceChecks: preferenceCount, busyAtRequest: loaded, requestStart: opened)
        }
    }

    func discoverModels() async throws -> [String] { try await inner.discoverModels() }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        stream(messages: messages, model: model, tools: tools, thinkingOff: false)
    }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema],
                validateRequest: @escaping @Sendable () async throws -> Void) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        stream(messages: messages, model: model, tools: tools, thinkingOff: false, validateRequest: validateRequest)
    }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema], thinkingOff: Bool,
                validateRequest: (@Sendable () async throws -> Void)? = nil) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        let carrier = thinkingOff ? quick : inner
        return timed({
            guard let validateRequest else { return carrier.stream(messages: messages, model: model, tools: tools) }
            return carrier.stream(messages: messages, model: model, tools: tools, validateRequest: validateRequest)
        }, side: Self.side(messages), preference: Self.preference(messages))
    }

    func withThinkingOff() -> any NativeChatTransport { NativeToolEvalTimedQuick(timed: self) }
    var contextClient: NativeChatClient? { inner.contextClient }

    private func timed(_ source: @escaping @Sendable () -> AsyncThrowingStream<NativeChatStreamSnapshot, Error>,
                       side: Bool, preference: Bool) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        let leads = lock.withLock { () -> Bool in
            if side { sideCount += 1 } else { count += 1 }
            if preference { preferenceCount += 1 }
            return count + sideCount == 1
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                if leads, let probe = self.probe {
                    let active = await probe()
                    let moment = self.now()
                    self.lock.withLock {
                        if self.loaded == nil {
                            self.loaded = active
                            self.opened = moment
                        }
                    }
                }
                do {
                    for try await snapshot in source() {
                        if !side, !snapshot.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            let moment = self.now()
                            self.lock.withLock { if self.first == nil { self.first = moment } }
                        }
                        continuation.yield(snapshot)
                    }
                    if !side {
                        let moment = self.now()
                        self.lock.withLock { self.last = moment }
                    }
                    continuation.finish()
                } catch {
                    if !side {
                        let moment = self.now()
                        self.lock.withLock { self.last = moment }
                    }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

struct NativeToolEvalTimedQuick: NativeChatTransport {
    let timed: NativeToolEvalTimedTransport

    func discoverModels() async throws -> [String] { try await timed.discoverModels() }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        timed.stream(messages: messages, model: model, tools: tools, thinkingOff: true)
    }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema],
                validateRequest: @escaping @Sendable () async throws -> Void) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        timed.stream(messages: messages, model: model, tools: tools, thinkingOff: true, validateRequest: validateRequest)
    }

    func withThinkingOff() -> any NativeChatTransport { self }
    var contextClient: NativeChatClient? { timed.contextClient }
}

final class NativeToolEvalSetClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0.0

    var now: Double { lock.withLock { value } }
    func advance(_ seconds: Double) { lock.withLock { value += seconds } }
}

struct NativeToolEvalDelayedTransport: NativeChatTransport {
    struct Step: Sendable {
        let after: Double
        let content: String
    }

    let clock: NativeToolEvalSetClock
    let sideSeconds: Double
    let steps: [Step]
    let tail: Double

    func discoverModels() async throws -> [String] { [] }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        let side = NativeToolEvalTimedTransport.side(messages)
        let script = NativeToolEvalDelayedScript(side ? [Step(after: sideSeconds, content: "{\"decision\": \"not_authorized\"}")] : steps,
                                                 tail: side ? 0 : tail, clock: clock)
        return AsyncThrowingStream(unfolding: { script.next() })
    }
}

final class NativeToolEvalDelayedScript: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [NativeToolEvalDelayedTransport.Step]
    private var ended = false
    private let tail: Double
    private let clock: NativeToolEvalSetClock

    init(_ steps: [NativeToolEvalDelayedTransport.Step], tail: Double, clock: NativeToolEvalSetClock) {
        pending = steps
        self.tail = tail
        self.clock = clock
    }

    func next() -> NativeChatStreamSnapshot? {
        lock.withLock {
            guard !pending.isEmpty else {
                if !ended { clock.advance(tail) }
                ended = true
                return nil
            }
            let step = pending.removeFirst()
            clock.advance(step.after)
            return NativeChatStreamSnapshot(content: step.content, toolCalls: [], finishReason: nil)
        }
    }
}

final class NativeToolEvalWorkWatch: @unchecked Sendable {
    static let lead = 0.75
    static let overlap = 0.5

    private let lock = NSLock()
    private var changes: [(at: Double, held: Bool)] = []
    private var latest: Double?
    private var ends: [Double] = []
    private let now: @Sendable () -> Double

    init(now: @escaping @Sendable () -> Double) { self.now = now }

    func saw(held: Bool) {
        let moment = now()
        lock.withLock {
            if changes.last?.held != held { changes.append((moment, held)) }
            latest = moment
        }
    }

    func ended() {
        let moment = now()
        lock.withLock { ends.append(moment) }
    }

    func heldThroughout(from: Double, to: Double) -> Bool {
        lock.withLock {
            guard let latest, latest >= to, let state = changes.last(where: { $0.at <= from }), state.held else { return false }
            return !changes.contains { $0.at > from && $0.at <= to } && !ends.contains { $0 >= from && $0 <= to }
        }
    }

    func heldSince(_ moment: Double) -> Bool {
        lock.withLock {
            guard let state = changes.last, state.held, state.at <= moment else { return false }
            return !ends.contains { $0 >= moment }
        }
    }

    func arrival(leaseHeld: Bool?, requestStart: Double?) -> NativeToolEvalArrival? {
        guard let leaseHeld, let requestStart else { return nil }
        if !leaseHeld { return .between }
        return heldThroughout(from: requestStart - Self.lead, to: requestStart + Self.overlap) ? .during : nil
    }
}

@MainActor
final class NativeToolEvalRetryLog {
    private var seen: Set<String> = []

    var count: Int { seen.count }

    func scan(_ pieces: [NativeTaskReference], repository: LocalChatRepository) {
        let tasks = NativeTaskStore(database: repository.database)
        for reference in pieces {
            guard let id = NativeToolEvalCompanion.taskID(reference, repository), let record = try? tasks.get(id),
                  let fields = try? JSONSerialization.jsonObject(with: record.checkpoint) as? [String: Any],
                  let round = fields["automatic_retry_round"] as? Int else { continue }
            seen.insert(id + ":\(round)")
        }
    }
}

final class NativeToolEvalTurnLog: @unchecked Sendable {
    private let lock = NSLock()
    private var moments: [Double] = []
    private let now: @Sendable () -> Double

    init(now: @escaping @Sendable () -> Double) { self.now = now }

    func note() {
        let moment = now()
        lock.withLock { moments.append(moment) }
    }

    func turns(from start: Double, to end: Double) -> [Double] {
        lock.withLock { moments.filter { $0 >= start && $0 <= end } }
    }
}

@MainActor
enum NativeToolEvalWait {
    static let questions = [
        "What is the capital of France? One short sentence.",
        "How many days are in a leap year? One short sentence.",
        "What colour do you get by mixing blue and yellow? One short sentence.",
        "Which planet is closest to the sun? One short sentence.",
        "How many legs does a spider have? One short sentence.",
        "What is the boiling point of water at sea level in Celsius? One short sentence.",
        "Which ocean lies between Europe and North America? One short sentence.",
        "How many minutes are in two hours? One short sentence.",
        "What is the opposite of north? One short sentence.",
        "Which season comes after winter? One short sentence.",
    ]

    static let jobs = [
        "While we keep talking, please go and count the seed-trays in the shed, then write me a detailed report of at least 1200 words on storing and reusing seed trays, starting from that count. Don't send any orders.",
        "While we keep talking, please go and count the hand-trowels in the shed, then write me a guide of at least 1200 words to looking after hand tools, starting from that count. Don't send any orders.",
        "While we keep talking, please go and count the plant-labels in the shed, then write me a plan of at least 1200 words for labelling a spring garden, starting from that count. Don't send any orders.",
    ]

    static let wall: @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }
    static let aloneWindow = 180.0
    static let roundLimit = 40
    static let emptyLimit = 8
    static let conditionSeconds = 120.0
    static let pauseSeconds = 3.0
    static let retryLimit = 2

    struct Bench {
        let store: ChatStore
        let repository: LocalChatRepository
        let sandbox: NativeToolEvalSandbox
        let capture: NativeToolEvalCapture
        let threadID: String
        let timed: NativeToolEvalTimedTransport
        let turns: NativeToolEvalTurnLog
        let watch: NativeToolEvalWorkWatch
        let automatic: NativeToolEvalRetryLog
        let resource: String
        let deadline: Duration
        var decided: Set<String> = []
        var retried: [UUID: Int] = [:]
        var retries = 0
        var gaveUp = 0
        var declined = 0
        var lastReply = ""
    }

    static func pieces(_ bench: Bench) -> [NativeTaskReference] {
        ((try? bench.repository.taskReferences(conversationID: bench.threadID)) ?? []).filter { $0.request.workerType == "companion" }
    }

    static func running(_ bench: Bench) -> Int {
        pieces(bench).filter { reference in
            guard let state = NativeToolEvalRunner.state(reference, bench.repository) else { return true }
            return state == .queued || state == .running
        }.count
    }

    static func unsettled(_ bench: Bench) -> Int {
        pieces(bench).filter { NativeToolEvalRunner.state($0, bench.repository)?.isTerminal != true }.count - bench.gaveUp
    }

    static func tend(_ bench: inout Bench) {
        bench.store.reloadNativeTaskReferences()
        bench.automatic.scan(pieces(bench), repository: bench.repository)
        let projections = bench.repository as any NativeTaskProjectionRepository
        for reference in pieces(bench) {
            guard let snapshot = (try? projections.taskProjection(id: reference.id))?.snapshot, snapshot.state == .needsDecision,
                  let decision = snapshot.decision, !bench.decided.contains(decision.id) else { continue }
            bench.decided.insert(decision.id)
            var choice: String
            if decision.choices.contains("approve") {
                choice = "decline"
                bench.declined += 1
            } else if decision.choices.contains("retry"), bench.retried[reference.id, default: 0] < retryLimit {
                bench.retried[reference.id, default: 0] += 1
                bench.retries += 1
                choice = "retry"
            } else if let stop = decision.choices.first(where: { $0 == "stop" }) {
                choice = stop
            } else {
                bench.gaveUp += 1
                continue
            }
            bench.store.answerNativeTask(reference.id.uuidString, choice: choice)
        }
    }

    static func idle(_ bench: Bench) -> Bool {
        !bench.store.isSchedulingTurns && bench.store.turnExecutions.isEmpty
    }

    static func say(_ text: String, _ bench: inout Bench, armed: Bool, until deadline: Double? = nil,
                    observe: (Int) async -> Void = { _ in }) async -> (settled: Bool, whole: Bool) {
        let store = bench.store
        let threadID = bench.threadID
        if armed { bench.timed.arm() }
        guard store.sendText(text, conversationID: threadID, fromComposer: true),
              let replyID = store.conversations.first(where: { $0.id == threadID })?.messages.last?.id,
              let turn = store.conversationTurns.first(where: { $0.assistantMessageID == replyID }) else { return (false, false) }
        var answered: Set<String> = []
        let automatic = bench.automatic
        let repository = bench.repository
        func finished() -> Bool {
            automatic.scan(((try? repository.taskReferences(conversationID: threadID)) ?? []).filter { $0.request.workerType == "companion" },
                           repository: repository)
            for (messageID, request) in store.turnConfirmations where !answered.contains(request.id) {
                answered.insert(request.id)
                store.resolveTurnConfirmation(messageID, decision: .decline, requestID: request.id, token: store.turnConfirmationTokens[messageID])
            }
            guard !store.isSchedulingTurns, store.turnExecutions[turn.id] == nil,
                  let saved = store.conversationTurns.first(where: { $0.id == turn.id }) else { return false }
            return saved.state == .complete || saved.state == .interrupted || saved.state == .stopped
        }
        let settled: Bool
        if let deadline {
            let turnSeconds = Double(bench.deadline.components.seconds) + Double(bench.deadline.components.attoseconds) / 1e18
            settled = await waitUntil(min(deadline, wall() + turnSeconds), poll: 0.01, now: wall, sleep: nap,
                                      each: { await observe(unsettled(bench)) }, done: finished)
        } else {
            settled = await NativeToolEvalRunner.wait(bench.deadline, finished)
        }
        if !settled { store.stopAnswer(replyID) }
        let reply = ((try? bench.repository.messages(conversationID: threadID)) ?? []).first { $0.id == replyID }
        bench.lastReply = String(NativeToolEvalSavedText.clean(reply?.text ?? "").split(whereSeparator: \.isNewline).joined(separator: " ").prefix(240))
        let whole = settled && store.conversationTurns.first(where: { $0.id == turn.id })?.state == .complete && reply?.state == .complete
        return (settled, whole)
    }

    static func busy(_ resource: String) async -> Bool {
        await NativeInferenceArbiter.shared.activeCounts(resource: resource).background
    }

    static func settle(_ bench: inout Bench, seconds: Double, until deadline: Double = .infinity,
                       observe: (Int) async -> Void = { _ in }) async -> Bool {
        await waitUntil(min(wall() + seconds, deadline), poll: 0.05, now: wall, sleep: nap, each: { await observe(unsettled(bench)) }) {
            tend(&bench)
            return idle(bench)
        }
    }

    static func pace(_ poll: Double, until deadline: Double, now: Double) -> Double {
        max(0, min(poll, deadline - now))
    }

    static func nap(_ seconds: Double) async {
        guard seconds > 0 else { return }
        try? await Task.sleep(for: .seconds(seconds))
    }

    static func waitUntil(_ deadline: Double, poll: Double, now: () -> Double, sleep: (Double) async -> Void, each: () async -> Void = {},
                          done: () -> Bool) async -> Bool {
        while true {
            await each()
            if done() { return true }
            let step = pace(poll, until: deadline, now: now())
            guard step > 0 else { return false }
            await sleep(step)
        }
    }

    static func begin(_ bench: inout Bench, level: Int) async -> Bool {
        var attempts = 0
        var next = 0
        while pieces(bench).count < level, attempts < level + 3 {
            attempts += 1
            guard await settle(&bench, seconds: conditionSeconds) else { return false }
            let before = pieces(bench).count
            _ = await say(jobs[next % jobs.count], &bench, armed: false)
            let end = wall() + 30
            while wall() < end, pieces(bench).count == before {
                tend(&bench)
                try? await Task.sleep(for: .milliseconds(100))
            }
            if pieces(bench).count > before { next += 1 }
        }
        return pieces(bench).count >= level && running(bench) >= level
    }

    static func arrive(_ arrival: NativeToolEvalArrival, _ bench: inout Bench, level: Int) async -> Bool {
        let end = wall() + conditionSeconds
        var seen = 0
        while wall() < end {
            tend(&bench)
            guard running(bench) >= level else { return false }
            let active = await busy(bench.resource)
            if !idle(bench) {
                seen = 0
            } else if arrival == .during {
                if active, bench.watch.heldSince(wall() - NativeToolEvalWorkWatch.lead - 0.1) { return true }
            } else {
                if active { seen = 1 } else if seen == 1 { return true }
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    static func open(_ driver: NativeToolEvalLiveDriver) async -> (bench: Bench, close: @MainActor () async -> Void)? {
        guard let sandbox = try? NativeToolEvalSandbox.make() else { return nil }
        guard let repository = try? LocalChatRepository(url: sandbox.database, artifactDirectory: sandbox.artifacts, projectsDirectory: sandbox.projects),
              let resource = try? NativeInferenceAdmission.resource(for: driver.base) else {
            sandbox.remove()
            return nil
        }
        let config = driver.plain
        driver.setup.seed(repository)
        let timed = NativeToolEvalTimedTransport(driver.client(config), now: wall, probe: { await busy(resource) })
        let capture = NativeToolEvalCapture(timed)
        let turns = NativeToolEvalTurnLog(now: wall)
        let watch = NativeToolEvalWorkWatch(now: wall)
        var rules = NativeRules.defaults
        for action in NativeActionClass.configurable + [.fileEdits] { rules.set(.ask, for: action) }
        rules.set(.handOff, for: .trash)
        let store = ChatStore(veraAPI: VeraAPIClient(base: NativeTaskLocalEngine.identity.base),
                              nativeConfig: config, nativeTransport: capture, repository: repository,
                              nativeTransportFactory: { _ in capture },
                              nativeSystemPrompt: driver.setup.systemPrompt ?? NativeChatSettings.defaultSystemPrompt,
                              nativePersonaID: driver.setup.personaID,
                              nativeEnabledToolIDs: [NativeFolderTools.toolID, NativeToolEvalService.toolID],
                              nativeCapabilityOverrides: driver.setup.capabilityOverrides,
                              nativeRules: rules,
                              nativeToolRegistry: NativeToolRegistry(definitions: NativeToolEvalService().tools),
                              attachmentStore: NativeAttachmentStore(directory: sandbox.attachments),
                              nativeTaskConfiguration: NativeToolEvalRunner.workConfiguration(config, key: driver.key, options: driver.workOptions, setup: driver.setup),
                              nativeTaskClient: nil,
                              nativeSearchAvailable: { false },
                              artifactPersistenceEnabled: false)
        store.loadDotProfile()
        store.skipDotSetup()
        store.ensureVeraThread()
        store.capturesPreferences = true
        store.companionWorkerRelay.modelObserved = { messages, _ in
            watch.ended()
            if !NativeToolEvalWorkRecorder.side(messages) { turns.note() }
        }
        let sampler = Task {
            while !Task.isCancelled {
                watch.saw(held: await busy(resource))
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        let automatic = NativeToolEvalRetryLog()
        let scanner = Task { @MainActor in
            while !Task.isCancelled {
                automatic.scan(((try? repository.taskReferences(conversationID: nil)) ?? []).filter { $0.request.workerType == "companion" },
                               repository: repository)
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
        let shut: @MainActor () async -> Void = {
            sampler.cancel()
            scanner.cancel()
            store.stopNativeTaskRecovery()
            if let engine = store.nativeTaskLocalEngine { await engine.stop() }
            try? repository.database.close()
            sandbox.remove()
        }
        guard let threadID = store.veraThreadID, let engine = store.nativeTaskLocalEngine else {
            await shut()
            return nil
        }
        store.selectedID = threadID
        store.startNativeTaskRecovery()
        do { try await engine.start() } catch {
            await shut()
            return nil
        }
        let bench = Bench(store: store, repository: repository, sandbox: sandbox, capture: capture, threadID: threadID, timed: timed,
                          turns: turns, watch: watch, automatic: automatic, resource: resource, deadline: driver.turnDeadline)
        return (bench, shut)
    }

    static func tally(_ bench: inout Bench, into work: inout NativeToolEvalWaitWork) {
        tend(&bench)
        for reference in pieces(bench) {
            work.started += 1
            switch NativeToolEvalRunner.state(reference, bench.repository) {
            case .completed?: work.finished += 1
            case .failed?, .canceled?: work.failed += 1
            default: work.unfinished += 1
            }
        }
        work.retries += bench.retries
        work.automaticRetries += bench.automatic.count
        work.gaveUp += bench.gaveUp
        work.declined += bench.declined
    }

    static func more(_ bench: inout Bench, until deadline: Double, observe: (Int) async -> Void) async -> NativeToolEvalReplacement {
        func ended() -> NativeToolEvalReplacement { wall() >= deadline ? .cutOff : .failed }
        guard deadline > wall() else { return .cutOff }
        guard await settle(&bench, seconds: conditionSeconds, until: deadline, observe: observe) else { return ended() }
        let before = pieces(bench).count
        guard deadline > wall() else { return .cutOff }
        _ = await say(jobs[before % jobs.count], &bench, armed: false, until: deadline, observe: observe)
        let appeared = await waitUntil(min(wall() + 30, deadline), poll: 0.1, now: wall, sleep: nap, each: { await observe(unsettled(bench)) }) {
            tend(&bench)
            return pieces(bench).count > before
        }
        guard appeared, wall() <= deadline else { return ended() }
        return .started
    }

    static func hold(level: Int, seconds: Double, now: @escaping () -> Double, unsettled: @escaping () async -> Int,
                     start: (Double, (Int) async -> Void) async -> NativeToolEvalReplacement,
                     pause: (Double) async -> Void, turns: (Double, Double) -> Int) async -> NativeToolEvalWindowReading {
        let from = now()
        let end = from + seconds
        var started = 0
        var held = true
        var full = 0.0
        var mark = from
        var count = await unsettled()
        func note(_ seen: Int) {
            let moment = min(now(), end)
            if count >= level { full += max(0, moment - mark) }
            mark = max(mark, moment)
            count = seen
        }
        func observe() async { note(await unsettled()) }
        func seen(_ value: Int) async { note(value) }
        while now() < end {
            if count < level {
                let outcome = await start(end, seen)
                await observe()
                if outcome == .started, now() <= end {
                    started += 1
                    continue
                }
                if outcome == .failed, now() < end { held = false }
                break
            }
            await pause(end)
            await observe()
        }
        let to = min(now(), end)
        return NativeToolEvalWindowReading(seconds: to - from, turns: turns(from, to), started: started, held: held, fullSeconds: full)
    }

    static func quiet(_ bench: inout Bench) {
        for turn in bench.store.conversationTurns where bench.store.turnExecutions[turn.id] != nil {
            bench.store.stopAnswer(turn.assistantMessageID)
        }
        tend(&bench)
    }

    static func alone(level: Int, driver: NativeToolEvalLiveDriver, work: inout NativeToolEvalWaitWork, window: Double = aloneWindow) async -> String? {
        var said = ""
        for _ in 0..<3 {
            guard let opened = await open(driver) else {
                work.problem = "the companion thread could not be made"
                return nil
            }
            var bench = opened.bench
            guard await begin(&bench, level: level) else {
                said = bench.lastReply
                await opened.close()
                continue
            }
            let log = bench.turns
            let reading = await hold(level: level, seconds: window, now: wall, unsettled: { unsettled(bench) },
                                     start: { deadline, observe in await more(&bench, until: deadline, observe: observe) },
                                     pause: { end in
                                         tend(&bench)
                                         await nap(pace(0.1, until: end, now: wall()))
                                     }, turns: { log.turns(from: $0, to: $1).count })
            work.aloneWindow = window
            work.aloneSeconds = reading.seconds
            work.turnsAlone = reading.turns
            work.aloneStarted = reading.started
            work.aloneLoaded = reading.held
            work.aloneFullSeconds = reading.fullSeconds
            quiet(&bench)
            await opened.close()
            return reading.held ? nil : "the no-chat window could not be kept at \(NativeToolEvalWaitReport.load(level)) because work that ended could not be replaced, so it has no rate"
        }
        work.problem = "the companion did not start \(level == 1 ? "a piece" : "\(level) pieces") of work in three tries. Its last reply began: \(said)"
        return nil
    }

    static func measure(level: Int, perArrival: Int, driver: NativeToolEvalLiveDriver) async -> (samples: [NativeToolEvalWaitSample], work: NativeToolEvalWaitWork) {
        var work = NativeToolEvalWaitWork(level: level)
        var samples: [NativeToolEvalWaitSample] = []
        var windowProblem: String? = nil
        if level > 0 {
            windowProblem = await alone(level: level, driver: driver, work: &work)
            if work.problem != nil { return (samples, work) }
        }
        func kept(_ arrival: NativeToolEvalArrival) -> Int { samples.filter { $0.counted && $0.arrival == arrival }.count }
        let wanted: [NativeToolEvalArrival] = level == 0 ? [.quiet] : [.during, .between]
        var rounds = 0
        var asked = 0
        var empty = 0
        var refused = ""
        while wanted.contains(where: { kept($0) < perArrival }), rounds < roundLimit, empty < emptyLimit {
            rounds += 1
            guard let opened = await open(driver) else {
                work.problem = "the companion thread could not be made"
                break
            }
            var bench = opened.bench
            if level > 0, !(await begin(&bench, level: level)) {
                empty += 1
                refused = bench.lastReply
                tally(&bench, into: &work)
                await opened.close()
                continue
            }
            let from = wall()
            let before = samples.count
            var taken = 0
            while wanted.contains(where: { kept($0) < perArrival }), taken < questions.count {
                let aim = wanted.min { kept($0) < kept($1) } ?? .quiet
                guard await settle(&bench, seconds: conditionSeconds) else { break }
                if level > 0, !(await arrive(aim, &bench, level: level)) { break }
                var sample = NativeToolEvalWaitSample(level: level, arrival: aim, question: asked % questions.count)
                let pieceCount = pieces(bench).count
                sample.running = running(bench)
                sample.busyAtSend = level > 0 ? await busy(bench.resource) : false
                let said = await say(questions[sample.question], &bench, armed: true)
                let settled = said.settled
                asked += 1
                taken += 1
                let reading = bench.timed.reading
                sample.firstWord = reading.firstWord
                sample.complete = said.whole ? reading.complete : nil
                sample.requests = reading.requests
                sample.sideRequests = reading.sideRequests
                sample.preferenceChecks = reading.preferenceChecks
                sample.handedOff = pieces(bench).count > pieceCount
                var placed = true
                if level > 0 {
                    if let start = reading.requestStart {
                        while wall() < start + NativeToolEvalWorkWatch.overlap + 0.1 { try? await Task.sleep(for: .milliseconds(20)) }
                    }
                    if let arrival = bench.watch.arrival(leaseHeld: reading.busyAtRequest, requestStart: reading.requestStart) {
                        sample.arrival = arrival
                    } else {
                        placed = false
                    }
                }
                if let failure = bench.capture.errorClass { sample.problem = "the model request failed: \(failure)" }
                else if !settled { sample.problem = "the reply did not finish in time" }
                else if !said.whole { sample.problem = "the reply was cut short" }
                else if reading.preferenceChecks == 0 { sample.problem = "the check the app makes before each answer did not run" }
                else if !placed { sample.problem = "it could not be told whether a work request was at the model when the message arrived" }
                samples.append(sample)
                try? await Task.sleep(for: .seconds(pauseSeconds))
                if bench.capture.errorClass != nil { break }
            }
            let to = wall()
            if level > 0 {
                let seen = bench.turns.turns(from: from, to: to)
                work.turnsSampled += seen.count
                work.sampledSeconds += to - from
                var previous = from
                for moment in seen + [to] {
                    work.longestGap = max(work.longestGap, moment - previous)
                    previous = moment
                }
            }
            empty = samples.count == before ? empty + 1 : 0
            tally(&bench, into: &work)
            await opened.close()
        }
        work.rounds = rounds
        if work.problem == nil, wanted.contains(where: { kept($0) < perArrival }) {
            work.problem = empty >= emptyLimit ? "\(emptyLimit) rounds in a row gave no sample" + (refused.isEmpty ? "" : ". The companion's last reply to a request for work began: \(refused)")
                : "\(rounds) rounds did not give enough samples"
        }
        if let windowProblem { work.problem = work.problem.map { windowProblem + ". " + $0 } ?? windowProblem }
        return (samples, work)
    }

    static func write(_ report: NativeToolEvalWaitReport, to directory: URL, home: URL? = AppLocations.accountHome,
                      locations: AppLocations = AppLocations.current, headless: URL? = AppLocations.headlessRoot,
                      named moment: Date = Date()) throws -> (json: URL, markdown: URL) {
        guard !NativeToolEvalFiles.holdsRealFiles(directory, home: home),
              !NativeToolEvalFiles.refusesOutput(directory, locations: locations, headless: headless),
              !NativeToolEvalFiles.holdsAppStorage(directory), !NativeToolEvalFiles.holdsOtherFiles(directory) else { throw NativeToolEvalError.realData }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let (json, markdown) = NativeToolEvalFiles.names(in: directory, named: moment)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: json, options: .atomic)
        try Data(report.markdown.utf8).write(to: markdown, options: .atomic)
        return (json, markdown)
    }

    static func live(driver: NativeToolEvalLiveDriver, out: String, perArrival: Int, revision: String, note: String?) async -> Int32 {
        setlinebuf(stdout)
        let secrets = [driver.key].compactMap { $0 } + driver.setup.secrets
        let host = NativeToolEvalReport.field(driver.endpointHost, secrets: secrets)
        if let failure = await driver.probe() {
            print("tool-eval: the model could not be reached: \(failure)")
            return 4
        }
        let started = ISO8601DateFormatter().string(from: Date())
        let late = await timerLateness()
        if late > NativeToolEvalWaitReport.timerLimit {
            print("tool-eval: short waits on this Mac are running \(Int((late * 1000).rounded())) ms late, so this run is not scored.")
        }
        let folder = URL(fileURLWithPath: out, isDirectory: true)
        let moment: Date
        do { moment = try NativeToolEvalFiles.reserve(in: folder) } catch {
            print("tool-eval: the report could not be started in \(folder.path): \(error.localizedDescription)")
            return 4
        }
        var samples: [NativeToolEvalWaitSample] = []
        var work: [NativeToolEvalWaitWork] = []
        var done: [Int] = []
        var keeper = NativeToolEvalCheckpoint()
        func snapshot(_ levelsDone: [Int]?) -> NativeToolEvalWaitReport {
            NativeToolEvalWaitReport(model: NativeToolEvalReport.field(driver.model, secrets: secrets), host: host,
                                     revision: NativeToolEvalReport.field(revision, secrets: secrets), started: started,
                                     needed: perArrival,
                                     note: NativeToolEvalReport.prose(([note].compactMap { $0 } + ["Request settings: " + driver.sent.joined(separator: ", ") + "."])
                                         .joined(separator: " "), secrets: secrets),
                                     timerLate: late,
                                     samples: samples, work: work, levelsDone: levelsDone)
        }
        for level in NativeToolEvalWaitReport.levels {
            print("tool-eval: chat wait with \(NativeToolEvalWaitReport.load(level))")
            var measured = await measure(level: level, perArrival: perArrival, driver: driver)
            measured.work.problem = measured.work.problem.map { NativeDiagnosticRedaction.text($0, secrets: secrets) }
            measured.samples = measured.samples.map { sample in
                var cleaned = sample
                cleaned.problem = sample.problem.map { NativeDiagnosticRedaction.text($0, secrets: secrets) }
                return cleaned
            }
            samples += measured.samples
            work.append(measured.work)
            for sample in measured.samples {
                let shown = sample.counted
                    ? "first word \(NativeToolEvalWaitReport.seconds(sample.firstWord)), whole reply \(NativeToolEvalWaitReport.seconds(sample.complete))"
                    : "left out: " + (sample.problem ?? (sample.handedOff ? "handed off" : "no reply text"))
                print("tool-eval: \(NativeToolEvalWaitReport.load(level)), \(sample.arrival.shown): \(shown)")
            }
            if let problem = measured.work.problem { print("tool-eval: \(NativeToolEvalWaitReport.load(level)): \(problem)") }
            done.append(level)
            guard done != NativeToolEvalWaitReport.levels else { continue }
            if let problem = keeper.keep({ _ = try write(snapshot(done), to: folder, named: moment) }) {
                print("tool-eval: results so far could not be written to \(folder.path): \(problem)")
            }
        }
        let report = snapshot(nil)
        print(report.summary)
        do {
            let files = try write(report, to: folder, named: moment)
            print("tool-eval: report written to \(files.json.path) and \(files.markdown.path)")
        } catch {
            print("tool-eval: the report could not be written: \(error.localizedDescription)")
            return 4
        }
        return report.exitStatus
    }

    static func timerLateness() async -> Double {
        var late: [Double] = []
        for _ in 0..<15 {
            let from = wall()
            try? await Task.sleep(for: .milliseconds(20))
            late.append(wall() - from - 0.02)
        }
        return NativeToolEvalWaitFigures.of(late)?.median ?? 0
    }

    static func near(_ value: Double?, _ wanted: Double) -> Bool {
        guard let value else { return false }
        return abs(value - wanted) < 0.000001
    }

    static func drain(_ stream: AsyncThrowingStream<NativeChatStreamSnapshot, Error>) async throws {
        for try await _ in stream {}
    }

    static func selftest() async throws -> String {
        let clock = NativeToolEvalSetClock()
        let scripted = NativeToolEvalDelayedTransport(clock: clock, sideSeconds: 0.4,
            steps: [.init(after: 0.3, content: ""), .init(after: 0.2, content: "\n "), .init(after: 0.7, content: "\n Par"), .init(after: 0.2, content: "\n Paris.")], tail: 0.9)
        let timed = NativeToolEvalTimedTransport(scripted, now: { clock.now })
        let question = [NativeChatMessage(role: "user", content: "What is the capital of France?")]
        let check = [NativeChatMessage(role: "system", content: NativeCompanionShape.classifierPrompt)] + question
        clock.advance(12)
        timed.arm()
        try await drain(timed.stream(messages: check, model: "scripted", tools: []))
        let early = timed.reading
        guard early.firstWord == nil, early.complete == nil, early.requests == 0, early.sideRequests == 1 else {
            throw NativeToolEvalError.check("a side request was read as the reply's first word")
        }
        try await drain(timed.stream(messages: question, model: "scripted", tools: []))
        let reading = timed.reading
        guard near(reading.firstWord, 1.6), near(reading.complete, 2.7), reading.requests == 1, reading.sideRequests == 1 else {
            throw NativeToolEvalError.check("the timing read \(String(describing: reading.firstWord)) and \(String(describing: reading.complete)) "
                + "for a scripted reply whose first word comes at 1.6 seconds and whose end comes at 2.7")
        }
        clock.advance(30)
        timed.arm()
        guard timed.reading == NativeToolEvalTimedTransport.Reading() else {
            throw NativeToolEvalError.check("a new sample kept the last sample's timing")
        }
        try await drain(timed.stream(messages: question, model: "scripted", tools: []))
        guard near(timed.reading.firstWord, 1.2), near(timed.reading.complete, 2.3) else {
            throw NativeToolEvalError.check("a second sample was not timed from its own start")
        }

        for prompt in NativeToolEvalTimedTransport.sidePrompts {
            clock.advance(3)
            timed.arm()
            try await drain(timed.stream(messages: [NativeChatMessage(role: "system", content: prompt)] + question, model: "scripted", tools: []))
            guard timed.reading.firstWord == nil, timed.reading.requests == 0, timed.reading.sideRequests == 1 else {
                throw NativeToolEvalError.check("a check the app makes around a call was read as the reply's first word")
            }
        }
        let asked = [NativeChatMessage(role: "system", content: NativePreferenceClassifier.instructions)] + question
        clock.advance(5)
        timed.arm()
        try await drain(timed.stream(messages: asked, model: "scripted", tools: []))
        try await drain(timed.stream(messages: question, model: "scripted", tools: []))
        let whole = timed.reading
        guard whole.preferenceChecks == 1, whole.sideRequests == 1, whole.requests == 1, near(whole.firstWord, 1.6), near(whole.complete, 2.7) else {
            throw NativeToolEvalError.check("the check the app makes before an answer was not counted inside the wait and outside the first word")
        }

        let set = NativeToolEvalSetClock()
        let watch = NativeToolEvalWorkWatch(now: { set.now })
        watch.saw(held: false)
        set.advance(1)
        watch.saw(held: true)
        set.advance(2)
        watch.saw(held: true)
        watch.ended()
        watch.saw(held: false)
        set.advance(1)
        watch.saw(held: true)
        set.advance(3)
        watch.saw(held: true)
        guard watch.arrival(leaseHeld: true, requestStart: 2) == .during, watch.arrival(leaseHeld: true, requestStart: 1.5) == nil,
              watch.arrival(leaseHeld: true, requestStart: 2.8) == nil, watch.arrival(leaseHeld: true, requestStart: 4.2) == nil,
              watch.arrival(leaseHeld: true, requestStart: 5.5) == .during, watch.arrival(leaseHeld: true, requestStart: 6.8) == nil,
              watch.arrival(leaseHeld: false, requestStart: 3.5) == .between, watch.arrival(leaseHeld: nil, requestStart: 5) == nil else {
            throw NativeToolEvalError.check("a message was filed under the wrong arrival condition for work requests held from 1 to 3 seconds and from 4 seconds on")
        }

        guard let even = NativeToolEvalWaitFigures.of([4, 1, 3, 2]), near(even.median, 2.5), near(even.worst, 4), even.samples == 4,
              let odd = NativeToolEvalWaitFigures.of([9, 1, 5]), near(odd.median, 5), NativeToolEvalWaitFigures.of([]) == nil else {
            throw NativeToolEvalError.check("the median or worst case of a known list came out wrong")
        }

        func built(_ loaded: [Double], dropped: Int = 0) -> NativeToolEvalWaitReport {
            var samples: [NativeToolEvalWaitSample] = []
            for level in NativeToolEvalWaitReport.levels {
                let arrivals: [NativeToolEvalArrival] = level == 0 ? [.quiet] : [.during, .between]
                for arrival in arrivals {
                    for (index, value) in loaded.enumerated() {
                        samples.append(NativeToolEvalWaitSample(level: level, arrival: arrival, question: index, firstWord: level == 1 ? value : 0.5,
                                                                complete: value + 1, requests: 1))
                    }
                }
            }
            for index in 0..<dropped {
                samples.append(NativeToolEvalWaitSample(level: 1, arrival: .during, question: index, firstWord: 60, complete: 61, handedOff: true))
            }
            return NativeToolEvalWaitReport(model: "scripted", host: "localhost", revision: "selftest", started: "now", needed: loaded.count,
                                            samples: samples, work: NativeToolEvalWaitReport.levels.map { NativeToolEvalWaitWork(level: $0) })
        }
        let met = built([1, 2, 2.9, 9], dropped: 2)
        guard met.complete, met.barMet == true, met.exitStatus == 0, met.counted(1).count == 8 else {
            throw NativeToolEvalError.check("a run inside the bar was not read as meeting it, or a handed-off question was counted")
        }
        let slowMedian = built([3.2, 3.4, 3.6, 4])
        let slowWorst = built([1, 1, 1, 10.5])
        guard slowMedian.barMet == false, slowMedian.exitStatus == 1, slowWorst.barMet == false, slowWorst.exitStatus == 1 else {
            throw NativeToolEvalError.check("a run outside the bar was not read as missing it")
        }
        var short = built([1, 2, 3])
        short = NativeToolEvalWaitReport(model: short.model, host: short.host, revision: short.revision, started: short.started, needed: 7,
                                         samples: short.samples, work: short.work)
        var lopsided = built([1, 2, 2.9, 9])
        lopsided = NativeToolEvalWaitReport(model: lopsided.model, host: lopsided.host, revision: lopsided.revision, started: lopsided.started,
                                            needed: 4, samples: lopsided.samples.filter { $0.level != 1 || $0.arrival == .between }
                                                + lopsided.samples.filter { $0.level == 1 && $0.arrival == .between }, work: lopsided.work)
        guard lopsided.counted(1).count == 8, lopsided.barMet == nil, !lopsided.complete, !lopsided.markdown.contains("The bar is met") else {
            throw NativeToolEvalError.check("a run with no samples taken while a work request was running was read as meeting the bar")
        }
        guard !short.complete, short.barMet == nil, short.exitStatus == 4 else {
            throw NativeToolEvalError.check("a run with too few samples was not read as incomplete")
        }
        var late = built([1, 2, 2.9, 9])
        late.timerLate = 0.1
        guard !late.complete, late.barMet == nil, late.exitStatus == 4, late.markdown.contains("Not a scored run") else {
            throw NativeToolEvalError.check("a run on late timers was read as scored")
        }
        let decoded = try JSONDecoder().decode(NativeToolEvalWaitReport.self, from: JSONEncoder().encode(met))
        guard decoded == met, met.markdown.contains("The bar is met"), slowWorst.markdown.contains("The bar is missed") else {
            throw NativeToolEvalError.check("the chat wait report did not read back equal or did not state its verdict")
        }
        try await partialChecks(built([1, 2, 2.9, 9]))
        try await windowChecks()
        return "the chat wait timing read a scripted reply's first word at 1.6 seconds and its end at 2.7 seconds exactly on a set clock, "
            + "left a side request and leading blank space out of the first word, counted the check the app makes before an answer inside the wait, filed a message as arriving during a work request only when that request had held the model for three quarters of a second before and half a second after, timed a second sample from its own start, and its report holds the bar at "
            + "\(Int(NativeToolEvalWaitReport.barMedian)) seconds median and \(Int(NativeToolEvalWaitReport.barWorst)) seconds worst case, "
            + "leaving out handed-off questions, judging the bar only with enough samples from both arrival conditions, ending incomplete when samples are short, and refusing to score a run whose short waits ran late; "
            + "a report written after each load says it is partial, names what is done and what is left, names a load that could not be measured, judges the bar only once one piece of work is measured and rewrites the same two files in place; "
            + "the no-chat window keeps its load for a fixed length, replacing work that ends, keeps its rate when it ends while a replacement is starting, gives no rate when work that ended could not be replaced, and counts turns only inside it"
    }

    static func partialChecks(_ whole: NativeToolEvalWaitReport) async throws {
        func upTo(_ levels: [Int]) -> NativeToolEvalWaitReport {
            NativeToolEvalWaitReport(model: whole.model, host: whole.host, revision: whole.revision, started: whole.started, needed: whole.needed,
                                     samples: whole.samples.filter { levels.contains($0.level) }, work: whole.work.filter { levels.contains($0.level) },
                                     levelsDone: levels)
        }
        let first = upTo([0])
        let second = upTo([0, 1])
        let firstText = first.markdown
        let secondText = second.markdown
        guard first.partial, first.barMet == nil, !first.complete, first.exitStatus == 4,
              firstText.components(separatedBy: "\n")[2] == "Partial: no work measured so far, one piece of work and 3 pieces of work still to run.",
              !firstText.contains("The bar is met"), !firstText.contains("The bar is missed"), !firstText.contains("| one piece of work |"),
              firstText.contains("is judged once one piece of work has been measured") else {
            throw NativeToolEvalError.check("a report after the first load did not say it was partial or made a claim about the bar: \(firstText)")
        }
        guard second.partial, second.barMet == true, !second.complete, second.exitStatus == 4,
              secondText.components(separatedBy: "\n")[2] == "Partial: no work and one piece of work measured so far, 3 pieces of work still to run.",
              secondText.contains("The bar is met"), !secondText.contains("| 3 pieces of work |") else {
            throw NativeToolEvalError.check("a report after the one-piece load did not judge the bar or did not say what was left: \(secondText)")
        }
        let noThread = NativeToolEvalWaitReport(model: whole.model, host: whole.host, revision: whole.revision, started: whole.started, needed: whole.needed,
                                                samples: [], work: [NativeToolEvalWaitWork(level: 0, problem: "the companion thread could not be made")],
                                                levelsDone: [0])
        let noThreadText = noThread.markdown
        guard noThread.partialLine == "Partial: nothing measured so far, one piece of work and 3 pieces of work still to run. Nothing could be measured with no work running.",
              noThreadText.contains("is judged once one piece of work has been measured"), noThread.exitStatus == 4, noThread.barMet == nil,
              !noThreadText.contains("The bar is met"), !noThreadText.contains("The bar is missed") else {
            throw NativeToolEvalError.check("a report whose first load failed before any sample said it was measured: \(noThreadText)")
        }
        let noPiece = NativeToolEvalWaitReport(model: whole.model, host: whole.host, revision: whole.revision, started: whole.started, needed: whole.needed,
                                               samples: whole.samples.filter { $0.level == 0 },
                                               work: whole.work.filter { $0.level == 0 }
                                                   + [NativeToolEvalWaitWork(level: 1, problem: "the companion did not start a piece of work in three tries")],
                                               levelsDone: [0, 1])
        let noPieceText = noPiece.markdown
        guard noPiece.partialLine == "Partial: no work measured so far, 3 pieces of work still to run. Nothing could be measured with one piece of work running.",
              noPieceText.contains("The bar (first word within 3 seconds at the median and 10 seconds worst case with one piece of work running) could not be judged because nothing could be measured with one piece of work running."),
              noPiece.exitStatus == 4, noPiece.barMet == nil, !noPieceText.contains("The bar is met"), !noPieceText.contains("The bar is missed") else {
            throw NativeToolEvalError.check("a report whose one-piece load failed before its window started said it was measured or judged the bar: \(noPieceText)")
        }
        var unloadedWork = whole.work.filter { $0.level <= 1 }
        if let index = unloadedWork.firstIndex(where: { $0.level == 1 }) { unloadedWork[index].aloneLoaded = false }
        let unloaded = NativeToolEvalWaitReport(model: whole.model, host: whole.host, revision: whole.revision, started: whole.started, needed: whole.needed,
                                                samples: whole.samples.filter { $0.level <= 1 }, work: unloadedWork, levelsDone: [0, 1])
        guard unloaded.partialLine == "Partial: no work and one piece of work measured so far, 3 pieces of work still to run. The no-chat window lost its load with one piece of work running, so it has no rate." else {
            throw NativeToolEvalError.check("a partial report did not say the no-chat window lost its load: \(String(describing: unloaded.partialLine))")
        }
        guard !whole.partial, whole.partialLine == nil, !whole.markdown.contains("Partial:"), whole.complete, whole.levelsDone == nil else {
            throw NativeToolEvalError.check("the final report still read as partial")
        }
        let folder = try NativeToolEvalSandbox.scratch("chat-wait-")
        defer { try? FileManager.default.removeItem(at: folder) }
        let moment = try NativeToolEvalFiles.reserve(in: folder)
        let paths = try [first, second, whole].map { try write($0, to: folder, named: moment) }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        let kept = try JSONDecoder().decode(NativeToolEvalWaitReport.self, from: Data(contentsOf: paths[2].json))
        let keptText = try String(contentsOf: paths[2].markdown, encoding: .utf8)
        guard Set(paths.map(\.json)).count == 1, Set(paths.map(\.markdown)).count == 1, names.count == 2,
              names == [paths[2].json.lastPathComponent, paths[2].markdown.lastPathComponent].sorted(), kept == whole, keptText == whole.markdown else {
            throw NativeToolEvalError.check("the chat wait report was not rewritten in place after each load: \(names)")
        }
        var keeper = NativeToolEvalCheckpoint()
        var written: [Int] = []
        let outcomes = [true, false, true, false].enumerated().map { index, fails in
            keeper.keep {
                if fails { throw NativeToolEvalError.check("the folder is not writable") }
                written.append(index)
            }
        }
        guard outcomes.map({ $0 != nil }) == [true, false, false, false], written == [1, 3] else {
            throw NativeToolEvalError.check("a failed write of the results so far stopped later ones or was reported twice: \(outcomes) \(written)")
        }
    }

    static func windowChecks() async throws {
        let clock = NativeToolEvalSetClock()
        clock.advance(100)
        let moments: [Double] = [99, 102, 106, 109, 111]
        var settles: [Double] = [104]
        let reading = await hold(level: 1, seconds: 10, now: { clock.now }, unsettled: { settles.filter { $0 > clock.now }.count },
                                 start: { _, _ in
                                     clock.advance(1)
                                     settles.append(clock.now + 100)
                                     return .started
                                 }, pause: { _ in clock.advance(1) }, turns: { from, to in moments.filter { $0 >= from && $0 <= to }.count })
        var loaded = NativeToolEvalWaitWork(level: 1)
        loaded.turnsAlone = reading.turns
        loaded.aloneSeconds = reading.seconds
        loaded.aloneStarted = reading.started
        loaded.aloneLoaded = reading.held
        loaded.aloneFullSeconds = reading.fullSeconds
        loaded.aloneWindow = 10
        loaded.turnsSampled = 6
        loaded.sampledSeconds = 20
        guard reading.held, reading.started == 1, reading.turns == 3, abs(reading.seconds - 10) < 0.000001, settles.count == 2,
              abs(reading.fullSeconds - 9) < 0.000001, loaded.fullLoad == "9 s of 10 s",
              loaded.aloneRate == NativeToolEvalWaitWork.rate(3, 10), loaded.aloneRate == "18.0 a minute",
              NativeToolEvalWaitWork.rate(loaded.turnsSampled, loaded.sampledSeconds) == "18.0 a minute" else {
            throw NativeToolEvalError.check("the no-chat window did not replace work that ended, or counted turns outside it: \(reading)")
        }
        let stuck = NativeToolEvalSetClock()
        var tries = 0
        let lost = await hold(level: 1, seconds: 10, now: { stuck.now }, unsettled: { 0 }, start: { _, _ in
            tries += 1
            stuck.advance(2)
            return .failed
        }, pause: { _ in stuck.advance(1) }, turns: { _, _ in 4 })
        var unloaded = NativeToolEvalWaitWork(level: 1)
        unloaded.turnsAlone = lost.turns
        unloaded.aloneSeconds = lost.seconds
        unloaded.aloneLoaded = lost.held
        unloaded.aloneWindow = 10
        let shown = NativeToolEvalWaitReport(model: "scripted", host: "localhost", revision: "selftest", started: "now", needed: 1, samples: [],
                                             work: [NativeToolEvalWaitWork(level: 0), loaded, unloaded]).markdown
        guard !lost.held, tries == 1, unloaded.aloneRate == "not measured",
              shown.contains("| 18.0 a minute | 9 s of 10 s | 1 |"), shown.contains("| not measured | not recorded | not counted |"),
              shown.contains("Time at full load in the no-chat window"),
              shown.contains("Turns with no chat are counted over a fixed 10 second window at each load"),
              NativeToolEvalWaitReport.span(180) == "3 minute" else {
            throw NativeToolEvalError.check("a no-chat window that could not keep its load still gave a rate, or the table did not name the window: \(shown)")
        }
        let late = NativeToolEvalSetClock()
        late.advance(100)
        var lateSettles: [Double] = [104]
        var lateTries = 0
        let lateTurns: [Double] = [102, 106, 111, 112]
        let crossed = await hold(level: 1, seconds: 10, now: { late.now }, unsettled: { lateSettles.filter { $0 > late.now }.count },
                                 start: { deadline, _ in
                                     lateTries += 1
                                     var spent = 0.0
                                     while late.now < deadline, spent < 10 {
                                         late.advance(1)
                                         spent += 1
                                     }
                                     guard spent >= 10, late.now <= deadline else { return .cutOff }
                                     lateSettles.append(late.now + 100)
                                     return .started
                                 }, pause: { _ in late.advance(1) }, turns: { from, to in lateTurns.filter { $0 >= from && $0 <= to }.count })
        var crossedWork = NativeToolEvalWaitWork(level: 1)
        crossedWork.turnsAlone = crossed.turns
        crossedWork.aloneSeconds = crossed.seconds
        crossedWork.aloneLoaded = crossed.held
        crossedWork.aloneFullSeconds = crossed.fullSeconds
        guard crossed.held, crossed.started == 0, lateTries == 1, late.now <= 111, crossed.turns == 2, abs(crossed.seconds - 10) < 0.000001,
              abs(crossed.fullSeconds - 4) < 0.000001, crossedWork.aloneRate == "12.0 a minute", crossedWork.fullLoad == "4 s of 10 s" else {
            throw NativeToolEvalError.check("a replacement cut off by the end of the no-chat window was counted, ran past it, dropped the rate or misread the time at full load: \(crossed) at \(late.now)")
        }
        let over = NativeToolEvalSetClock()
        over.advance(100)
        var overSettles: [Double] = [104]
        let overrun = await hold(level: 1, seconds: 10, now: { over.now }, unsettled: { overSettles.filter { $0 > over.now }.count },
                                 start: { deadline, _ in
                                     while over.now < deadline { over.advance(1) }
                                     over.advance(0.25)
                                     overSettles.append(over.now + 100)
                                     return .started
                                 }, pause: { _ in over.advance(1) }, turns: { _, _ in 0 })
        guard overrun.held, overrun.started == 0, abs(overrun.seconds - 10) < 0.000001, abs(over.now - 110.25) < 0.000001 else {
            throw NativeToolEvalError.check("a replacement reported as started just after the no-chat window ended was counted: \(overrun)")
        }
        let early = NativeToolEvalSetClock()
        early.advance(100)
        var earlySettles: [Double] = [104]
        let inside = await hold(level: 1, seconds: 10, now: { early.now }, unsettled: { earlySettles.filter { $0 > early.now }.count },
                                start: { _, observe in
                                    early.advance(1)
                                    earlySettles.append(early.now + 100)
                                    await observe(earlySettles.filter { $0 > early.now }.count)
                                    while early.now < 108 {
                                        early.advance(1)
                                        await observe(earlySettles.filter { $0 > early.now }.count)
                                    }
                                    return .started
                                }, pause: { _ in early.advance(1) }, turns: { _, _ in 0 })
        let cut = NativeToolEvalSetClock()
        cut.advance(100)
        var cutSettles: [Double] = [104]
        let reachedEnd = await hold(level: 1, seconds: 10, now: { cut.now }, unsettled: { cutSettles.filter { $0 > cut.now }.count },
                                    start: { deadline, observe in
                                        cut.advance(1)
                                        cutSettles.append(cut.now + 100)
                                        await observe(cutSettles.filter { $0 > cut.now }.count)
                                        while cut.now < deadline {
                                            cut.advance(1)
                                            await observe(cutSettles.filter { $0 > cut.now }.count)
                                        }
                                        return .cutOff
                                    }, pause: { _ in cut.advance(1) }, turns: { _, _ in 0 })
        guard inside.held, inside.started == 1, abs(inside.fullSeconds - 9) < 0.000001,
              reachedEnd.held, reachedEnd.started == 0, abs(reachedEnd.fullSeconds - 9) < 0.000001, cut.now <= 110 else {
            throw NativeToolEvalError.check("time at full load left out a replacement that was running before its request finished: \(inside) \(reachedEnd)")
        }
        let shared = NativeToolEvalSetClock()
        shared.advance(100)
        var probe = NativeToolEvalWindowProbe(settles: [104])
        let sameState = await hold(level: 1, seconds: 10, now: { shared.now }, unsettled: { probe.unsettled(at: shared.now) },
                                   start: { _, observe in await NativeToolEvalWindowProbe.replace(&probe, clock: shared, observe: observe) },
                                   pause: { _ in shared.advance(1) }, turns: { _, _ in 0 })
        guard sameState.held, sameState.started == 1, abs(sameState.fullSeconds - 9) < 0.000001 else {
            throw NativeToolEvalError.check("a replacement that changes the state the window also reads lost time at full load: \(sameState)")
        }
        let budget = NativeToolEvalSetClock()
        let deadline = 50.0
        budget.advance(deadline - 0.03)
        var naps: [Double] = []
        let met = await waitUntil(deadline, poll: 0.1, now: { budget.now }, sleep: { step in
            naps.append(step)
            budget.advance(step)
        }, done: { false })
        guard !met, naps.count == 1, abs((naps.first ?? 0) - 0.03) < 0.000001, budget.now <= deadline + 0.000001,
              pace(0.1, until: 10, now: 10.5) == 0, pace(0.1, until: 10, now: 9) == 0.1 else {
            throw NativeToolEvalError.check("a wait with less than one poll step left slept past its deadline: \(naps) at \(budget.now)")
        }
        let steady = NativeToolEvalSetClock()
        let full = await hold(level: 3, seconds: 10, now: { steady.now }, unsettled: { 3 }, start: { _, _ in .failed }, pause: { _ in steady.advance(1) },
                              turns: { _, _ in 5 })
        guard full.held, full.started == 0, abs(full.fullSeconds - 10) < 0.000001, abs(full.seconds - 10) < 0.000001 else {
            throw NativeToolEvalError.check("a no-chat window with no gaps did not report full load for the whole window: \(full)")
        }
        var older = try JSONSerialization.jsonObject(with: JSONEncoder().encode(NativeToolEvalWaitReport(model: "scripted", host: "localhost", revision: "selftest",
            started: "now", needed: 1, samples: [], work: [loaded], levelsDone: [0, 1]))) as? [String: Any] ?? [:]
        older.removeValue(forKey: "levelsDone")
        older["work"] = (older["work"] as? [[String: Any]] ?? []).map { entry in
            entry.filter { !["aloneWindow", "aloneStarted", "aloneLoaded", "aloneFullSeconds"].contains($0.key) }
        }
        let decoded = try JSONDecoder().decode(NativeToolEvalWaitReport.self, from: JSONSerialization.data(withJSONObject: older))
        guard decoded.levelsDone == nil, decoded.work.first?.aloneWindow == nil, decoded.work.first?.aloneLoaded == nil,
              decoded.work.first?.turnsAlone == 3, !decoded.partial else {
            throw NativeToolEvalError.check("an older chat wait report without the window fields did not read back")
        }
    }
}
