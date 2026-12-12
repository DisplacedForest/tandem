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
            try require(AssistantBody.copiedText(message) == CitationResolver.exportText(text, sources: message.sources)
                        && AssistantBody.copiedText(message).contains("library.example.org/page1"),
                        "copying gives what it gave before, with the sources in it")
        }
        let uncited = "Cards are free for residents."
        for tail in ["\n\n## Sources\n1. [Page 1](https://library.example.org/page1)", "\n\nSources: [Page 1](https://library.example.org/page1)"] {
            let message = reply(uncited + tail)
            try require(AssistantBody.listedSources(message).isEmpty && AssistantBody.shownText(message) == uncited + tail,
                        "with no row, the same text is left exactly as written")
        }
        let asked = reply("Here are good places to start [1].\n\n## Sources\n- The Swift book, for the language itself\n- Hacking with Swift, for small projects\n- The forums, when you get stuck")
        try require(AssistantBody.shownText(asked) == asked.text && AssistantBody.listedSources(asked).map(\.n) == [1],
                    "a list he asked for under a Sources heading stays, because it isn't a list of the reply's own sources")
        let local = reply("You prefer short answers [1].\n\nSources:\n1. A saved note", sources: [PulseSource(n: 1, title: "A saved note", url: "")])
        try require(AssistantBody.shownText(local) == "You prefer short answers [1]." && AssistantBody.copiedText(local) == local.text,
                    "a written list naming a saved note is hidden beside the row, and copying keeps it")
        let arriving = "Cards are free for residents [1].\n\n## Sources\n1. [Page 1](https://library.example.org/page1)\n2"
        var partial = reply(arriving)
        partial.state = .streaming
        try require(AssistantBody.shownText(partial) == "Cards are free for residents [1].", "while a reply is arriving, a half-written entry doesn't bring the list back")
        partial.text = "Cards are free for residents [1].\n\n## Sources"
        try require(AssistantBody.shownText(partial) == "Cards are free for residents [1].", "nor does a heading with nothing under it yet")
        partial.text = "Cards are free for residents [1].\n\nSources: [Pa"
        try require(AssistantBody.shownText(partial) == "Cards are free for residents [1].", "nor a one-line list that has only just begun")
        let whole = reply("First I checked the city's page [1].\n\nThe city card is the better pick.\n\nSources: [Page 1](https://library.example.org/page1)")
        var answer = whole
        answer.text = "The city card is the better pick.\n\nSources: [Page 1](https://library.example.org/page1)"
        try require(AssistantBody.shownText(answer, whole: whole) == "The city card is the better pick." && AssistantBody.listedSources(whole).map(\.n) == [1],
                    "when only the answer part of a reply is drawn, the written list is hidden by what the whole reply cites")
        let guide = [PulseSource(n: 1, title: "The guide", url: "https://docs.example.org/guide")]
        let further = reply("Start with the guide [1].\n\n## Sources\n- [Install](https://docs.example.org/guide/install)\n- [Tutorial](https://docs.example.org/guide/tutorial)\n- [Reference](https://docs.example.org/guide/reference)", sources: guide)
        try require(AssistantBody.shownText(further) == further.text, "pages that only share the start of a source's address are not that source, so a further-reading list stays")
        try require(CitationResolver.mentions("https://docs.example.org/guide", in: "see https://docs.example.org/guide.")
                    && CitationResolver.mentions("https://docs.example.org/guide", in: "[the guide](https://docs.example.org/guide/)")
                    && !CitationResolver.mentions("https://docs.example.org/guide", in: "https://docs.example.org/guidebook")
                    && !CitationResolver.mentions("https://docs.example.org/guide", in: "https://docs.example.org/guide/install"),
                    "an address counts only when it is the whole address")
        let between = "I found the fee table [1].\n\n## Sources\n1. [Page 1](https://library.example.org/page1)"
        let drawn = ReplyWorkSaid.resolved(between, sources: found())
        try require(drawn.blocks.map(\.text).joined(separator: "\n\n").contains("## Sources") && drawn.blocks.contains { $0.refs == [1] },
                    "text shown between the steps keeps everything the model wrote there, and still gets its chips")
        let bare = reply(body + "\n\n---\n\n*Sources: [1], [3]*")
        try require(AssistantBody.shownText(bare) == body && AssistantBody.listedSources(bare).map(\.n) == [1, 3],
                    "a last line that only lists the reply's own source numbers is hidden, with the divider above it")
        let only = reply("Cards are free for residents. Fines stopped last year.\n\n---\n\n*Sources: [1], [3]*")
        try require(AssistantBody.shownText(only) == "Cards are free for residents. Fines stopped last year." && AssistantBody.listedSources(only).map(\.n) == [1, 3],
                    "a reply whose only citations are its closing line of source numbers still gets its row, and the line is hidden")
        for line in ["Sources: [1, 3]", "**Sources:** [1-3]", "Sources: [1], [2\u{2013}3] and [4]"] {
            let grouped = reply(body + "\n\n---\n\n" + line)
            try require(AssistantBody.shownText(grouped) == body, "source numbers written as a group or a range are the same closing line: \(line)")
        }
        let unknown = reply(body + "\n\nSources: [1], [42]")
        try require(AssistantBody.shownText(unknown) == unknown.text, "a line of numbers that aren't all the reply's sources is left alone")
        let ruled = reply(body + "\n\n---\n\nOne more thing [3].")
        try require(AssistantBody.shownText(ruled) == ruled.text, "a divider with prose after it is never touched")
        let sentence = reply("My sources: the library's own page says cards are free [1]. Other sources agree [3].")
        try require(AssistantBody.shownText(sentence) == sentence.text, "a sentence that merely says sources is left alone")
        let middle = reply("Cards are free [1].\n\n## Sources\n1. [Page 1](https://library.example.org/page1)\n\nOne more thing: fines stopped last year [3].")
        try require(AssistantBody.shownText(middle) == middle.text, "a sources section with more prose after it is left alone")
        let line = reply("Cards are free [1].\n\nSources: ask at the desk.")
        try require(AssistantBody.shownText(line) == line.text, "a last line that starts with Sources but holds no link is left alone")
    }
}
