import Combine
import Foundation

final class NativeOutputStubTransport: NativeChatTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private let answer: String
    var between: (@Sendable () async -> Void)?
    var breaks = false
    var waits = false

    init(_ answer: String) { self.answer = answer }

    var replies: Int { lock.withLock { count } }

    func discoverModels() async throws -> [String] { ["local-model"] }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if NativeCompanionClaim.isJudge(messages.first?.content) {
            return AsyncThrowingStream { continuation in
                continuation.yield(NativeChatStreamSnapshot(content: "{\"kind\": \"outcome\"}", toolCalls: [], finishReason: "stop"))
                continuation.finish()
            }
        }
        lock.withLock { count += 1 }
        let answer = answer
        let between = between
        let breaks = breaks
        let waits = waits
        return AsyncThrowingStream { continuation in
            Task {
                for end in answer.indices.dropFirst() {
                    continuation.yield(NativeChatStreamSnapshot(content: String(answer[..<end]), toolCalls: [], finishReason: nil))
                }
                await between?()
                if breaks || waits { continuation.yield(NativeChatStreamSnapshot(content: answer, toolCalls: [], finishReason: nil)) }
                if breaks { continuation.finish(throwing: NativeChatClient.ClientError.server("The connection dropped.")); return }
                if waits { return }
                continuation.yield(NativeChatStreamSnapshot(content: answer, toolCalls: [], finishReason: "stop"))
                continuation.finish()
            }
        }
    }
}

@MainActor
enum NativeOutputCheckSelftest {
    static let require = NativeTaskFixture.require
    nonisolated static let dash = "\u{2014}"
    nonisolated static let short = "\u{2013}"
    nonisolated static let party = "\u{1F389}"

    nonisolated static func rules(_ characters: [String], emoji: Bool = false) -> NativeOutputRules {
        let check = NativePreferenceCheck(forbidChars: characters, forbidEmoji: emoji)
        return NativeOutputRules([NativePreference(id: UUID().uuidString, quote: nil, sourceTurnID: nil, statement: "Plain punctuation", kind: .style, strength: .standing,
                                                   check: check, status: .active, createdAt: Date(), updatedAt: Date(), checkedCount: 0, caughtCount: 0)])
    }

    nonisolated static var all: NativeOutputRules { rules([dash, short, "!"], emoji: true) }

    static func run() async throws {
        try prose()
        try kept()
        try tables()
        try streaming()
        try only()
        try await chats()
        try await background()
        print("  output check OK (prose, protected text, every streaming boundary, only what was asked, chats, work handed off)")
    }

    static func prose() throws {
        let cases: [(String, String)] = [
            ("This works \(dash) mostly.", "This works, mostly."),
            ("Fast\(dash)really fast.", "Fast, really fast."),
            ("Run `make` \(dash) it builds.", "Run `make`, it builds."),
            ("Then run \(dash) `make`.", "Then run, `make`."),
            ("- **Beds** \(dash) six of them", "- **Beds**, six of them"),
            ("Really? \(dash) yes.", "Really? yes."),
            ("\(dash) first\n\(dash) second", "- first\n- second"),
            ("# Sowing Windows \(dash) Peas, Beans\n\nText \(dash) here.", "# Sowing Windows: Peas, Beans\n\nText, here."),
            ("### Step 1: Dig \(dash) slowly", "### Step 1: Dig, slowly"), ("## Peas \(dash) early \(dash) or late", "## Peas: early, or late"), ("## 1990\(dash)2000", "## 1990-2000"),
            ("| # of beds \(dash) spring | B |\n| --- | --- |", "| # of beds, spring | B |\n| --- | --- |"), ("## Week 1 \(dash) Planning: goals\nA \(dash) b", "## Week 1, Planning: goals\nA, b"),
            ("## **Beds**\(dash)first\n#tag \(dash) not one", "## **Beds**: first\n#tag, not one"), ("## March \(short) May", "## March - May"),
            ("Done \(dash).", "Done."),
            ("Wait \(dash)\nthen go.", "Wait\nthen go."),
            ("From 1990\(dash)2000.", "From 1990-2000."),
            ("Pages 3\(short)5, March \(short) May, $20\(short)$30, \(short)5 degrees.", "Pages 3-5, March - May, $20-$30, -5 degrees."),
            ("Great!", "Great."),
            ("**Great!** Wait!! Really?! What!?", "**Great.** Wait. Really? What?"),
            ("Great!\(party) Next", "Great. Next"),
            ("Great \(party)!", "Great."),
            ("Nice \(party) work.", "Nice work."),
            ("\(party) Party\n- \(party) Cake \(party)\nEnd \(party).", "Party\n- Cake\nEnd."),
            ("Up \u{1F44D}\u{1F3FD} and family \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} here.", "Up and family here."),
            ("Bonjour ! Comment vas-tu ? Super\u{A0}! oui", "Bonjour. Comment vas-tu ? Super. oui"),
            ("\u{597D}!\u{8D70}\u{5427}", "\u{597D}\u{3002}\u{8D70}\u{5427}"),
            ("See you at 9! Bring gloves. I'm 40! Plan b! Good.", "See you at 9. Bring gloves. I'm 40. Plan b. Good."),
            ("It costs $5! Or $6! A 5\" pipe \(dash) long!", "It costs $5. Or $6. A 5\" pipe, long."),
            ("Keycap 1\u{FE0F}\u{20E3} gone.", "Keycap gone."),
        ]
        for (input, expected) in cases {
            let fixed = NativeOutputCheck.corrected(input, rules: all)
            try require(fixed == expected, "Prose is corrected plainly: \(input) became \(fixed)")
            try require(NativeOutputCheck.corrected(fixed, rules: all) == fixed, "Correcting twice changes nothing more: \(fixed)")
        }
        try require(NativeOutputCheck.corrected(party, rules: all) == party, "A reply that is only an emoji isn't emptied")
    }

    static let literals = [
        "```swift\nlet a = b \(dash) c\nif x != y { print(\"hi!\") }\n```",
        "`a\(dash)b!`",
        "https://example.test/a!b\(dash)c",
        "[1\(short)3]",
        "\u{201C}a quoted line \(dash) kept!\u{201D}",
        "\"straight quote! \(party) kept\"",
        "\u{2018}single \(dash) quoted!\u{2019}",
        "'plain single! kept'",
        "{\"title\": \"A \(dash) B!\"}",
        "[\"A \(dash) B!\", \"C\"]",
        "> Stop \(dash) right there!",
        "\n    indented \(dash) code!\n",
        "[the link! \(dash) here](https://example.test/x)",
        "![a picture!](https://example.test/x.png)",
        "$$n! \(dash) 1$$",
        "$n! + 1$",
        "[Great!][guide]",
        "[guide]: /guide \"Great! \(dash) now\"",
        "\"Wait!\nStop!\"",
        "\u{201C}Wait \(dash)\nstop!\u{201D}",
        "\u{2018}Wait!\nStop!\u{2019}",
        "'Wait!\nDon't stop!'",
        "\u{2018}Wait!\nDon\u{2019}t stop!\u{2019}",
        "\u{2018}Don\u{2019}t stop!\u{2019}",
        "[Go!]: /guide\n\nRead [Go!] there",
        "\\(n! \(short) 1\\)",
        ":::vera-artifact type=\"code\" language=\"swift\" title=\"A \(dash) B\"\nlet a = \u{27}x\u{27} // go \(dash) now! \(party)\n:::",
        ":::vera-artifact type=\"html\" title=\"Page\"\n<p>Go \(dash) now! \(party)</p>\n:::",
    ]

    static func tables() throws {
        let outer = "| Crop | Soil \(dash) best | Note |\n| :--- | ---: | --- |\n| Peas | 45\(short)75 F | Yes! \(party) |\n| Beans | \(dash) | March \(short) May |\n"
            + "| Corn | \(dash) not yet | full sun \(dash) six hours |\n| Leek | late \(dash) | `a \(dash) b` and \"1\(short)2\" |"
        let fixed = "| Crop | Soil, best | Note |\n| :--- | ---: | --- |\n| Peas | 45-75 F | Yes! \(party) |\n| Beans | - | March - May |\n"
            + "| Corn | - not yet | full sun, six hours |\n| Leek | late | `a \(dash) b` and \"1\(short)2\" |"
        let open = "Crop | Soil\n--- | ---\nPeas | 45\(short)75 F\nBeans | \(dash)\n\(dash) | none\nYes! | \(party)"
        let openFixed = "Crop | Soil\n--- | ---\nPeas | 45-75 F\nBeans | -\n\\- | none\nYes! | \(party)"
        for (table, expected) in [(outer, fixed), (open, openFixed)] {
            let result = NativeOutputCheck.corrected("Before!\n\n\(table)\n\nAfter \(dash) all!", rules: all)
            try require(result == "Before.\n\n\(expected)\n\nAfter, all.", "Dashes in a table are corrected, and its lines, marks and emoji stay: \(result)")
            try require(NativeOutputCheck.corrected(result, rules: all) == result, "Correcting a table twice changes nothing more")
            let pipes = result.filter { $0 == "|" }.count
            try require(pipes == table.filter { $0 == "|" }.count && result.split(separator: "\n").count == table.split(separator: "\n").count + 2, "Every cell and row stays")
        }
        for end in outer.indices {
            let partial = NativeOutputCheck.corrected(String(outer[..<end]), rules: all, final: false)
            let prose = unprotected(partial)
            try require(!prose.contains(dash) && !prose.contains(short), "No dash shows around a table while it streams: \(partial)")
            let cells = partial.replacingOccurrences(of: "`a \(dash) b`", with: "").replacingOccurrences(of: "\"1\(short)2\"", with: "")
            try require(!cells.contains(dash) && !cells.contains(short), "No dash shows in a cell while it streams: \(partial)")
        }
        let inches = "| Part | Diameter (\") |\n| --- | ---: |\n| Bolt | 3\(short)5 |\n| Say | \"1\(short)2\" |\n| Nut | 5\" \(dash) wide |\n"
        let shown = "| Part | Diameter (\") |\n| --- | ---: |\n| Bolt | 3-5 |\n| Say | \"1\(short)2\" |\n| Nut | 5\", wide |\n"
        for final in [true, false] {
            let result = NativeOutputCheck.corrected(inches, rules: all, final: final)
            try require(result == shown, "An inch mark in a cell neither hides nor protects the rest of the table: \(result)")
        }
        for (cell, expected) in [("| Escape \\| \(dash) keep | OK |", "| Escape \\|, keep | OK |"), ("|https://example.test/a\(dash)b|3\(dash)5|", "|https://example.test/a\(dash)b|3-5|"),
                                 ("|https://a.test|https://b.test/a\(short)b|", "|https://a.test|https://b.test/a\(short)b|"),
                                 ("\(dash) not yet | 3\(short)5", "\\- not yet | 3-5"), ("a \(dash) b | 3\(short)5", "a, b | 3-5")] {
            let result = NativeOutputCheck.corrected("| A | B |\n|---|---|\n" + cell, rules: all)
            try require(result == "| A | B |\n|---|---|\n" + expected, "Only the cell's own text decides: \(result)")
        }
        let quoted = NativeOutputCheck.corrected("| A | \"x \\| a\(short)b", rules: all, final: false)
        try require(!quoted.contains("a-b"), "An unfinished quotation in a cell waits, escaped pipe or not: \(quoted)")
        for untouched in ["    | 3\(short)5 |", "```\n| 3\(short)5 |\n| --- |\n```", "> | 3\(short)5 |", ":::vera-artifact type=\"code\" language=\"text\" title=\"T\"\n| 3\(short)5 |\n:::"] {
            try require(NativeOutputCheck.corrected(untouched, rules: all) == untouched, "A table inside code or a quoted block stays: \(untouched)")
        }
        try require(NativeOutputCheck.corrected(outer, rules: rules(["!"], emoji: true)) == outer, "Without a preference about dashes, a table stays as it is")
    }

    static func kept() throws {
        for literal in literals {
            let fixed = NativeOutputCheck.corrected("Before \(dash) here.\n\n\(literal)\n\nAfter!", rules: all)
            try require(fixed == "Before, here.\n\n\(literal)\n\nAfter.", "Protected text stays byte for byte and the text around it is corrected: \(fixed)")
        }
        for same in ["Use x != y here.", "The ! operator negates.", "There are 5! ways to arrange five books.", "Here n! = n * (n - 1)! and (n - 1)! * n works.", "Choose from n! orders.", "There are N! possible permutations.", "The number of permutations is n!.", "It's 5!, so 120.", "5! = 120", "<!DOCTYPE html>", "color: red !important;", "The em dash (\(dash)) and the mark (!) are signs.",
                     "Copyright \u{00A9} 2026, step 1 of 3, #4 and 2 * 3."] {
            let fixed = NativeOutputCheck.corrected(same, rules: all)
            try require(fixed == same, "A sign that isn't punctuation stays: \(same) became \(fixed)")
        }
        let marked = NativeOutputCheck.corrected(":::vera-artifact type=\"code\" language=\"markdown\" title=\"Plan\"\nStep \(dash) go!\n\n| A |\n| --- |\n| 3\(short)5 |\n:::", rules: all)
        try require(marked == ":::vera-artifact type=\"code\" language=\"markdown\" title=\"Plan\"\nStep, go.\n\n| A |\n| --- |\n| 3-5 |\n:::",
                    "A written document marked as code is corrected like any other: \(marked)")
        let document = NativeOutputCheck.corrected(":::vera-artifact type=\"markdown\" title=\"A \(dash) B\"\nStep one \(dash) go!\n:::", rules: all)
        try require(document == ":::vera-artifact type=\"markdown\" title=\"A \(dash) B\"\nStep one, go.\n:::", "A written document's text is corrected and its marker kept: \(document)")
    }

    static func unprotected(_ text: String) -> String {
        let ns = text as NSString
        var prose = ""
        var cursor = 0
        for range in NativeOutputCheck.protectedRanges(text) {
            prose += ns.substring(with: NSRange(location: cursor, length: range.location - cursor)) + " "
            cursor = range.location + range.length
        }
        return prose + ns.substring(from: cursor)
    }

    static func streaming() throws {
        let full = "First \(dash) second! \(party) Say \u{201C}wait \(dash) no!\u{201D} now.\n```\ncode \(dash) here!\n```\nA 5\" pipe \(dash) long!\nThird\(dash)fourth! Run `a \(dash) b` 3\(short)5 times. Done."
        for end in full.indices {
            let partial = NativeOutputCheck.corrected(String(full[..<end]), rules: all, final: false)
            let prose = unprotected(partial)
            try require(!prose.contains(dash) && !prose.contains(short) && !prose.contains("!") && !prose.contains(party),
                        "No forbidden character shows at any point while streaming: \(partial)")
        }
        let inch = NativeOutputCheck.corrected("A 5\" pipe is long.\nThe next line shows", rules: all, final: false)
        try require(inch == "A 5\" pipe is long.\nThe next line shows", "An inch mark doesn't hide the rest of the reply: \(inch)")
        for (open, shown) in [("He said \u{201C}wait \(dash) no", "He said "), ("Run `a \(dash) b", "Run "), ("Wait \(dash)", "Wait "), ("Go!", "Go"),
                              ("Run `echo hi! https://example.test", "Run "), ("Oui !", "Oui "), ("Say \"wait!\nhttps://example.test", "Say ")] {
            let partial = NativeOutputCheck.corrected(open, rules: all, final: false)
            try require(partial == shown, "What can't be settled yet waits: \(open) showed \(partial)")
        }
        let long = String(repeating: "A line \(dash) with `code`, \u{201C}a quote!\u{201D} and more!\n", count: 400)
        let clock = ContinuousClock()
        let spent = clock.measure { _ = NativeOutputCheck.corrected(long, rules: all, final: false) }
        for hostile in ["x" + String(repeating: "|", count: 16_000), String(repeating: "\"a ", count: 6_000), String(repeating: "'a ", count: 6_000),
                        String(repeating: "\u{2018}a ", count: 6_000), String(repeating: "\u{201C}a ", count: 6_000), String(repeating: "$a ", count: 6_000),
                        String(repeating: "[a ", count: 6_000), String(repeating: "`a ", count: 6_000), String(repeating: "\\(a ", count: 6_000), String(repeating: "\\[a ", count: 6_000), String(repeating: "$$a ", count: 6_001), String(repeating: "a@b.", count: 4_000),
                        String(repeating: "a|b\n", count: 4_000), "| a |\n| - |\n" + String(repeating: "| \"a \u{201C}b `c | 3\(short)5 |\n", count: 1_000), String(repeating: "{a ", count: 6_000), String(repeating: "a! ", count: 6_000),
                        String(repeating: "a", count: 16_000) + "@", String(repeating: ":::vera-artifact\n", count: 1_000)] {
            let took = clock.measure { _ = NativeOutputCheck.corrected(hostile, rules: all, final: false) }
            try require(took < .seconds(1), "Odd text is corrected without a stall: \(hostile.prefix(6)) took \(took)")
        }
        let paragraph = String(repeating: "a \(dash) b ", count: 8_000)
        let line = clock.measure { _ = NativeOutputCheck.corrected(paragraph, rules: all) }
        print("  correcting \(long.count) characters took \(spent), one line of \(paragraph.count) took \(line)")
    }

    static func only() throws {
        let text = "Wait \(dash) go! \(party) 3\(short)5; done"
        try require(NativeOutputCheck.corrected(text, rules: NativeOutputRules()) == text, "Without such a preference nothing changes")
        try require(NativeOutputCheck.corrected(text, rules: rules([dash])) == "Wait, go! \(party) 3\(short)5; done", "Only the long dash")
        try require(NativeOutputCheck.corrected(text, rules: rules(["!"])) == "Wait \(dash) go. \(party) 3\(short)5; done", "Only the exclamation mark")
        try require(NativeOutputCheck.corrected(text, rules: rules([], emoji: true)) == "Wait \(dash) go! 3\(short)5; done", "Only emoji")
        try require(rules([";"]).isEmpty && NativeOutputCheck.corrected(text, rules: rules([";"])) == text, "A character without a safe replacement is left to the model")
        try require(NativeOutputCheck.corrected("Wait \(dash) go", rules: rules([dash, ","])) == "Wait \(dash) go", "A replacement that's also ruled out isn't used")
    }

    static func chat(_ transport: NativeOutputStubTransport, _ check: NativePreferenceCheck?) throws -> (ChatStore, LocalChatRepository) {
        let repository = try LocalChatRepository(inMemory: true)
        if let check { _ = try NativePreferenceStore(database: repository.database).add(statement: "Plain punctuation", kind: .style, check: check) }
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository, artifactPersistenceEnabled: false)
        store.newConversation()
        return (store, repository)
    }

    static func settled(_ store: ChatStore) async throws -> Message {
        try require(store.sendText("Say hi", fromComposer: true), "The message sends")
        try await NativeSessionFixture.eventually("The reply settles") {
            let last = store.selected?.messages.last
            return last?.role == .assistant && last?.state == .complete
        }
        guard let reply = store.selected?.messages.last else { throw NativeTaskFixture.Failure.assertion("A reply exists") }
        return reply
    }

    static func chats() async throws {
        let answer = "Sure \(dash) here it is! \(party)"
        let check = NativePreferenceCheck(forbidChars: [dash, "!"], forbidEmoji: true)
        let (bare, _) = try chat(NativeOutputStubTransport(answer), nil)
        let untouched = try await settled(bare)
        try require(untouched.text == answer, "Without a preference the reply is as written: \(untouched.text)")

        let transport = NativeOutputStubTransport(answer)
        let (store, repository) = try chat(transport, check)
        var leaked: [String] = []
        let watch = store.$conversations.sink { conversations in
            for text in conversations.flatMap(\.messages).filter({ $0.role == .assistant }).map(\.text)
            where text.contains(dash) || text.contains("!") || text.contains(party) { leaked.append(text) }
        }
        defer { watch.cancel() }
        let fixed = try await settled(store)
        try require(fixed.text == "Sure, here it is." && leaked.isEmpty, "The reply is corrected from its first character: \(fixed.text) \(leaked)")
        let saved = try repository.messages(conversationID: store.selectedID ?? "").last
        try require(saved?.text == fixed.text, "What's saved is what was shown: \(saved?.text ?? "-")")

        for stopped in [true, false] {
            let held = NativeOutputStubTransport("Wait \(dash) he said \u{201C}no!")
            held.breaks = !stopped
            held.waits = stopped
            let (store, repository) = try chat(held, check)
            try require(store.sendText("Say hi", fromComposer: true), "The message sends")
            try await NativeSessionFixture.eventually("The text arrives") { store.selected?.messages.last?.text == "Wait, he said" || store.selected?.messages.last?.state == .interrupted }
            if stopped, let id = store.selected?.messages.last?.id {
                try await NativeSessionFixture.eventually("All of it was written") { store.turnExecutions.values.first?.written?.hasSuffix("no!") == true }
                store.stopAnswer(id)
            }
            try await NativeSessionFixture.eventually("The reply is interrupted") { store.selected?.messages.last?.state == .interrupted }
            let shown = store.selected?.messages.last?.text ?? "-"
            let kept = try repository.messages(conversationID: store.selectedID ?? "").last?.text ?? "-"
            try require(shown.hasPrefix("Wait, he said \u{201C}no") && kept == shown, "\(stopped ? "Stopping" : "An error") keeps the text that was waiting: \(shown) / \(kept)")
        }

        for stopped in [true, false] {
            let note = NativeOutputStubTransport(":::vera-artifact id=\"note\" type=\"markdown\" title=\"Note\"\nGo!\n:::\nDone")
            note.breaks = !stopped
            note.waits = stopped
            let (store, repository) = try chat(note, nil)
            let database = repository.database
            note.between = {
                try? await Task.sleep(for: .milliseconds(200))
                _ = try? NativePreferenceStore(database: database).add(statement: "Plain punctuation", kind: .style, check: check)
            }
            try require(store.sendText("Write a note", fromComposer: true), "The message sends")
            try await NativeSessionFixture.eventually("The preference is saved") { !NativePreferenceStore(database: database).outputRules().isEmpty }
            if stopped, let id = store.selected?.messages.last?.id { store.stopAnswer(id) }
            try await NativeSessionFixture.eventually("The reply is interrupted") { store.selected?.messages.last?.state == .interrupted }
            try require(store.activeArtifact?.content == "Go." && store.selected?.messages.last?.artifacts.allSatisfy { $0.content == "Go." } == true,
                        "The open document shows what was saved, stopped \(stopped): \(store.activeArtifact?.content ?? "-") / \(store.selected?.messages.last?.artifacts.map(\.content) ?? []) \(store.selected?.messages.last?.text ?? "-")")
        }

        let late = NativeOutputStubTransport(answer)
        let (changing, changed) = try chat(late, nil)
        let database = changed.database
        late.between = { _ = try? NativePreferenceStore(database: database).add(statement: "Plain punctuation", kind: .style, check: check) }
        let corrected = try await settled(changing)
        try require(corrected.text == "Sure, here it is.", "A preference saved while the reply is written applies to it: \(corrected.text)")
    }

    static func background() async throws {
        let database = try LocalChatRepository(inMemory: true).database
        _ = try NativePreferenceStore(database: database).add(statement: "Plain punctuation", kind: .style,
                                                             check: NativePreferenceCheck(forbidChars: [dash, "!"], forbidEmoji: true))
        let identity = NativePreferenceStore.identity(NativeWorkerIdentity(assistantName: "Nova", ownerName: nil), database: database)
        try require(!identity.outputRules().isEmpty, "Research and documents read the saved preferences")
        var checkpoint = NativeDocumentCheckpoint()
        checkpoint.outline = [NativeDocumentSection(heading: "Beds \(dash) first", instructions: "Write it.")]
        checkpoint.revisions = ["Dig \(dash) then rest! \(party)"]
        var small = NativeDocumentCheckpoint()
        small.outline = [NativeDocumentSection(heading: "Status", instructions: "Write it.")]
        small.revisions = [party]
        try require(NativeDocumentWorker.assemble(title: "Report", checkpoint: small, rules: identity.outputRules()) == "# Report\n\n## Status\n\n\(party)\n",
                    "A section that is only an emoji isn't emptied")
        let document = NativeDocumentWorker.assemble(title: "My title \(dash) kept", checkpoint: checkpoint, rules: identity.outputRules())
        try require(document == "# My title \(dash) kept\n\n## Beds: first\n\nDig, then rest.\n", "A document's headings and sections are corrected and its title kept: \(document)")
        for way in NativeCompanionPromiseFixture.Way.allCases {
            var harness = try NativeCompanionHarness(rules: [:]) { _ in NativeCompanionScriptedModel.text("# Beds\n\nDig \(dash) then rest! \(party)") }
            _ = try NativePreferenceStore(database: harness.repository.database).add(statement: "Plain punctuation", kind: .style,
                check: NativePreferenceCheck(forbidChars: [dash, "!"], forbidEmoji: true))
            harness.environment.outputRules = NativeCompanionWorkerRelay().environment(database: harness.repository.database).outputRules
            _ = try harness.create("Check the garden")
            let report = try NativeCompanionPromiseFixture.report(try await NativeCompanionPromiseFixture.settle(harness, way).record)
            try require(report == "# Beds\n\nDig, then rest.", "\(way): the companion's result is corrected: \(report)")
        }
        try await research()
        try note()
    }

    static func saved(_ repository: LocalChatRepository) throws {
        _ = try NativePreferenceStore(database: repository.database).add(statement: "Plain punctuation", kind: .style,
                                                                        check: NativePreferenceCheck(forbidChars: [dash, "!"], forbidEmoji: true))
    }

    static func research() async throws {
        let repository = try LocalChatRepository(inMemory: true)
        try saved(repository)
        let database = repository.database
        let search = NativeResearchSearch { _, _ in
            [NativeResearchSource(n: 0, title: "Seed swap guide", url: "https://garden.test/swap", content: "Volunteers need a table.")]
        }
        let harness = try NativeTaskEngineHarness.make(repository: repository, counter: NativeTaskEngineCounter(), search: search, identity: { _ in
            NativePreferenceStore.identity(NativeWorkerIdentity(assistantName: nil, ownerName: nil), database: database)
        }) { job in
            switch job.phase {
            case "plan": return #"{"subquestions":["Which tables are needed?"]}"#
            case "review": return "{}"
            default: return "Volunteers need a table [1] \(dash) and a sign! \(party)"
            }
        }
        try await harness.start()
        let request = try NativeResearchTaskRequest(objective: "Find out what a seed swap needs", deliverables: [])
        let reference = try await harness.service.submit(origin: try NativeAskedRequestSelftest.origin(repository, "Find out what a seed swap needs"),
                                                        request: request, profile: harness.profile)
        let finished = try await harness.wait { try harness.state(reference) == .completed }
        await harness.stop()
        let report = try repository.taskReference(id: reference.id)?.snapshot?.result?.report ?? "-"
        try require(finished && report.hasPrefix("Volunteers need a table [1], and a sign.") && !report.contains(party),
                    "A research report is corrected and keeps its citation: \(report)")
    }

    static func note() throws {
        let repository = try NativeTaskDeliverySelftest.memoryRepository()
        try saved(repository)
        let work = try NativeTaskDeliverySelftest.work(repository)
        let at = NativeTaskDeliverySelftest.start.timeIntervalSince1970 + NativeTaskLineRules.spacingSeconds * 2
        let running = try NativeTaskDeliverySelftest.snapshot(work.reference, remote: work.remote, state: "running",
            checkpoint: ["note": ["text": "I'm checking the libraries \(dash) one by one! \(party)", "at": at]])
        _ = try NativeTaskDeliverySelftest.save(repository, work, running)
        let posted = try repository.deliverTaskMessages(id: work.reference.id, now: Date(timeIntervalSince1970: at)).map(\.message.text)
        try require(posted == ["I'm checking the libraries, one by one."], "A progress note is corrected: \(posted)")
    }
}
