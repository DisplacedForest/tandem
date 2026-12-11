import Foundation

struct NativeSpokenAskOutcome: Equatable, Sendable {
    var decision: NativeRuleDecision
    var resolution: NativeRuleResolution?
    var authorizedBy: [String]
    var rule: NativeRuleRecord?
}

extension NativeRuleResolver {
    func decideUnderSpokenAsk(_ query: NativeRuleQuery, honoringLimitedUse: Bool) -> NativeSpokenAskOutcome {
        guard let rule = NativeSpokenAsk.standing(for: query.action, in: records, context: context, at: now) else {
            let resolved = resolve(query, honoringLimitedUse: honoringLimitedUse)
            return NativeSpokenAskOutcome(decision: resolved.decision, resolution: resolved.resolution, authorizedBy: resolved.authorizedBy, rule: nil)
        }
        let settled = settle(query, honoringLimitedUse: honoringLimitedUse)
        if settled.decision == .handOff || choice(for: query.action) == .handOff {
            return NativeSpokenAskOutcome(decision: .handOff, resolution: settled.resolution, authorizedBy: [], rule: rule)
        }
        let passed = settled.resolution.map { [$0.decidedBy] + $0.overridden } ?? []
        let resolution = NativeRuleResolution(decidedBy: rule, overridden: passed.filter { $0.id != rule.id && $0.effect != rule.effect })
        return NativeSpokenAskOutcome(decision: .ask, resolution: resolution, authorizedBy: [], rule: rule)
    }
}
