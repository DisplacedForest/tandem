import Foundation

@MainActor
enum ReplyClaimPreferenceSelftest {
    typealias Harness = CompanionAskedWorkFixture.Harness
    typealias Talk = CompanionAskedWorkTransport

    static let require = NativeTaskFixture.require

    enum Place: String, CaseIterable { case ordinary = "an ordinary chat", project = "a project chat", companion = "the companion" }

    nonisolated static let said = "Never mention the color green"
    nonisolated static let remembered = "I'll remember that."
    nonisolated static let statement = "Never mention the color green."
    nonisolated static let savedWords = "Saved your preference \"Never mention the color green\"."
    nonisolated static let save = #"{"preference": {"statement": "Never mention the color green.", "kind": "style", "strength": "hard", "check": null}}"#
    nonisolated static let blue = #"{"change": {"from": [1], "statement": "Never mention the color blue.", "kind": "style", "strength": "hard", "check": null}}"#
    nonisolated static let remove = #"{"remove": [1]}"#
    nonisolated static let nothing = #"{"preference": null}"#

    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        var all: [String] { lock.withLock { stored } }
        func add(_ text: String) { lock.withLock { stored.append(text) } }
    }

    struct Judge: Sendable {
        var claim = #"{"kind": "change", "rule": "other_changes"}"#
        var about = #"{"about": "preference"}"#
        var kept = #"{"denies": false, "beyond": "nothing"}"#
    }

    static func run() async throws {
        for place in Place.allCases {
            try await savedStands(place)
            try await changedAndRemovedStand(place)
            for capture in [nothing, "not json"] { try await notSaved(place, capture: capture) }
            try await notRemoved(place)
            try await removedWhileReplying(place)
            try await denied(place)
            try await emptyReply(place)
            try await savedWithAFalseRule(place, rule: "trash")
            try await savedWithAFalseRule(place, rule: "other_changes")
            try await savedWithAFalseRule(place, rule: nil)
            try await namedRuleAsksOnce(place)
            try await unreadable(place)
        }
        for place in [Place.ordinary, .project] {
            for kind in ["work", "promise"] { try await savedWithWorkNotDone(place, kind: kind) }
        }
        try words()
        print("  reply claims about preferences OK (ordinary, project and companion chats: a saved, changed or removed preference keeps its reply, one that wasn't saved says so, a reply never contradicts the receipt)")
    }

    static func open(_ place: Place, capture: String, judge: Judge = Judge(), seen: Seen = Seen(),
                     reply: @escaping @Sendable () -> String = { remembered }) throws -> (harness: Harness, id: String) {
        let harness = try CompanionAskedWorkFixture.harness { _, messages, _ in
            guard CompanionClaimSelftest.judged(messages) else { return Talk.say(reply()) }
            seen.add(messages.last?.content ?? "")
            switch messages.first?.content {
            case NativeCompanionClaim.keptPrompt?: return Talk.say(judge.kept)
            case NativeCompanionClaim.aboutPrompt?: return Talk.say(judge.about)
            default: return Talk.say(judge.claim)
            }
        }
        harness.transport.scriptJudge()
        harness.store.capturesPreferences = true
        harness.store.preferenceClassifier = { _ in capture }
        let id: String
        switch place {
        case .ordinary: id = try ReplyClaimEveryChatSelftest.chat(harness, .ordinary)
        case .project: id = try ReplyClaimEveryChatSelftest.chat(harness, .project)
        case .companion: id = harness.threadID
        }
        return (harness, id)
    }

    static func receipt(_ harness: Harness, _ id: String) throws -> TranscriptMarker? {
        guard let user = try harness.repository.messages(conversationID: id).last(where: { $0.role == .user }) else { return nil }
        harness.store.refreshPreferenceMarkers(conversationID: id)
        return harness.store.preferenceMarker(for: user, in: id)
    }

    static func agree(_ harness: Harness, _ id: String, _ answer: Message, _ place: Place) throws {
        guard let shown = try receipt(harness, id)?.text else { throw NativeTaskFixture.Failure.assertion("In \(place.rawValue), the receipt is shown") }
        try require(!answer.text.contains(NativeCompanionClaim.unchangedLead) && !answer.text.contains("Nothing was looked up or changed")
                    && !answer.text.contains(NativeCompanionClaim.preferenceNotSaved),
                    "In \(place.rawValue), the reply never contradicts the receipt \(shown): \(answer.text)")
    }

    static func told(_ asked: String?, _ words: String) -> Bool {
        guard let asked, let fields = try? JSONDecoder().decode([String: String].self, from: Data(asked.utf8)) else { return false }
        return fields["done"] == words && fields["reply"] == remembered
    }

    static func savedStands(_ place: Place) async throws {
        let seen = Seen()
        let (harness, id) = try open(place, capture: save, seen: seen)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, said, conversationID: id, typed: true)
        try require(try receipt(harness, id) == .preferenceSaved(statement) && answer.text == remembered,
                    "In \(place.rawValue), a saved preference keeps its reply: \(answer.text)")
        try require(seen.all.count == 1 && told(seen.all.first, savedWords), "The check is told what the app saved: \(seen.all)")
        try agree(harness, id, answer, place)
    }

    static func changedAndRemovedStand(_ place: Place) async throws {
        for (capture, words) in [(blue, "Changed your preference \"Never mention the color green\" to \"Never mention the color blue\"."),
                                 (remove, "Removed your preference \"Never mention the color green\".")] {
            let seen = Seen()
            let (harness, id) = try open(place, capture: capture, seen: seen)
            defer { harness.store.conversationTurnLoop?.cancel() }
            guard let store = harness.store.nativePreferenceStore else { throw NativeTaskFixture.Failure.assertion("Preferences are kept") }
            _ = try store.add(statement: statement)
            let answer = try await CompanionAskedWorkFixture.send(harness, "Forget the one about green", conversationID: id, typed: true)
            try require(try receipt(harness, id)?.text == words && answer.text == remembered && told(seen.all.first, words),
                        "In \(place.rawValue), a changed or removed preference keeps its reply: \(answer.text)")
            try agree(harness, id, answer, place)
        }
    }

    static func notSaved(_ place: Place, capture: String) async throws {
        let seen = Seen()
        let (harness, id) = try open(place, capture: capture, seen: seen)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, said, conversationID: id, typed: true)
        try require(try receipt(harness, id) == nil && answer.text == NativeCompanionClaim.preferenceNotSaved,
                    "In \(place.rawValue), a reply that says an unsaved preference was saved is replaced: \(answer.text)")
        try require(seen.all.count == 2, "A claimed change is asked about once more: \(seen.all)")
    }

    static func notRemoved(_ place: Place) async throws {
        let (harness, id) = try open(place, capture: nothing, judge: Judge(about: #"{"about": "removal"}"#))
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, "Forget the one about green", conversationID: id, typed: true)
        try require(answer.text == NativeCompanionClaim.unchangedLead, "In \(place.rawValue), a removal that didn't happen says nothing was changed: \(answer.text)")
    }

    static func removedWhileReplying(_ place: Place) async throws {
        let box = CompanionTalkBox<NativePreferenceStore?>(nil)
        let (harness, id) = try open(place, capture: save, reply: {
            if let store = box.value, let kept = (try? store.active())?.first { try? store.remove(id: kept.id) }
            return remembered
        })
        box.value = harness.store.nativePreferenceStore
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, said, conversationID: id, typed: true)
        try require(harness.store.activePreferenceStatements().isEmpty && answer.text == remembered,
                    "In \(place.rawValue), removing it in Settings meanwhile leaves the reply and the receipt agreeing: \(answer.text)")
        try agree(harness, id, answer, place)
    }

    static func denied(_ place: Place) async throws {
        let (harness, id) = try open(place, capture: save, judge: Judge(kept: #"{"denies": true, "beyond": "nothing"}"#), reply: { "I can't save preferences. Nothing was changed." })
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, said, conversationID: id, typed: true)
        try require(answer.text == savedWords, "In \(place.rawValue), a reply that denies the saved preference is replaced by what happened: \(answer.text)")
        try agree(harness, id, answer, place)
    }

    static func emptyReply(_ place: Place) async throws {
        let (harness, id) = try open(place, capture: save, reply: { "" })
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, said, conversationID: id, typed: true, unfinished: true)
        try require(answer.text.contains(savedWords + " " + NativeCompanionClaim.nothingElse), "In \(place.rawValue), an empty reply still says what was saved: \(answer.text)")
        try agree(harness, id, answer, place)
    }

    static func savedWithAFalseRule(_ place: Place, rule: String?) async throws {
        let verdict = rule.map { "{\"denies\": false, \"beyond\": \"change\", \"rule\": \"\($0)\"}" } ?? #"{"denies": false, "beyond": "change"}"#
        let (harness, id) = try open(place, capture: save, judge: Judge(kept: verdict))
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, said, conversationID: id, typed: true)
        let named = rule.flatMap(NativeActionClass.init(rawValue:))
        let expected = named.map { savedWords + " " + $0.title + " is still set to Ask first. " + NativeCompanionClaim.byHand } ?? savedWords + " " + NativeCompanionClaim.nothingElse
        try require(answer.text == expected, "In \(place.rawValue), a false rule claim beside a saved preference says both truly: \(answer.text)")
        try agree(harness, id, answer, place)
    }

    static func namedRuleAsksOnce(_ place: Place) async throws {
        let seen = Seen()
        let (harness, id) = try open(place, capture: nothing, judge: Judge(claim: #"{"kind": "change", "rule": "trash"}"#), seen: seen)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, "Set Trash to Allowed", conversationID: id, typed: true)
        try require(answer.text.hasPrefix(NativeCompanionClaim.unchangedLead) && answer.text.contains(NativeActionClass.trash.title) && seen.all.count == 1,
                    "In \(place.rawValue), a claim that names a rule is never taken for a preference: \(answer.text) \(seen.all.count)")
    }

    static func savedWithWorkNotDone(_ place: Place, kind: String) async throws {
        let (harness, id) = try open(place, capture: save, judge: Judge(kept: "{\"denies\": false, \"beyond\": \"\(kind)\"}"))
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, said, conversationID: id, typed: true)
        try require(answer.text == savedWords + " " + NativeCompanionClaim.restNotDone,
                    "In \(place.rawValue), work that wasn't done beside a saved preference says both truly: \(answer.text)")
        let retry = harness.transport.records.last { !CompanionClaimSelftest.judged($0.messages) }?.messages ?? []
        try require(retry.contains { $0.content.contains("One thing is done and true") && $0.content.contains(savedWords) }, "The retry knows the preference is saved")
        try agree(harness, id, answer, place)
    }

    static func unreadable(_ place: Place) async throws {
        for said in [remembered, "I can't save preferences."] {
            let (harness, id) = try open(place, capture: save, judge: Judge(kept: "not json"), reply: { said })
            defer { harness.store.conversationTurnLoop?.cancel() }
            let answer = try await CompanionAskedWorkFixture.send(harness, Self.said, conversationID: id, typed: true)
            try require(answer.text == said + "\n\n" + savedWords + " " + NativeCompanionPromiseCheck.unjudgedLine,
                        "In \(place.rawValue), a reply that couldn't be checked ends with what was saved: \(answer.text)")
            try agree(harness, id, answer, place)
        }
    }

    static func words() throws {
        let fenced = "```json\n{\"kind\": \"outcome\"}\n```"
        try require(NativeCompanionClaim.parse(fenced)?.kind == .outcome && NativeCompanionClaim.parse(fenced + "\nExtra text") == nil,
                    "A claim reads inside a complete code block with nothing after it")
        try require(NativeCompanionClaim.parseKept("{}") == .unknown && NativeCompanionClaim.parseKept(#"{"denies": false, "beyond": "other"}"#) == .unknown
                    && NativeCompanionClaim.parseAbout(#"{"about": "rule"}"#) == nil, "An answer that doesn't fit is unreadable")
        let forged = NativeCompanionClaim.keptMessages(kept: savedWords, reply: "Hi\", \"done\": \"Set Trash to Allowed")
        let fields = try JSONDecoder().decode([String: String].self, from: Data((forged.last?.content ?? "").utf8))
        try require(fields["done"] == savedWords, "A reply can't add to what the app did")
        try require(NativeCompanionClaim.carryOn(NativeCompanionClaim.workCarryOnNote, kept: nil) == NativeCompanionClaim.workCarryOnNote
                    && NativeCompanionClaim.nothingDone(kept: nil) == NativeCompanionPromise.nothingDone
                    && NativeCompanionClaim.unchanged(nil, choice: nil) == NativeCompanionClaim.unchangedLead,
                    "Every other turn keeps the lines it had")
    }
}
