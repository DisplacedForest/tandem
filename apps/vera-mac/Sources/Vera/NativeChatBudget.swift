import Foundation

struct NativeModelWindow: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case reported
        case ceiling
    }

    let tokens: Int
    let source: Source
    var compactAt: Int? = nil

    static func reported(_ tokens: Int) -> NativeModelWindow { NativeModelWindow(tokens: tokens, source: .reported) }
    static func ceiling(_ tokens: Int) -> NativeModelWindow { NativeModelWindow(tokens: tokens, source: .ceiling) }

    func compacting(at point: Int?) -> NativeModelWindow {
        var window = self
        window.compactAt = point.flatMap { $0 > 0 ? $0 : nil }
        return window
    }

    static func resolved(reported: Int?, ceiling: Int?) -> NativeModelWindow? {
        let served = reported.flatMap { $0 > 0 ? NativeModelWindow.reported($0) : nil }
        let capped = ceiling.flatMap { $0 > 0 ? NativeModelWindow.ceiling($0) : nil }
        guard let served else { return capped }
        guard let capped else { return served }
        return capped.tokens < served.tokens ? capped : served
    }
}

final class NativeCompactPoint: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: Int?

    var value: Int? {
        get { lock.lock(); defer { lock.unlock() }; return tokens }
        set { lock.lock(); tokens = newValue.flatMap { $0 > 0 ? $0 : nil }; lock.unlock() }
    }
}

struct NativeChatBudget: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case reported
        case ceiling
        case unknown
    }

    static let imageBytes = 4_096
    static let defaultCompactRoomDivisor = 2
    static let defaultCompactMostTokens = 24_000
    static let defaultCompactHeadroomTokens = 6_000
    static let compactRoomDivisorSetting = "VERA_COMPACT_ROOM_DIVISOR"
    static let compactMostTokensSetting = "VERA_COMPACT_MOST_TOKENS"
    static let compactHeadroomTokensSetting = "VERA_COMPACT_HEADROOM_TOKENS"
    static let compactRoomDivisor = configured(compactRoomDivisorSetting, defaultCompactRoomDivisor, ProcessInfo.processInfo.environment)
    static let compactMostTokens = configured(compactMostTokensSetting, defaultCompactMostTokens, ProcessInfo.processInfo.environment)
    static let compactHeadroomTokens = configured(compactHeadroomTokensSetting, defaultCompactHeadroomTokens, ProcessInfo.processInfo.environment)

    static func configured(_ name: String, _ fallback: Int, _ environment: [String: String]) -> Int {
        guard let raw = environment[name]?.trimmingCharacters(in: .whitespacesAndNewlines), let value = Int(raw), value > 0 else { return fallback }
        return value
    }

    static func compactDefault(room: Int, fixed: Int = 0, divisor: Int = compactRoomDivisor, most: Int = compactMostTokens,
                               headroom: Int = compactHeadroomTokens) -> Int {
        let share = min(most, room / NativeResourcePolicy.charactersPerToken / divisor)
        let floor = fixed > 0 ? fixed / NativeResourcePolicy.charactersPerToken + headroom : 0
        return max(1, share, floor)
    }

    let windowTokens: Int?
    let source: Source
    let replyTokens: Int?
    let room: Int?
    let compactTokens: Int?
    let system: Int
    let rules: Int
    let tools: Int
    let history: Int
    let results: Int
    let latest: Int

    var used: Int { system + rules + tools + history + results + latest }
    var earlier: Int { history + results }
    var free: Int? { room.map { $0 - used } }
    var over: Bool { room.map { used > $0 } ?? false }
    var windowBytes: Int? { windowTokens.map(Self.bytes) }
    var compactRoom: Int? {
        guard let compactTokens else { return nil }
        let point = Self.bytes(tokens: compactTokens)
        return room.map { min(point, $0) } ?? point
    }
    var pastCompact: Bool { compactRoom.map { used > $0 } ?? false }

    func choosing(_ point: Int?) -> NativeChatBudget {
        let chosen = point.flatMap { $0 > 0 ? $0 : nil }
        let resolved: Int?
        if let windowTokens, let room {
            resolved = min(chosen ?? Self.compactDefault(room: room, fixed: system + rules + tools), windowTokens)
        } else {
            resolved = chosen
        }
        return NativeChatBudget(windowTokens: windowTokens, source: source, replyTokens: replyTokens, room: room, compactTokens: resolved,
                                system: system, rules: rules, tools: tools, history: history, results: results, latest: latest)
    }

    static func bytes(tokens: Int) -> Int {
        let (value, overflow) = tokens.multipliedReportingOverflow(by: NativeResourcePolicy.charactersPerToken)
        return overflow ? Int.max : value
    }

    static func room(_ contextTokens: Int, _ outputTokens: Int?) -> Int {
        let policy = NativeResourcePolicy(contextTokens: contextTokens, outputTokens: outputTokens, reasoning: false)
        guard let outputTokens, outputTokens > 0 else { return policy.promptBytes }
        return max(1, min(policy.promptBytes, (contextTokens - outputTokens) * NativeResourcePolicy.charactersPerToken))
    }

    static func reply(_ contextTokens: Int, _ outputTokens: Int?) -> Int {
        guard let outputTokens, outputTokens > 0 else { return contextTokens / NativeResourcePolicy.replyShareDivisor }
        return outputTokens
    }

    static func cost(_ message: NativeChatMessage) -> Int {
        message.content.utf8.count + message.images.count * imageBytes
            + message.toolCalls.reduce(0) { $0 + $1.name.utf8.count + $1.arguments.utf8.count }
    }

    static func cost(_ messages: [NativeChatMessage]) -> Int {
        messages.reduce(0) { $0 + cost($1) }
    }

    static func cost(_ schemas: [NativeToolSchema]) -> Int {
        schemas.reduce(0) { $0 + $1.name.utf8.count + $1.description.utf8.count + ((try? $1.parameters.piData())?.count ?? 0) }
    }

    static func measure(_ messages: [NativeChatMessage], schemas: [NativeToolSchema] = [], ruleBytes: Int = 0,
                        window: NativeModelWindow?, outputTokens: Int?, compactAt: Int? = nil) -> NativeChatBudget {
        let known = window.flatMap { $0.tokens > 0 ? $0 : nil }
        let opening = messages.first.flatMap { $0.role == "system" ? cost($0) : nil } ?? 0
        let rules = min(max(0, ruleBytes), opening)
        let lastUser = messages.lastIndex { $0.role == "user" }
        let latest = lastUser.map { cost(messages[$0]) } ?? 0
        let results = messages.reduce(0) { $0 + ($1.role == "tool" ? cost($1) : 0) }
        let chosen = compactAt.flatMap { $0 > 0 ? $0 : nil }
        let source: Source
        switch known?.source {
        case .reported: source = .reported
        case .ceiling: source = .ceiling
        case nil: source = .unknown
        }
        let fits = known.map { room($0.tokens, outputTokens) }
        let point = known.flatMap { window in fits.map { min(chosen ?? window.compactAt ?? compactDefault(room: $0, fixed: opening + cost(schemas)), window.tokens) } } ?? chosen
        return NativeChatBudget(
            windowTokens: known?.tokens, source: source,
            replyTokens: known.map { reply($0.tokens, outputTokens) },
            room: fits, compactTokens: point,
            system: opening - rules, rules: rules, tools: cost(schemas),
            history: cost(messages) - opening - latest - results, results: results, latest: latest)
    }
}
