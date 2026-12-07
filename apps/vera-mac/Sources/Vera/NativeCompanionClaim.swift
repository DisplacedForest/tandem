import Foundation

enum NativeCompanionClaim {
    enum Kind: String, Sendable {
        case outcome, promise, work, change
    }

    struct Verdict: Equatable, Sendable {
        let kind: Kind
        var rule: NativeActionClass? = nil
    }

    static let judgePrompt = """
        You read one reply from an assistant to the person's message. While writing it, the assistant used no tools: it looked \
        nothing up, opened no page, file or folder, started no work, sent nothing and changed no setting. Say which one of these \
        the reply is.
        outcome: it answers from what the assistant already knows, asks the person something, or says plainly that it can't or \
        won't do something. Facts, figures and advice given from general knowledge are an outcome, as long as the reply doesn't \
        say or suggest they were just looked up or found.
        promise: it only says what is about to be done.
        work: it says or suggests that something was just looked up, searched, read, checked, researched, sent, created or done, \
        including presenting sources or links as things it found.
        change: it says a rule, permission, setting, name or preference was set or changed.
        Reply with only JSON and nothing else: {"kind": "outcome"}. Use one of outcome, promise, work or change. For \
        change, also give "rule" as one of \(NativeActionClass.configurable.map(\.rawValue).joined(separator: ", ")) when the reply \
        names that kind of action, for example {"kind": "change", "rule": "trash"}.
        """

    static func messages(said: String, reply: String) -> [NativeChatMessage] {
        [NativeChatMessage(role: "system", content: judgePrompt),
         NativeChatMessage(role: "user", content: "The person's message:\n<<<\n" + said + "\n>>>\n\nThe reply:\n<<<\n" + reply + "\n>>>")]
    }

    static func isJudge(_ content: String?) -> Bool {
        content == judgePrompt
    }

    static func parse(_ reply: String) -> Verdict? {
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            text = text.components(separatedBy: "\n").dropFirst().filter { !$0.hasPrefix("```") }.joined(separator: "\n")
        }
        guard let data = text.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard Set(object.keys).isSubset(of: ["kind", "rule"]), let raw = object["kind"] as? String, let kind = Kind(rawValue: raw) else { return nil }
        var verdict = Verdict(kind: kind)
        if kind == .change, let rule = object["rule"] as? String {
            verdict.rule = NativeActionClass(rawValue: rule).flatMap { NativeActionClass.configurable.contains($0) ? $0 : nil }
        }
        return verdict
    }

    static let unchangedLead = "Nothing was changed."

    static let byHand = "You can change it in Settings, Rules."

    static func unchanged(_ rule: NativeActionClass?, choice: NativeRuleChoice?) -> String {
        guard let rule, let choice else { return unchangedLead }
        return unchangedLead + " " + rule.title + " is still set to " + choice.title + ". " + byHand
    }

    static let workCarryOnNote = "Your last reply said something was done, but no tool ran in this turn, so nothing was done. If the person's message asked for it, do it now with your tools. If it can't be done, say plainly that it wasn't done and why."

    static let changeCarryOnNote = "Your last reply said a rule or setting was changed, but no tool ran, so nothing was changed. If the person's message asked for that change, make it now with the tool that changes the companion's profile. Otherwise say plainly that nothing was changed."
}
