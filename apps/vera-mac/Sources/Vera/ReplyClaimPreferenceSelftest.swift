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

    static func run() async throws {
        for place in Place.allCases {
            try await savedStands(place)
            try await changedAndRemovedStand(place)
            for capture in [nothing, "not json"] { try await notSaved(place, capture: capture) }
            try await undoneBeforeTheCheck(place)
            try await savedWithAFalseRule(place, rule: "trash")
            try await savedWithAFalseRule(place, rule: "other_changes")
            try await savedWithAFalseRule(place, rule: nil)
            try await unreadable(place)
        }
        for place in [Place.ordinary, .project] {
            for kind in ["work", "promise"] { try await savedWithWorkNotDone(place, kind: kind) }
        }
        try words()
        print("  reply claims about preferences OK (ordinary, project and companion chats: a saved, changed or removed preference keeps its reply, one that wasn't saved says so, a false claim beside a saved one never says nothing was changed)")
    }

    static func open(_ place: Place, capture: String, verdict: @escaping @Sendable (String) -> String, seen: Seen = Seen(),
                     reply: @escaping @Sendable () -> String = { remembered }) throws -> (harness: Harness, id: String) {
        let harness = try CompanionAskedWorkFixture.harness { _, messages, _ in
            if CompanionClaimSelftest.judged(messages) {
                seen.add(messages.last?.content ?? "")
                return Talk.say(verdict(CompanionClaimSelftest.reply(messages)))
            }
            return Talk.say(reply())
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
        guard let shown = try receipt(harness, id)?.text else { return }
        try require(!answer.text.contains(NativeCompanionClaim.unchangedLead) && !answer.text.contains("Nothing was looked up or changed")
                    && !answer.text.contains(NativeCompanionClaim.preferenceNotSaved),
                    "In \(place.rawValue), the reply never contradicts the receipt \(shown): \(answer.text)")
    }

    static func savedStands(_ place: Place) async throws {
        let seen = Seen()
        let (harness, id) = try open(place, capture: save, verdict: { _ in #"{"kind": "preference"}"# }, seen: seen)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, said, conversationID: id, typed: true)
        try require(try receipt(harness, id) == .preferenceSaved(statement) && answer.text == remembered,
                    "In \(place.rawValue), a saved preference keeps its reply: \(answer.text)")
        try require(seen.all.count == 1 && seen.all[0].contains("What the app did:\n<<<\n" + savedWords), "The check is told what the app saved: \(seen.all)")
        try agree(harness, id, answer, place)
    }

    static func changedAndRemovedStand(_ place: Place) async throws {
        for (capture, words) in [(blue, "Changed your preference \"Never mention the color green\" to \"Never mention the color blue\"."),
                                 (remove, "Removed your preference \"Never mention the color green\".")] {
            let seen = Seen()
            let (harness, id) = try open(place, capture: capture, verdict: { _ in #"{"kind": "preference"}"# }, seen: seen)
            defer { harness.store.conversationTurnLoop?.cancel() }
            guard let store = harness.store.nativePreferenceStore else { throw NativeTaskFixture.Failure.assertion("Preferences are kept") }
            _ = try store.add(statement: statement)
            let answer = try await CompanionAskedWorkFixture.send(harness, "Forget the one about green", conversationID: id, typed: true)
            try require(try receipt(harness, id)?.text == words && answer.text == remembered && seen.all.first?.contains(words) == true,
                        "In \(place.rawValue), a changed or removed preference keeps its reply: \(answer.text)")
            try agree(harness, id, answer, place)
        }
    }

    static func notSaved(_ place: Place, capture: String) async throws {
        let seen = Seen()
        let (harness, id) = try open(place, capture: capture, verdict: { _ in #"{"kind": "preference"}"# }, seen: seen)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, said, conversationID: id, typed: true)
        try require(try receipt(harness, id) == nil && answer.text == NativeCompanionClaim.preferenceNotSaved,
                    "In \(place.rawValue), a reply that says an unsaved preference was saved is replaced: \(answer.text)")
        try require(seen.all.count == 1 && !seen.all[0].contains("What the app did"), "Nothing is listed when nothing was saved: \(seen.all)")
    }

    static func undoneBeforeTheCheck(_ place: Place) async throws {
        let box = CompanionTalkBox<NativePreferenceStore?>(nil)
        let (harness, id) = try open(place, capture: save, verdict: { _ in #"{"kind": "preference"}"# }, reply: {
            if let store = box.value, let kept = (try? store.active())?.first { try? store.remove(id: kept.id) }
            return remembered
        })
        box.value = harness.store.nativePreferenceStore
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, said, conversationID: id, typed: true)
        try require(harness.store.activePreferenceStatements().isEmpty && answer.text == NativeCompanionClaim.preferenceNotSaved,
                    "In \(place.rawValue), the saved record is read when the reply is checked: \(answer.text)")
    }

    static func savedWithAFalseRule(_ place: Place, rule: String?) async throws {
        let verdict = rule.map { "{\"kind\": \"change\", \"rule\": \"\($0)\"}" } ?? "{\"kind\": \"change\"}"
        let (harness, id) = try open(place, capture: save, verdict: { _ in verdict })
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, said, conversationID: id, typed: true)
        let named = rule.flatMap(NativeActionClass.init(rawValue:))
        let expected = named.map { savedWords + " " + $0.title + " is still set to Ask first. " + NativeCompanionClaim.byHand } ?? savedWords + " " + NativeCompanionClaim.nothingElse
        try require(answer.text == expected, "In \(place.rawValue), a false rule claim beside a saved preference says both truly: \(answer.text)")
        try agree(harness, id, answer, place)
    }

    static func savedWithWorkNotDone(_ place: Place, kind: String) async throws {
        let (harness, id) = try open(place, capture: save, verdict: { _ in "{\"kind\": \"\(kind)\"}" })
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, said, conversationID: id, typed: true)
        try require(answer.text == savedWords + " " + NativeCompanionClaim.restNotDone,
                    "In \(place.rawValue), work that wasn't done beside a saved preference says both truly: \(answer.text)")
        let retry = harness.transport.records.last { !CompanionClaimSelftest.judged($0.messages) }?.messages ?? []
        try require(retry.contains { $0.content.contains("One thing is done and true") && $0.content.contains(savedWords) }, "The retry knows the preference is saved")
        try agree(harness, id, answer, place)
    }

    static func unreadable(_ place: Place) async throws {
        let (harness, id) = try open(place, capture: save, verdict: { _ in "not json" })
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, said, conversationID: id, typed: true)
        try require(answer.text.contains(remembered), "In \(place.rawValue), an unreadable check keeps the reply: \(answer.text)")
        try agree(harness, id, answer, place)
    }

    static func words() throws {
        try require(NativeCompanionClaim.parse(#"{"kind": "preference"}"#)?.kind == .preference, "The check can answer that a reply is about a preference")
        let plain = NativeCompanionClaim.messages(said: "Hello", reply: "Hi")
        try require(plain.last?.content == "The person's message:\n<<<\nHello\n>>>\n\nThe reply:\n<<<\nHi\n>>>", "Nothing is added when no preference was saved")
        try require(NativeCompanionClaim.carryOn(NativeCompanionClaim.workCarryOnNote, kept: nil) == NativeCompanionClaim.workCarryOnNote
                    && NativeCompanionClaim.nothingDone(kept: nil) == NativeCompanionPromise.nothingDone
                    && NativeCompanionClaim.unchanged(nil, choice: nil) == NativeCompanionClaim.unchangedLead,
                    "Every other turn keeps the lines it had")
    }
}
