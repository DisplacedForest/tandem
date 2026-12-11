import Foundation

@MainActor
enum SourcesShownOnceSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Sources shown once: " + message) }
    }

    static func found() -> [PulseSource] {
        (1...10).map { PulseSource(n: $0, title: "Page \($0)", url: "https://\($0 <= 2 ? "library" : "site\($0)").example.org/page\($0)") }
    }

    static func reply(_ text: String, sources: [PulseSource] = found()) -> Message {
        var message = Message(role: .assistant, text: text)
        message.sources = sources
        return message
    }

    static func run() throws {
        try row()
        try chips()
        try list()
    }

    static func row() throws {
        let cited = reply("Cards are free for residents [1]. Fines stopped last year [3].")
        try require(AssistantBody.listedSources(cited).map(\.n) == [1, 3], "the row lists only the sources the reply cites, so its count is what opens")
        try require(AssistantBody.listedSources(reply("Cards are free for residents.")).isEmpty, "a reply that cites nothing has no row")
        try require(AssistantBody.listedSources(reply("See [12] for more.")).isEmpty, "a number that matches no source is not a citation")
        try require(AssistantBody.listedSources(reply("Plain.", sources: [])).isEmpty, "a reply with no sources recorded has no row")
        var delivered = cited
        delivered.delivery = NativeDeliveredMessage(referenceID: UUID().uuidString, kind: NativeDeliveredMessage.result, title: "Library cards", finished: true)
        try require(AssistantBody.listedSources(delivered).isEmpty && AssistantBody.shownText(delivered) == delivered.text, "a delivered result is unchanged")
    }

    static func chips() throws {
        let sources = found()
        try require(CitationChipRow.chips([1, 2], sources: sources, oncePerSite: true).map(\.n) == [1],
                    "two pages from one site are one chip, and it leads to the first of them")
        try require(CitationChipRow.chips([1, 3], sources: sources, oncePerSite: true).map(\.n) == [1, 3], "two sites are two chips")
        try require(CitationChipRow.chips([1, 2], sources: sources, oncePerSite: false).map(\.n) == [1, 2], "documents and reports keep a chip per source")
        let blocks = CitationResolver.blocks(text: "First point [1][2].\n\nSecond point [2].", sources: sources)
        try require(blocks.map { CitationChipRow.chips($0.refs, sources: sources, oncePerSite: true).map(\.n) } == [[1], [2]],
                    "a site cited in two paragraphs has a chip under each")
        let memory = [PulseSource(n: 1, title: "A saved note", url: ""), PulseSource(n: 2, title: "Another note", url: "")]
        try require(CitationChipRow.chips([1, 2], sources: memory, oncePerSite: true).count == 2, "sources without a site are never folded together")
    }

    static func list() throws {
        let body = "Cards are free for residents [1]. Fines stopped last year [3]."
        let written = [
            body + "\n\n## Sources\n1. [Page 1](https://library.example.org/page1)\n3. [Page 3](https://site3.example.org/page3)",
            body + "\n\n**Sources**\n- [Page 1](https://library.example.org/page1)\n- [Page 3](https://site3.example.org/page3)",
            body + "\n\nSources: [Page 1](https://library.example.org/page1), [Page 3](https://site3.example.org/page3)",
            body + "\n\n**Sources:** https://library.example.org/page1, https://site3.example.org/page3",
            body + "\n\nSources:\n1. [Page 1](https://library.example.org/page1)\n2. [Somewhere else](https://unknown.example.net/x)",
        ]
        for text in written {
            let message = reply(text)
            try require(AssistantBody.shownText(message) == body && AssistantBody.listedSources(message).map(\.n) == [1, 3],
                        "with the row shown, a sources list the model wrote is not shown: \(text.suffix(60))")
            try require(AssistantBody.copiedText(message).contains("library.example.org/page1")
                        && AssistantBody.copiedText(message).components(separatedBy: "library.example.org/page1").count == 2,
                        "copying still gives the text with one sources list")
        }
        let uncited = "Cards are free for residents."
        for tail in ["\n\n## Sources\n1. [Page 1](https://library.example.org/page1)", "\n\nSources: [Page 1](https://library.example.org/page1)"] {
            let message = reply(uncited + tail)
            try require(AssistantBody.listedSources(message).isEmpty && AssistantBody.shownText(message) == uncited + tail,
                        "with no row, the same text is left exactly as written")
        }
        let sentence = reply("My sources: the library's own page says cards are free [1]. Other sources agree [3].")
        try require(AssistantBody.shownText(sentence) == sentence.text, "a sentence that merely says sources is left alone")
        let middle = reply("Cards are free [1].\n\n## Sources\n1. [Page 1](https://library.example.org/page1)\n\nOne more thing: fines stopped last year [3].")
        try require(AssistantBody.shownText(middle) == middle.text, "a sources section with more prose after it is left alone")
        let line = reply("Cards are free [1].\n\nSources: ask at the desk.")
        try require(AssistantBody.shownText(line) == line.text, "a last line that starts with Sources but holds no link is left alone")
    }
}
