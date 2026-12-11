import Foundation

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
        "Brief but specific reasoning tied to each novel \u{2014} e.g., open-ended questions, ethical dilemmas, social commentary, or rich symbolism that generates conversation."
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

    static func run() throws {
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
        print("  written-out calls OK (observed transcript, kept sentences, result echo, key order, other JSON, no calls, names in sentences, arriving, short results, angle brackets)")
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
}
