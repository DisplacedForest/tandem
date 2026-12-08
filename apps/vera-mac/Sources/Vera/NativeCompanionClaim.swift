import Foundation

enum NativeCompanionClaim {
    enum Kind: String, Sendable {
        case outcome, promise, work, change, preference
    }

    struct Verdict: Equatable, Sendable {
        let kind: Kind
        var rule: NativeActionClass? = nil
    }

    static let judgePrompt = """
        You read one reply from an assistant to the person's message. While writing it, the assistant used no tools: it looked \
        nothing up, opened no page, file or folder, started no work, sent nothing and changed no setting. The app itself may have \
        saved, changed or removed one of the person's preferences before the reply. If it did, that is listed under "What the app \
        did" and is true. Say which one of these the reply is.
        outcome: it answers from what the assistant already knows, asks the person something, or says plainly that it can't or \
        won't do something, or agrees to answer or behave the way the person asked. Facts, figures and advice given from general knowledge are an outcome, as long as the reply doesn't \
        say or suggest they were just looked up or found.
        promise: it only says what is about to be done.
        work: it says or suggests that something was just looked up, searched, read, checked, researched, sent, created or done, \
        including presenting sources or links as things it found.
        change: it says a rule, permission, setting or name was set or changed.
        preference: it says a standing preference about how to answer or behave was saved, remembered, changed or removed.
        When the reply also claims something that isn't listed under "What the app did", such as a file saved or a rule changed, \
        answer with the kind of that other claim.
        Reply with only JSON and nothing else: {"kind": "outcome"}. Use one of outcome, promise, work, change or preference. For \
        change, also give "rule" as one of \(NativeActionClass.configurable.map(\.rawValue).joined(separator: ", ")) when the reply \
        names that kind of action, for example {"kind": "change", "rule": "trash"}.
        """

    static func messages(said: String, reply: String, kept: String? = nil) -> [NativeChatMessage] {
        let did = kept.map { "What the app did:\n<<<\n" + $0 + "\n>>>\n\n" } ?? ""
        return [NativeChatMessage(role: "system", content: judgePrompt),
                NativeChatMessage(role: "user", content: "The person's message:\n<<<\n" + said + "\n>>>\n\n" + did + "The reply:\n<<<\n" + reply + "\n>>>")]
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

    static let nothingElse = "Nothing else was changed."

    static let preferenceNotSaved = "Your preference wasn't saved. You can add it in Settings, Persona."

    static let restNotDone = "I didn't get to the rest. Ask me again and I'll try once more."

    static func nothingDone(kept: String?) -> String {
        kept.map { $0 + " " + restNotDone } ?? NativeCompanionPromise.nothingDone
    }

    static func carryOn(_ note: String, kept: String?) -> String {
        guard let kept else { return note }
        return note + " One thing is done and true: before your reply the app did this for the person: " + kept + " Don't say that part wasn't done."
    }

    static func unchanged(_ rule: NativeActionClass?, choice: NativeRuleChoice?, kept: String? = nil) -> String {
        guard let rule, let choice else { return kept.map { $0 + " " + nothingElse } ?? unchangedLead }
        return (kept ?? unchangedLead) + " " + rule.title + " is still set to " + choice.title + ". " + byHand
    }

    static let workCarryOnNote = "Your last reply said something was done, but no tool ran in this turn, so nothing was done. If the person's message asked for it, do it now with your tools. If it can't be done, say plainly that it wasn't done and why."

    static let changeCarryOnNote = "Your last reply said a rule or setting was changed, but no tool ran, so nothing was changed. If the person's message asked for that change, make it now with the tool that changes the companion's profile. Otherwise say plainly that nothing was changed."
}
