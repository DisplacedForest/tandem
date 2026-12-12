import Foundation

@MainActor
enum NativeSpokenAskCompanionSelftest {
    typealias Require = NativeSpokenAskSelftest.Require
    typealias Fixture = NativeCompanionRuleAskFixture
    typealias Talk = CompanionAskedWorkTransport

    nonisolated static let askCommands = "Ask me before you run commands from now on."
    nonisolated static let stopFileEdits = "Stop asking me before you edit files."
    nonisolated static let promised = "Done, I'll ask you before running commands from now on."
    nonisolated static let commandsAnswer = #"{"permission": {"ask_first": ["commands"]}}"#
    nonisolated static let claimedCommands = #"{"kind": "change", "rule": "commands"}"#
    nonisolated static let plainOutcome = #"{"kind": "outcome"}"#

    static func run() async throws {
        let counter = NativeRuleRecordsCounter()
        let require: Require = { condition, name in
            try NativeTaskFixture.require(condition, name)
            counter.bump()
        }
        try await askFirstStanding(require)
        try await askFirstNoneStanding(require)
        try await looseningAsksFirst(require)
        try await removedFromList(require)
        try await claimKept(require)
        print("NATIVE SPOKEN ASK COMPANION SELFTEST OK (\(counter.value) checks)")
    }

    static func fail(_ message: String) -> NativeTaskFixture.Failure { NativeSpokenAskSelftest.fail(message) }

    static func plant(_ harness: Fixture.Harness, _ kind: NativeActionClass) throws -> NativeRuleRecord {
        guard let store = harness.store.nativeRuleRecordStore,
              let saved = try NativeSpokenAsk.save([kind], conversationID: harness.threadID, messageID: UUID().uuidString,
                                                   quote: "Ask me first.", store: store).first else {
            throw fail("The rule said in conversation is saved")
        }
        harness.store.reloadRuleRecords()
        return saved
    }

    static func standing(_ store: ChatStore, _ kind: NativeActionClass) -> [NativeRuleRecord] {
        let records: [NativeRuleRecord] = (try? store.nativeRuleRecordStore?.all()) ?? []
        return NativeSpokenAsk.standing(records, at: Date()).filter { $0.action == kind }
    }

    static func ruleHarness(_ plan: [String: [NativeChatToolCall]]) throws -> Fixture.Harness {
        let harness = try Fixture.harness(reply: Fixture.scripted(plan))
        harness.check.mode = .yes
        harness.store.prepareRuleRecords()
        return harness
    }

    static func askFirstStanding(_ require: Require) async throws {
        let harness = try ruleHarness([askCommands: [Fixture.profile(Fixture.rule(.commands, .ask))]])
        defer { harness.store.conversationTurnLoop?.cancel() }
        let rule = try plant(harness, .commands)
        let before = try Fixture.savedRules(harness)
        let reply = try await Fixture.send(harness, askCommands)
        let found = Fixture.activities(reply)
        try require(found.count == 1, "The rule call was made: \(found.count)")
        try require(Fixture.outcome(found.first) == NativeCompanionProfileTools.askFirstSaved(.commands),
                    "The call reports that asking first is already saved everywhere: \(found.first?.result ?? "none")")
        try require(Fixture.choice(harness, .commands) == nil && (try Fixture.savedRules(harness)) == before,
                    "The conversation's rule choices are unchanged")
        try require(standing(harness.store, .commands).map(\.id) == [rule.id], "The saved rule still stands, alone")
        let carded: Bool = found.first?.confirmationRequired ?? true
        try require(!carded && harness.store.turnConfirmations.isEmpty, "No card is shown")
    }

    static func askFirstNoneStanding(_ require: Require) async throws {
        let harness = try ruleHarness([askCommands: [Fixture.profile(Fixture.rule(.commands, .ask))]])
        defer { harness.store.conversationTurnLoop?.cancel() }
        let before = try Fixture.savedRules(harness)
        let reply = try await Fixture.send(harness, askCommands)
        let found = Fixture.activities(reply)
        try require(found.count == 1, "The rule call was made: \(found.count)")
        try require(Fixture.outcome(found.first) == NativeCompanionProfileTools.askFirstNotSaved(.commands, current: .ask),
                    "The call reports that nothing was saved: \(found.first?.result ?? "none")")
        try require(Fixture.choice(harness, .commands) == nil && (try Fixture.savedRules(harness)) == before, "Nothing is written to the conversation")
        try require(standing(harness.store, .commands).isEmpty, "No rule is saved everywhere")
    }

    static func cardUp(_ harness: Fixture.Harness, _ text: String) async throws -> (UUID, NativeToolConfirmationRequest) {
        let accepted: Bool = harness.store.sendText(text, conversationID: harness.threadID, fromComposer: true)
        try NativeTaskFixture.require(accepted, "The message is accepted: \(text)")
        try await CompanionTalkControlFixture.eventually("The card comes up") { !harness.store.turnConfirmations.isEmpty }
        guard let (reply, request) = harness.store.turnConfirmations.first else { throw fail("The card exists") }
        return (reply, request)
    }

    static func settled(_ harness: Fixture.Harness) async throws {
        try await CompanionTalkControlFixture.eventually("The reply settles") {
            !harness.store.conversationTurns.contains { $0.state == .pending || $0.state == .running }
        }
    }

    static func lastActivity(_ harness: Fixture.Harness) throws -> NativeToolActivity? {
        let saved = try harness.repository.messages(conversationID: harness.threadID)
        return saved.last { $0.role == .assistant }.flatMap { Fixture.activities($0).last }
    }

    static func looseningAsksFirst(_ require: Require) async throws {
        let harness = try ruleHarness([stopFileEdits: [Fixture.profile(Fixture.rule(.fileEdits, .act))]])
        defer { harness.store.conversationTurnLoop?.cancel() }
        let rule = try plant(harness, .fileEdits)
        let (declineReply, declineRequest) = try await cardUp(harness, stopFileEdits)
        let prompt = NativeCompanionProfileTools.prompt(declineRequest) ?? ""
        try require(prompt == "Stop asking before file edits, everywhere?" && prompt == NativeCompanionProfileTools.stopAskingPrompt(.fileEdits),
                    "The card asks the one question: \(prompt)")
        try require(NativeToolConfirmationBar.prompt(for: declineRequest) == prompt, "The card shows that sentence")
        try require(standing(harness.store, .fileEdits).map(\.id) == [rule.id] && Fixture.choice(harness, .fileEdits) == nil,
                    "Nothing changes while the card is up")
        harness.store.resolveTurnConfirmation(declineReply, approved: false, requestID: declineRequest.id)
        try await settled(harness)
        try require(standing(harness.store, .fileEdits).map(\.id) == [rule.id] && Fixture.choice(harness, .fileEdits) == nil,
                    "Decline keeps the rule and the conversation's choice")
        let declined = try lastActivity(harness)
        try require(Fixture.refusal(declined) == NativeToolLoop.declinedMessage, "The result says it was not done: \(declined?.result ?? "none")")
        let (allowReply, allowRequest) = try await cardUp(harness, stopFileEdits)
        try require(NativeCompanionProfileTools.prompt(allowRequest) == NativeCompanionProfileTools.stopAskingPrompt(.fileEdits),
                    "The second card asks the same question")
        harness.store.resolveTurnConfirmation(allowReply, approved: true, requestID: allowRequest.id)
        try await settled(harness)
        try require(standing(harness.store, .fileEdits).isEmpty, "Allow removes the rule said in conversation")
        try require(Fixture.choice(harness, .fileEdits) == .act, "Allow applies the conversation's choice")
        let allowed = try lastActivity(harness)
        try require(Fixture.outcome(allowed) == NativeCompanionProfileTools.stoppedAsking(.fileEdits),
                    "The result reports both changes: \(allowed?.result ?? "none")")
    }

    static func removedFromList(_ require: Require) async throws {
        let harness = try ruleHarness([:])
        defer { harness.store.conversationTurnLoop?.cancel() }
        let before = harness.store.ruleResolver(for: harness.threadID, requestText: "").decision(for: .fileEdits)
        let rule = try plant(harness, .fileEdits)
        let held = harness.store.ruleResolver(for: harness.threadID, requestText: "").decision(for: .fileEdits)
        try require(held == .ask && held != before, "While the rule stands, file edits ask first")
        guard let row = harness.store.ruleRows().first(where: { row in
            if case .saved(let id) = row.source { return id == rule.id }
            return false
        }) else { throw fail("The rule shows in the saved rules list") }
        harness.store.removeRule(row)
        try require(standing(harness.store, .fileEdits).isEmpty, "Removing it from the list ends the rule")
        let after = harness.store.ruleResolver(for: harness.threadID, requestText: "").decision(for: .fileEdits)
        try require(after == before, "The next decision is what it was before the rule: \(after)")
    }

    static func claimHarness() throws -> CompanionAskedWorkFixture.Harness {
        try CompanionClaimSelftest.harness({ _, _ in Talk.say(promised) },
                                           verdicts: { text in text == promised ? claimedCommands : plainOutcome })
    }

    static func claimKept(_ require: Require) async throws {
        let saved = try claimHarness()
        defer { saved.store.conversationTurnLoop?.cancel() }
        saved.store.prepareRuleRecords()
        saved.store.capturesPreferences = true
        let answer = commandsAnswer
        saved.store.preferenceClassifier = { _ in answer }
        let kept = try await CompanionAskedWorkFixture.send(saved, askCommands, typed: true)
        try require(standing(saved.store, .commands).count == 1, "The app saved the rule from the message")
        try require(kept.toolActivities.isEmpty, "No tool ran")
        try require(kept.text == promised, "A reply that it will ask first is kept when the app saved that rule: \(kept.text)")
        try require(!saved.transport.records.contains { CompanionClaimSelftest.retried($0.messages) }, "The reply is not sent back to make the change")

        let plain = try claimHarness()
        defer { plain.store.conversationTurnLoop?.cancel() }
        plain.store.prepareRuleRecords()
        let withdrawn = try await CompanionAskedWorkFixture.send(plain, askCommands, typed: true)
        try require(standing(plain.store, .commands).isEmpty, "Nothing was saved without the read")
        try require(withdrawn.text != promised && withdrawn.text.hasPrefix(NativeCompanionClaim.unchangedLead),
                    "The same reply with no rule saved is withdrawn as before: \(withdrawn.text)")
        try require(plain.transport.records.contains { CompanionClaimSelftest.retried($0.messages) }, "The reply gets one more turn first, as before")
    }
}
