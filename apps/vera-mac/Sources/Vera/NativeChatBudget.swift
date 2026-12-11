import Foundation

struct NativeModelWindow: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case reported
        case ceiling
    }

    let tokens: Int
    let source: Source

    static func reported(_ tokens: Int) -> NativeModelWindow { NativeModelWindow(tokens: tokens, source: .reported) }
    static func ceiling(_ tokens: Int) -> NativeModelWindow { NativeModelWindow(tokens: tokens, source: .ceiling) }

    static func resolved(reported: Int?, ceiling: Int?) -> NativeModelWindow? {
        let served = reported.flatMap { $0 > 0 ? NativeModelWindow.reported($0) : nil }
        let capped = ceiling.flatMap { $0 > 0 ? NativeModelWindow.ceiling($0) : nil }
        guard let served else { return capped }
        guard let capped else { return served }
        return capped.tokens < served.tokens ? capped : served
    }
}

struct NativeChatBudget: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case reported
        case ceiling
        case unknown
    }

    static let imageBytes = 4_096

    let windowTokens: Int?
    let source: Source
    let replyTokens: Int?
    let room: Int?
    let system: Int
    let rules: Int
    let tools: Int
    let history: Int
    let latest: Int

    var used: Int { system + rules + tools + history + latest }
    var free: Int? { room.map { $0 - used } }
    var over: Bool { room.map { used > $0 } ?? false }
    var windowBytes: Int? { windowTokens.map(Self.bytes) }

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
                        window: NativeModelWindow?, outputTokens: Int?) -> NativeChatBudget {
        let known = window.flatMap { $0.tokens > 0 ? $0 : nil }
        let opening = messages.first.flatMap { $0.role == "system" ? cost($0) : nil } ?? 0
        let rules = min(max(0, ruleBytes), opening)
        let lastUser = messages.lastIndex { $0.role == "user" }
        let latest = lastUser.map { cost(messages[$0]) } ?? 0
        let source: Source
        switch known?.source {
        case .reported: source = .reported
        case .ceiling: source = .ceiling
        case nil: source = .unknown
        }
        return NativeChatBudget(
            windowTokens: known?.tokens, source: source,
            replyTokens: known.map { reply($0.tokens, outputTokens) },
            room: known.map { room($0.tokens, outputTokens) },
            system: opening - rules, rules: rules, tools: cost(schemas),
            history: cost(messages) - opening - latest, latest: latest)
    }
}
