import Foundation

struct NativeSpokenAskLoosening: Equatable, Sendable {
    var ruleIDs: [String]
    var action: NativeActionClass
    var askedMessageID: String?
    var createdAt: Date
}

final class NativeAskFirstMark: @unchecked Sendable {
    private let lock = NSLock()
    private var marked = false

    var isSet: Bool { lock.withLock { marked } }

    func set() { lock.withLock { marked = true } }
}

enum NativeSpokenAskChange: Equatable, Sendable {
    case none
    case tighten([NativeActionClass])
    case confirmLoosening(NativeSpokenAskLoosening)
}

enum NativeSpokenAsk {
    static let prefix = "spoken:"

    static func isSpoken(_ record: NativeRuleRecord) -> Bool {
        guard record.origin == .chat, record.effect == .ask, record.scope == .everywhere, record.toolID == nil, record.target == nil,
              let action = record.action, let message = record.originMessageID, !message.isEmpty else { return false }
        return record.originToolCallID == discriminator(action)
    }

    static func discriminator(_ action: NativeActionClass) -> String {
        prefix + action.rawValue
    }

    static func record(_ action: NativeActionClass, conversationID: String, messageID: String, quote: String?, now: Date = Date()) -> NativeRuleRecord {
        NativeRuleRecord(scope: .everywhere, action: action, effect: .ask, statement: RuleRows.chatSentence(action, .ask),
                         origin: .chat, originConversationID: conversationID, originMessageID: messageID,
                         originToolCallID: discriminator(action), quote: quote, createdAt: now)
    }

    @discardableResult
    static func save(_ kinds: [NativeActionClass], conversationID: String, messageID: String, quote: String?,
                     store: NativeRuleRecordStore) throws -> [NativeRuleRecord] {
        var seen: Set<NativeActionClass> = []
        var saved: [NativeRuleRecord] = []
        for action in kinds where seen.insert(action).inserted {
            saved.append(try store.add(record(action, conversationID: conversationID, messageID: messageID, quote: quote, now: store.now())))
        }
        return saved
    }

    static func standing(_ records: [NativeRuleRecord], at now: Date) -> [NativeRuleRecord] {
        records.filter { isSpoken($0) && $0.isLive(at: now) }
    }

    static func standing(for action: NativeActionClass, in records: [NativeRuleRecord], context: NativeRuleContext?, at now: Date) -> NativeRuleRecord? {
        standing(records, at: now)
            .filter { $0.action == action && $0.scope.applies(in: context) }
            .sorted(by: NativeRuleMatcher.precedes)
            .first
    }

    @discardableResult
    static func remove(ids: [String], store: NativeRuleRecordStore) throws -> Int {
        let spoken = try ids.filter { id in try store.record(id: id).map(isSpoken) ?? false }
        return try store.revoke(ids: spoken)
    }

    static func change(wanted: NativeRuleChoice, action: NativeActionClass, records: [NativeRuleRecord],
                       askedMessageID: String? = nil, at now: Date = Date()) -> NativeSpokenAskChange {
        let standing = standing(records, at: now).filter { $0.action == action }
        if wanted.strictness >= NativeRuleChoice.ask.strictness {
            return standing.isEmpty ? .tighten([action]) : .none
        }
        guard !standing.isEmpty else { return .none }
        return .confirmLoosening(NativeSpokenAskLoosening(ruleIDs: standing.map(\.id), action: action, askedMessageID: askedMessageID, createdAt: now))
    }

    @discardableResult
    static func settle(_ loosening: NativeSpokenAskLoosening, confirmed: Bool, store: NativeRuleRecordStore) throws -> Int {
        guard confirmed else { return 0 }
        return try remove(ids: loosening.ruleIDs, store: store)
    }
}
