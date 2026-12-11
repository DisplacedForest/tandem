import Combine
import Foundation

@MainActor
enum NativeCallTranscriptSelftest {
    static let require = NativeTaskFixture.require
    static let name = NativeTaskTools.toolName
    static let sentence = NativeTaskTools.acknowledged

    static let argumentsBlock = """
    {
      "worker_type": "document",
      "objective": "Write a document listing ten classic novels suitable for a library reading circle, with a concise line on why each one suits a group discussion.",
      "asked_for_in": "document",
      "title": "Ten Classic Novels for a Library Reading Circle",
      "deliverables": [
        "One line per novel explaining why it works well for a group discussion, covering themes, character moral complexity, and discussion potential.",
        "A mix of well-known classics spanning different eras and styles to give the reading circle variety.",
        "Brief but specific reasoning tied to each novel, e.g., open-ended questions, ethical dilemmas, social commentary, or rich symbolism that generates conversation."
      ]
    }
    """

    static let resultBlock = "{\n  \"message\": \"" + sentence + "\",\n  \"started\": true\n}"
    static let callPart = "**Tool Call: " + name + "**\n```json\n" + argumentsBlock + "\n```"
    static let resultPart = "**Tool Result:**\n```json\n" + resultBlock + "\n```"
    static let observed = callPart + "\n\n" + resultPart

    static var arguments: String {
        let value = try! JSONSerialization.jsonObject(with: Data(argumentsBlock.utf8))
        return String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self)
    }

    static var result: String {
        String(decoding: try! JSONSerialization.data(withJSONObject: ["message": sentence, "started": true] as [String: Any]), as: UTF8.self)
    }

    static var turn: NativeCallTranscript.Turn {
        NativeCallTranscript.Turn(tools: [name, "web_search"], calls: [.init(name: name, arguments: arguments)], results: [result])
    }

    static func run() async throws {
        try observedReply()
        try sentencesAround()
        try resultOnly()
        try reorderedArguments()
        try otherJSON()
        try noCalls()
        try nameInSentence()
        try arriving()
        try shortResults()
        try angleBrackets()
        try inlineCodeStreams()
        try echoedPlainResult()
        try echoedBareInstruction()
        try echoedNamedInstruction()
        try await onlyTranscript()
        try await sentenceThenTranscript()
        try await whileStreaming()
        try await noCallTurn()
        print("  written-out calls OK (observed transcript, kept sentences, result echo, key order, other JSON, no calls, names in sentences, arriving, short results, angle brackets, through the loop and the saved chat)")
    }

    static func clean(_ text: String) throws {
        for leftover in [name, sentence, "```", "Tool Call", "Tool Result"] {
            try require(!text.contains(leftover), "A written-out call leaves nothing behind: \(text)")
        }
    }

    static func observedReply() throws {
        let left = NativeCallTranscript.removed(observed, turn: turn)
        try require(left.isEmpty, "A reply that only writes out the call is empty: \(left)")
        try clean(left)
    }

    static func sentencesAround() throws {
        let line = "I'll put that list together."
        for (text, expected) in [(line + "\n\n" + observed, line), (observed + "\n\n" + line, line), (line + "\n" + observed + "\n", line),
                                 (line + "\n\n" + observed + "\n\n" + line, line + "\n\n" + line)] {
            let left = NativeCallTranscript.removed(text, turn: turn)
            try require(left == expected, "The model's own sentence is kept exactly: \(left)")
            try clean(left)
        }
    }

    static func resultOnly() throws {
        for text in [resultPart, "```json\n" + resultBlock + "\n```", "~~~\n" + resultBlock + "\n~~~"] {
            let left = NativeCallTranscript.removed(text, turn: turn)
            try require(left.isEmpty, "An echoed result alone is removed: \(left)")
        }
        let line = NativeCallTranscript.removed("I'll do that.\n" + sentence, turn: turn)
        try require(line == "I'll do that.", "A line repeating the app's own result is removed: \(line)")
    }

    static func reorderedArguments() throws {
        let value = try JSONSerialization.jsonObject(with: Data(argumentsBlock.utf8)) as! [String: Any]
        let reordered = String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
            .replacingOccurrences(of: ",\"", with: ",   \"")
        try require(reordered != arguments, "The reordered arguments differ in text")
        let left = NativeCallTranscript.removed("Tool call\n```\n" + reordered + "\n```", turn: turn)
        try require(left.isEmpty, "Arguments in another key order and spacing are removed: \(left)")
    }

    static func otherJSON() throws {
        for text in ["Here is the shape:\n\n```json\n{\"title\": \"Reading circle\", \"count\": 10}\n```",
                     "**Tool Result:**\n```json\n{\"started\": false}\n```",
                     "```json\n{\"message\": \"Saved.\", \"started\": true}\n```"] {
            let left = NativeCallTranscript.removed(text, turn: turn)
            try require(left == text, "JSON that is not this turn's call or result stays: \(left)")
        }
    }

    static func noCalls() throws {
        let quiet = NativeCallTranscript.Turn(tools: [name], calls: [], results: [])
        for text in [observed, "Tool Call: something\n```json\n{\"a\": 1}\n```"] {
            try require(NativeCallTranscript.removed(text, turn: quiet) == text, "A turn without calls leaves the reply alone")
            try require(NativeCallTranscript.removed(text, arriving: true, turn: quiet) == text, "A turn without calls holds nothing back")
        }
    }

    static func nameInSentence() throws {
        for text in ["I used " + name + " to start it.", "The tool call " + name + " ran.", "Tool calls are how I start work."] {
            try require(NativeCallTranscript.removed(text, turn: turn) == text, "A tool name inside a sentence stays: \(text)")
        }
    }

    static func arriving() throws {
        for text in [observed, "I'll put that list together.\n\n" + observed] {
            for end in text.indices {
                let shown = NativeCallTranscript.removed(String(text[..<end]), arriving: true, turn: turn)
                for leftover in [name, "Tool Call", "Tool Result", sentence, "```", "worker_type"] {
                    try require(!shown.contains(leftover), "Nothing of a written-out call shows while it arrives: \(shown)")
                }
            }
        }
        let ordinary = "Here is **bold** text and a list:\n\n- one\n- two\n\nTool calls are how I start work.\nThat's all."
        let code = "```swift\nlet total = 1 + 2\nprint(total)\n```\n\nThat prints three."
        for text in [ordinary, code] {
            var inside = false
            for end in text.indices where text[end] == "\n" {
                let prefix = String(text[...end])
                let shown = NativeCallTranscript.removed(prefix, arriving: true, turn: turn)
                let line = String(prefix.dropLast().split(separator: "\n", omittingEmptySubsequences: false).last ?? "")
                if line.hasPrefix("```") { inside.toggle(); continue }
                if !inside && !line.isEmpty {
                    try require(shown.hasSuffix(line + "\n"), "A finished ordinary line shows while it arrives: \(shown)")
                }
            }
            try require(NativeCallTranscript.removed(text, arriving: true, turn: turn) == text, "An ordinary reply shows in full once complete")
            try require(NativeCallTranscript.removed(text, turn: turn) == text, "An ordinary reply is unchanged")
        }
        let partial = NativeCallTranscript.removed("```swift\nlet total = 1 + 2\n", arriving: true, turn: turn)
        try require(partial == "```swift\nlet total = 1 + 2\n", "Code unrelated to the call streams while it arrives: \(partial)")
    }

    static func inlineCodeStreams() throws {
        for (text, from) in [("`README.md` explains how to configure the project.", 2), ("``x`` is written with two marks.", 3)] {
            var count = 0
            for end in text.indices {
                count += 1
                let prefix = String(text[...end])
                let shown = NativeCallTranscript.removed(prefix, arriving: true, turn: turn)
                if count >= from { try require(shown == prefix, "Inline code at the start of a line streams: \(shown)") }
            }
        }
        let opener = "```json\n"
        for end in opener.indices {
            let shown = NativeCallTranscript.removed(String(opener[...end]), arriving: true, turn: turn)
            try require(shown.isEmpty, "A fence opener is held while it arrives: \(shown)")
        }
    }

    static func echoedPlainResult() throws {
        let instruction = "Saved. Tell the person in one short sentence what was saved, then stop."
        let message = String(decoding: try JSONSerialization.data(withJSONObject: ["message": instruction, "saved": true] as [String: Any], options: [.sortedKeys]), as: UTF8.self)
        let saved = NativeCallTranscript.Turn(tools: ["save_note"], calls: [.init(name: "save_note", arguments: "{\"text\": \"milk\"}")], results: [message])
        let text = "Tool Result:\n```text\n" + instruction + "\n```"
        let slices = (0...(instruction.count - 20)).map { String(instruction.dropFirst($0).prefix(20)) }
        for end in text.indices {
            let shown = NativeCallTranscript.removed(String(text[...end]), arriving: true, turn: saved)
            try require(!shown.contains("Tool Result") && !slices.contains(where: shown.contains), "An echoed plain result never shows while it arrives: \(shown)")
        }
        try require(NativeCallTranscript.removed(text, turn: saved).isEmpty, "An echoed plain result is removed: \(NativeCallTranscript.removed(text, turn: saved))")
        let list = "```text\nmilk, eggs, bread\n"
        let shown = NativeCallTranscript.removed(list, arriving: true, turn: saved)
        try require(shown == list, "An unrelated plain block streams while it arrives: \(shown)")
        let partial = NativeCallTranscript.removed("```text\nmilk, eg", arriving: true, turn: saved)
        try require(partial == "```text\nmilk, eg", "An unrelated plain block streams mid-line: \(partial)")
    }

    static let longInstruction = "Started. Tell the person in one short sentence that the document is under way, then stop."
    static let instructionTool = "start_background_work"

    static func instructionTurn() throws -> NativeCallTranscript.Turn {
        let message = String(decoding: try JSONSerialization.data(withJSONObject: ["message": longInstruction, "started": true] as [String: Any], options: [.sortedKeys]), as: UTF8.self)
        return NativeCallTranscript.Turn(tools: [instructionTool], calls: [.init(name: instructionTool, arguments: "{\"title\": \"Notes\"}")], results: [message])
    }

    static func neverShown(_ text: String, extra: [String], label: String) throws {
        let turn = try instructionTurn()
        let slices = (0...(longInstruction.count - 20)).map { String(longInstruction.dropFirst($0).prefix(20)) }
        for end in text.indices {
            let shown = NativeCallTranscript.removed(String(text[...end]), arriving: true, turn: turn)
            try require(!extra.contains(where: shown.contains) && !slices.contains(where: shown.contains), "\(label) never shows while it arrives: \(shown)")
        }
        let final = NativeCallTranscript.removed(text, turn: turn)
        try require(final.isEmpty, "\(label) is removed: \(final)")
    }

    static func echoedBareInstruction() throws {
        try neverShown("```text\n" + longInstruction + "\n```", extra: [], label: "A bare plain block echoing the result")
    }

    static func echoedNamedInstruction() throws {
        try neverShown("**Tool Result: " + instructionTool + "**\n```text\n" + longInstruction + "\n```",
                       extra: ["Tool Result", instructionTool], label: "A named result label and its plain block")
    }

    static func shortResults() throws {
        let done = NativeCallTranscript.Turn(tools: ["save_note"], calls: [.init(name: "save_note", arguments: "{\"text\": \"milk\"}")], results: ["Done."])
        let reply = "Done. I've saved it for you."
        try require(NativeCallTranscript.removed(reply, turn: done) == reply, "A short result never removes a sentence")
        let ok = NativeCallTranscript.Turn(tools: ["save_note"], calls: [.init(name: "save_note", arguments: "{}")], results: ["{\"message\":\"OK\"}"])
        let sentenceOK = "That's OK, it's saved.\nOK"
        try require(NativeCallTranscript.removed(sentenceOK, turn: ok) == sentenceOK, "A short result value never removes a line")
    }

    static func angleBrackets() throws {
        for (text, left) in [("<function=look>\n<parameter=q>\na\n</parameter>\n</function>\n</tool_call>", ""), ("Tips.<tool_call> Start early.", "Tips. Start early."),
                             ("<tool_call>{\"name\": \"look\", \"arguments\": {}}</tool_call>", ""), ("a < b and <b>bold</b>", "a < b and <b>bold</b>")] {
            try require(NativeStrayCall.removed(text) == left, "Angle-bracket calls are cleaned as before: \(NativeStrayCall.removed(text))")
        }
    }

    nonisolated static let notesName = "garden_notes_lookup"
    nonisolated static let notesID = "fixture-garden-notes"
    nonisolated static let notesArguments = "{\"bed\":\"north\"}"
    nonisolated static let notesPage = "Last frost: April 20"
    nonisolated static let plainAnswer = "The north bed is safe to plant after April 20."
    nonisolated static let kept = "The north bed can be planted once the frost has passed."

    nonisolated static var notesResult: String {
        (try? NativeToolLoop.serializedResult(.object(["page": .string(notesPage)]))) ?? "{}"
    }

    nonisolated static var written: String {
        "**Tool Call: " + notesName + "**\n```json\n{\n  \"bed\": \"north\"\n}\n```\n\n**Tool Result:**\n```json\n{\n  \"page\": \"" + notesPage + "\"\n}\n```"
    }

    nonisolated static var leftovers: [String] { [notesName, "Tool Call", "Tool Result", notesPage, "```"] }

    nonisolated static func notes() -> NativeToolDefinition {
        NativeToolDefinition(id: notesID, name: notesName, title: "Read the garden notes", description: "Read the garden notes for a bed",
            parameters: .object(["type": .string("object"), "properties": .object(["bed": .object(["type": .string("string")])])]),
            confirmation: .none, timeout: .seconds(10), effect: .read, isAvailable: { true },
            execute: { _ in .object(["page": .string(notesPage)]) })
    }

    nonisolated static func pieces(_ text: String) -> [NativeChatStreamSnapshot] {
        stride(from: 4, to: text.count, by: 4).map { NativeChatStreamSnapshot(content: String(text.prefix($0)), toolCalls: [], finishReason: nil) }
            + [NativeChatStreamSnapshot(content: text, toolCalls: [], finishReason: "stop")]
    }

    nonisolated static func rounds(_ reply: String) -> [[NativeChatStreamSnapshot]] {
        let call = NativeChatToolCall(id: "notes-call", name: notesName, arguments: notesArguments)
        let answer = [NativeChatStreamSnapshot(content: plainAnswer, toolCalls: [], finishReason: "stop")]
        return [[NativeChatStreamSnapshot(content: "", toolCalls: [call], finishReason: "tool_calls")], pieces(reply), answer, answer]
    }

    struct Outcome {
        let shown: Message
        let saved: Message?
        let published: [String]
        let histories: [[NativeChatMessage]]
    }

    static func settled(_ store: ChatStore, replies: Int) async throws -> Message {
        try await NativeSessionFixture.eventually("The reply settles") {
            let assistant = store.selected?.messages.filter { $0.role == .assistant } ?? []
            return assistant.count == replies && assistant.last?.state == .complete
        }
        guard let reply = store.selected?.messages.last(where: { $0.role == .assistant }) else { throw NativeTaskFixture.Failure.assertion("A reply exists") }
        return reply
    }

    static func through(_ rounds: [[NativeChatStreamSnapshot]], next: Bool = true) async throws -> Outcome {
        let repository = try LocalChatRepository(inMemory: true)
        let tool = notes()
        let transport = ScriptedNativeToolTransport(rounds: rounds)
        let config = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        let store = ChatStore(nativeConfig: config, nativeTransport: transport, repository: repository, nativeEnabledToolIDs: [tool.id],
                              nativeToolRegistry: NativeToolRegistry(definitions: [tool]), artifactPersistenceEnabled: false)
        await store.connect()
        store.newConversation()
        var published: [String] = []
        let watch = store.$conversations.sink { conversations in
            published.append(contentsOf: conversations.flatMap(\.messages).filter { $0.role == .assistant }.map(\.text))
        }
        defer { watch.cancel() }
        try require(store.sendText("What do the garden notes say about the north bed?", fromComposer: true), "The message sends")
        let shown = try await settled(store, replies: 1)
        let saved = try repository.messages(conversationID: store.selectedID ?? "").last(where: { $0.role == .assistant })
        if next {
            try require(store.sendText("Thanks.", fromComposer: true), "The next message sends")
            _ = try await settled(store, replies: 2)
        }
        return Outcome(shown: shown, saved: saved, published: published, histories: transport.histories)
    }

    static func tidy(_ outcome: Outcome, expected: String?, label: String) throws {
        let text = outcome.shown.text
        for leftover in leftovers {
            try require(!text.contains(leftover), "\(label): the shown reply has no written-out call: \(text)")
        }
        if let expected { try require(text == expected, "\(label): the model's own words are kept exactly: \(text)") }
        let card = outcome.shown.toolActivities
        try require(card.count == 1 && card.first?.name == notesName && card.first?.state == .succeeded,
                    "\(label): the step the card is drawn from is still there and succeeded: \(card.map { "\($0.name) \($0.state)" })")
        try require(card.first?.result.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: String] } == ["page": notesPage],
                    "\(label): the step keeps the result the app returned: \(card.first?.result ?? "-")")
        try require(outcome.saved?.text == text, "\(label): what is saved is what was shown: \(outcome.saved?.text ?? "-")")
        try require(outcome.saved?.toolActivities.first?.state == .succeeded, "\(label): the saved reply keeps its step")
        guard outcome.histories.count >= 3, let later = outcome.histories.last else {
            throw NativeTaskFixture.Failure.assertion("\(label): the next turn reaches the model: \(outcome.histories.count)")
        }
        try require(later.last?.role == "user" && later.last?.content.contains("Thanks.") == true, "\(label): the last request is the next turn")
        let earlier = later.filter { $0.role == "assistant" }.map(\.content)
        try require(earlier.contains { $0.contains(text) }, "\(label): the next turn carries the reply as shown: \(earlier)")
        for words in outcome.histories.dropFirst().flatMap({ $0.filter { $0.role == "assistant" }.map(\.content) }) {
            for leftover in ["Tool Call", "Tool Result", "```", notesPage] {
                try require(!words.contains(leftover), "\(label): no later request carries the written-out call as the assistant's words: \(words)")
            }
        }
    }

    static func onlyTranscript() async throws {
        let outcome = try await through(rounds(written))
        try tidy(outcome, expected: plainAnswer, label: "A written-out call alone")
        try require(outcome.histories.count == 4, "A reply left empty goes back for a plain answer before the next turn: \(outcome.histories.count)")
    }

    static func sentenceThenTranscript() async throws {
        let outcome = try await through(rounds(kept + "\n\n" + written))
        try tidy(outcome, expected: kept, label: "A sentence and a written-out call")
    }

    static func whileStreaming() async throws {
        for reply in [written, kept + "\n\n" + written] {
            let outcome = try await through(rounds(reply), next: false)
            for text in outcome.published {
                for leftover in leftovers {
                    try require(!text.contains(leftover), "Nothing of a written-out call is published while it arrives: \(text)")
                }
            }
            var yielded: [String] = []
            let loop = NativeToolLoop(transport: ScriptedNativeToolTransport(rounds: rounds(reply)), registry: NativeToolRegistry(definitions: [notes()]))
            for try await snapshot in loop.stream(messages: [NativeChatMessage(role: "user", content: "What do the garden notes say about the north bed?")],
                                                  model: "local-model", enabledToolIDs: [notesID]) {
                yielded.append(snapshot.content)
            }
            for text in yielded {
                for leftover in leftovers {
                    try require(!text.contains(leftover), "Nothing of a written-out call is yielded while it arrives: \(text)")
                }
            }
            if reply != written {
                let partial = Set(yielded.filter { !$0.isEmpty && $0 != kept })
                try require(partial.count >= 2 && partial.allSatisfy { reply.hasPrefix($0) && !$0.contains("*") }, "The sentence itself streams in pieces: \(partial)")
                try require(yielded.last == kept, "The loop ends on the sentence: \(yielded.last ?? "-")")
            }
        }
    }

    static func noCallTurn() async throws {
        let text = "A **Tool Call:** line in a note looks like this:\n\n```json\n{\"bed\": \"north\", \"page\": \"" + notesPage + "\"}\n```"
        let outcome = try await through([pieces(text)], next: false)
        try require(outcome.shown.text == text && outcome.shown.toolActivities.isEmpty, "A turn without a call shows its reply unchanged: \(outcome.shown.text)")
        try require(outcome.saved?.text == text, "A turn without a call saves its reply unchanged: \(outcome.saved?.text ?? "-")")
    }
}
