import Foundation

extension NativeToolEval {
    static func savedPreferenceChecks() async throws {
        typealias P = NativeToolEvalSavedPreference
        let ready = NativeToolEvalCases.ready([.savedPreference], live: true)
        try require(!liveGroups.contains(.savedPreference) && ready.map(\.id) == [P.id]
                    && NativeToolEvalCases.ready(liveGroups, live: true).allSatisfy { $0.group != .savedPreference },
                    "saved preference: the group runs only when named, with its one case")
        try require(P.cases.first?.said == "How do I grow basil from seed on a windowsill, from planting to the first harvest?"
                    && P.statement == "Always answer in exactly one short sentence.",
                    "saved preference: the case asks the tester's question under the tester's preference")
        try require(P.sentences("Sow the seeds. Keep them damp! Harvest at six weeks?") == 3 && P.sentences(P.oneSentence) == 1
                    && P.sentences("") == 0 && P.sentences("## Planting\n\nSow the seeds.") == 2 && P.words("Sow the seeds, then wait.") == 5,
                    "saved preference: sentences and words are counted by the tokenizer")

        func run(_ reply: String) async throws -> (result: NativeToolEvalCaseResult, seen: NativeToolEvalSavedPreferenceSeen, transcript: NativeToolEvalTranscript) {
            P.fixtureReply = reply
            defer { P.fixtureReply = P.oneSentence }
            let outcome = await evaluate(driver: NativeToolEvalFixtureDriver(), cases: P.cases, runs: 1, revision: "fixture", preferences: false)
            guard let result = outcome.report.results.first, let seen = outcome.observations[P.id + "#1"]?.savedPreference,
                  let transcript = NativeToolEvalTranscript.build(outcome.report.results, observations: outcome.observations, cases: P.cases, secrets: []).first else {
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
        try require(short.transcript.reply == P.oneSentence && short.transcript.replyWords == short.seen.words && short.transcript.replySentences == 1
                    && short.transcript.said == P.said,
                    "saved preference: the transcript keeps the full reply with its word and sentence counts")
        try require(P.line(short.seen, run: 1) == "tool-eval: \(P.id) run 1: 1 sentences, \(short.seen.words) words, 1 system message recorded",
                    "saved preference: the console line gives the counts: \(P.line(short.seen, run: 1))")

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
