import Foundation

struct NativeToolEvalInstant: Codable, Equatable, Sendable {
    let uptime: Double
    let wall: Double

    static func now() -> NativeToolEvalInstant {
        NativeToolEvalInstant(uptime: ProcessInfo.processInfo.systemUptime, wall: Date().timeIntervalSince1970)
    }
}

struct NativeToolEvalTiming: Codable, Equatable, Sendable {
    static let prefix = "tool-eval-timing "

    var caseID: String
    var run: Int
    var conversationID: String
    var moment: String? = nil
    var sent: NativeToolEvalInstant? = nil
    var firstText: NativeToolEvalInstant? = nil
    var stopPressed: NativeToolEvalInstant? = nil
    var stopReturned: NativeToolEvalInstant? = nil
    var lastTextChange: NativeToolEvalInstant? = nil
    var ended: NativeToolEvalInstant? = nil
    var textLengthAtStop: Int? = nil
    var textLengthAtEnd: Int? = nil
    var wordsAtEnd: Int? = nil
    var searchCalls: Int? = nil
    var rounds: Int? = nil
    var state: String? = nil
    var failure: String? = nil

    var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    var line: String { Self.prefix + json }

    static func words(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }
}

@MainActor
final class NativeToolEvalTimer {
    private(set) var timing: NativeToolEvalTiming
    private(set) var replyID: UUID?
    private(set) var turnID: UUID?
    private var lastText = ""

    init(caseID: String, run: Int, conversationID: String, moment: String? = nil) {
        timing = NativeToolEvalTiming(caseID: caseID, run: run, conversationID: conversationID, moment: moment)
    }

    func start(replyID: UUID, turnID: UUID) {
        guard self.replyID == nil else { return }
        timing.sent = .now()
        self.replyID = replyID
        self.turnID = turnID
    }

    func text(_ store: ChatStore) -> String {
        guard let replyID else { return "" }
        return store.conversations.first { $0.id == timing.conversationID }?.messages.first { $0.id == replyID }?.text ?? ""
    }

    func hasEnded(_ store: ChatStore) -> Bool {
        guard let turnID, !store.isSchedulingTurns, store.turnExecutions[turnID] == nil,
              let saved = store.conversationTurns.first(where: { $0.id == turnID }) else { return false }
        return saved.state == .complete || saved.state == .interrupted || saved.state == .stopped
    }

    func note(_ store: ChatStore) {
        guard replyID != nil else { return }
        let now = NativeToolEvalInstant.now()
        let shown = text(store)
        if shown != lastText {
            lastText = shown
            timing.lastTextChange = now
        }
        if timing.firstText == nil, !shown.isEmpty { timing.firstText = now }
        if timing.ended == nil, hasEnded(store) { timing.ended = now }
    }

    func pressing(_ store: ChatStore) {
        note(store)
        timing.textLengthAtStop = text(store).count
        timing.stopPressed = .now()
    }

    func returned() {
        timing.stopReturned = .now()
    }

    func finish(_ repository: LocalChatRepository, words: Bool = false, searches: Bool = false) {
        guard let replyID else { return }
        let saved = ((try? repository.messages(conversationID: timing.conversationID)) ?? []).first { $0.id == replyID }
        let text = saved?.text ?? ""
        timing.textLengthAtEnd = text.count
        if words { timing.wordsAtEnd = NativeToolEvalTiming.words(text) }
        let activities = saved?.toolActivities ?? []
        timing.rounds = activities.map(\.round).max() ?? 0
        if searches { timing.searchCalls = activities.filter { $0.name == NativeWebTools.searchToolName }.count }
        timing.state = saved?.state.rawValue
        timing.failure = saved?.failure
    }

    func report(live: Bool) {
        guard live else { return }
        print(timing.line)
    }
}
