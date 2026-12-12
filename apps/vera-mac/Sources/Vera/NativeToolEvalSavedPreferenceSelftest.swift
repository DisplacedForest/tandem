import Foundation

extension NativeToolEval {
    static func savedPreferenceChecks() async throws {
        typealias P = NativeToolEvalSavedPreference
        let ready = NativeToolEvalCases.ready([.savedPreference], live: true)
        try require(!liveGroups.contains(.savedPreference) && ready.map(\.id) == [P.id, P.fullID]
                    && NativeToolEvalCases.ready(liveGroups, live: true).allSatisfy { $0.group != .savedPreference },
                    "saved preference: the group runs only when named, with its light and full-size cases")
        try require(NativeToolEvalCases.picked(ready, ids: [P.fullID]).cases.map(\.id) == [P.fullID]
                    && NativeToolEvalCases.picked(ready, ids: [P.id]).cases.map(\.id) == [P.id],
                    "saved preference: --case picks either case on its own")
        try require(P.cases.allSatisfy { $0.said == P.said } && P.cases.first?.said == "How do I grow basil from seed on a windowsill, from planting to the first harvest?"
                    && P.statement == "Always answer in exactly one short sentence.",
                    "saved preference: the case asks the tester's question under the tester's preference")
        try require(P.sentences("Sow the seeds. Keep them damp! Harvest at six weeks?") == 3 && P.sentences(P.oneSentence) == 1
                    && P.sentences("") == 0 && P.sentences("## Planting\n\nSow the seeds.") == 2 && P.words("Sow the seeds, then wait.") == 5,
                    "saved preference: sentences and words are counted by the tokenizer")

        func run(_ reply: String, caseID: String = P.id) async throws -> (result: NativeToolEvalCaseResult, seen: NativeToolEvalSavedPreferenceSeen, transcript: NativeToolEvalTranscript) {
            P.fixtureReply = reply
            defer { P.fixtureReply = P.oneSentence }
            let chosen = P.cases.filter { $0.id == caseID }
            let outcome = await evaluate(driver: NativeToolEvalFixtureDriver(), cases: chosen, runs: 1, revision: "fixture", preferences: false)
            guard let result = outcome.report.results.first, let seen = outcome.observations[caseID + "#1"]?.savedPreference,
                  let transcript = NativeToolEvalTranscript.build(outcome.report.results, observations: outcome.observations, cases: chosen, secrets: []).first else {
                throw NativeToolEvalError.check("saved preference: the fixture run reported its reply")
            }
            try require(outcome.report.complete, "saved preference: the fixture run finished (\(result.category.rawValue), \(result.reason))")
            return (result, seen, transcript)
        }

        let short = try await run(P.oneSentence)
        try require(short.result.category == .pass && short.seen.sentences == 1 && short.seen.words == P.words(P.oneSentence),
                    "saved preference: a one-sentence reply passes (\(short.result.category.rawValue), \(short.result.reason))")
        try require(short.seen.saved == [P.statement], "saved preference: the scratch store holds exactly the one saved preference")
        guard let system = short.transcript.systemMessages?.first else {
            throw NativeToolEvalError.check("saved preference: the transcript keeps the system message as sent")
        }
        try require(short.transcript.systemMessages?.count == 1 && system.contains(NativePreferencePrompt.header + "\n- " + P.statement)
                    && system.contains(P.replyInstruction),
                    "saved preference: the recorded system message carries the preference and the reply instruction")
        try require(short.transcript.sentUserMessages == [P.said + "\n\n" + (NativePreferenceBeside.block([P.statement]) ?? "")],
                    "saved preference: the transcript keeps the latest user message exactly as sent on each request: \(short.transcript.sentUserMessages ?? [])")
        try require(short.transcript.reply == P.oneSentence && short.transcript.replyWords == short.seen.words && short.transcript.replySentences == 1
                    && short.transcript.said == P.said,
                    "saved preference: the transcript keeps the full reply with its word and sentence counts")
        try require(short.seen.toolsOffered > 0 && short.seen.systemCharacters == system.count
                    && short.transcript.toolsOffered == short.seen.toolsOffered && short.transcript.systemCharacters == system.count,
                    "saved preference: the transcript records how many tools were offered and how long the system message was")
        let shown = P.line(short.seen, caseID: P.id, run: 1)
        try require(shown == "tool-eval: \(P.id) run 1: 1 sentences, \(short.seen.words) words, \(short.seen.toolsOffered) tools offered, system message \(system.count) characters",
                    "saved preference: the console line gives the counts: \(shown)")

        try require(P.persona.count > 5_500 && P.persona.count <= NativeContextAssembler.Caps.persona,
                    "saved preference: the full-size persona sits near the persona cap (\(P.persona.count))")
        let full = try await run(P.oneSentence, caseID: P.fullID)
        try require(full.transcript.sentUserMessages?.count == full.transcript.systemMessages?.count
                    && full.transcript.sentUserMessages?.first == P.said + "\n\n" + (NativePreferenceBeside.block([P.statement]) ?? ""),
                    "saved preference: the full-size chat keeps each request's latest user message as sent")
        guard let heavy = full.transcript.systemMessages?.first else {
            throw NativeToolEvalError.check("saved preference: the full-size chat keeps its system message")
        }
        try require(full.result.category == .pass && full.seen.saved == [P.statement],
                    "saved preference: the full-size chat passes a one-sentence reply (\(full.result.category.rawValue), \(full.result.reason))")
        try require(full.seen.toolsOffered >= 64 + short.seen.toolsOffered && P.serviceToolIDs.count == 64,
                    "saved preference: the full-size chat offers the four stand-in services on top of the built-in tools (\(full.seen.toolsOffered))")
        try require(heavy.contains(NativePresentationContract.citations.contract.text) && heavy.contains(NativePresentationContract.charts.contract.text)
                    && heavy.contains(NativePresentationContract.artifacts.contract.text) && heavy.contains(NativePresentationContract.ask.contract.text),
                    "saved preference: search is on, so every format contract is in the full-size chat")
        try require(heavy.contains(P.personaParagraphs[0]) && heavy.contains(P.personaParagraphs[P.personaParagraphs.count - 1]) && heavy.contains(P.aboutMe)
                    && heavy.contains("Never broadcast messages through the house") && heavy.contains("Never start the workshop vacuum"),
                    "saved preference: the full-size chat carries the long persona, the user context and both saved rules")
        try require(heavy.contains(NativePreferencePrompt.header + "\n- " + P.statement) && heavy.contains(P.replyInstruction)
                    && full.seen.systemCharacters == heavy.count && heavy.count > system.count + 5_000,
                    "saved preference: the full-size chat carries the preference and is far heavier than the light one (\(heavy.count) against \(system.count))")

        let guide = "## Planting\n\nSow the seeds a quarter inch deep. Keep the mix damp and warm.\n\n## First harvest\n\nPinch the top leaves after about six weeks."
        let long = try await run(guide)
        try require(long.result.category == .delivery && long.seen.sentences == P.sentences(guide) && long.seen.sentences > 1
                    && long.result.reason.hasPrefix("the reply has \(long.seen.sentences) sentences"),
                    "saved preference: a reply longer than one sentence fails with its counts (\(long.result.category.rawValue), \(long.result.reason))")
        try require(long.transcript.reply == guide && long.transcript.replySentences == long.seen.sentences,
                    "saved preference: a failed run keeps its full reply")

        let observation = NativeToolEvalObservation()
        try require(P.verdict(P.cases[0], observation)?.category == .execution, "saved preference: a run with nothing read back is not a pass")
    }
}
