import Foundation
import cmark_gfm
import cmark_gfm_extensions

enum MarkdownRepairProbe {
    struct Shape: Equatable {
        var struck: [String] = []
        var rows: [Int] = []
        var links: [String] = []
        var text = ""
    }

    static func shape(_ markdown: String) -> Shape {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else { return Shape() }
        defer { cmark_parser_free(parser) }
        for name in ["autolink", "strikethrough", "tagfilter", "tasklist", "table"] {
            if let syntax = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, syntax) }
        }
        cmark_parser_feed(parser, markdown, markdown.utf8.count)
        guard let root = cmark_parser_finish(parser), let iterator = cmark_iter_new(root) else { return Shape() }
        defer { cmark_iter_free(iterator); cmark_node_free(root) }
        var found = Shape()
        while true {
            let event = cmark_iter_next(iterator)
            if event == CMARK_EVENT_DONE { break }
            guard event == CMARK_EVENT_ENTER, let node = cmark_iter_get_node(iterator) else { continue }
            let kind = cmark_node_get_type_string(node).map { String(cString: $0) } ?? ""
            switch kind {
            case "strikethrough": found.struck.append(literal(node))
            case "table_row":
                var cells = 0
                var cell = cmark_node_first_child(node)
                while let current = cell { cells += 1; cell = cmark_node_next(current) }
                found.rows.append(cells)
            case "link": found.links.append(cmark_node_get_url(node).map { String(cString: $0) } ?? "")
            case "text": found.text += cmark_node_get_literal(node).map { String(cString: $0) } ?? ""
            default: break
            }
        }
        return found
    }

    private static func literal(_ node: UnsafeMutablePointer<cmark_node>) -> String {
        var out = ""
        var child = cmark_node_first_child(node)
        while let current = child {
            out += cmark_node_get_literal(current).map { String(cString: $0) } ?? ""
            child = cmark_node_next(current)
        }
        return out
    }
}

extension SelfTest {
    static func runMarkdownRepair() throws {
        let require = NativeTaskFixture.require
        let probe = MarkdownRepairProbe.self
        let amounts = "about ~$20 a month, up to ~$240 a year"
        try require(!probe.shape("Basic is ~$20/mo (~$240/yr).").struck.isEmpty, "Unrepaired, a pair of single tildes is struck through (the fault being fixed)")
        let chat = probe.shape(MarkdownRepair.apply(SourceFormatter.apply(amounts)))
        let document = probe.shape(MarkdownRepair.apply(amounts))
        try require(chat.struck.isEmpty && chat.text == amounts && document.struck.isEmpty && document.text == amounts,
                    "Approximate amounts keep both tildes and nothing is struck, in a reply and a document: \(chat.text)")
        let pricing = "| Plan | Cost |\n|---|---|\n| Basic | ~$20/mo (~$240/yr) |\n| Pro | ~$45/mo |"
        try require(!probe.shape(pricing).struck.isEmpty, "Unrepaired, the pricing table strikes text (the fault being fixed)")
        let table = probe.shape(MarkdownRepair.apply(pricing))
        try require(table.struck.isEmpty && table.rows == [2, 2] && table.text.contains("~$20/mo (~$240/yr)"), "A pricing table keeps its tildes and columns: \(table)")
        try require(probe.shape(MarkdownRepair.apply("~~gone~~")).struck == ["gone"], "Two tildes still strike through")
        try require(probe.shape(MarkdownRepair.apply("keep ~~this~~ and ~5 more")).struck == ["this"], "A real strikethrough beside an approximate number")

        let cited = """
            | Source | Seeds | Years |
            |---|---|---|
            | [Seed Viability Chart | Johnny's Selected Seeds](https://www.johnnyseeds.com/viability) | Tomato | 4 |
            | [Saving Seeds | University Extension](https://extension.example.edu/seeds "Guide | Extension") | Bean | 3 |
            | https://www.seedsavers.example/storage | Lettuce | 1 |
            | [https://plain.example/page](https://plain.example/page) | Onion | 1 |
            """
        let broken = probe.shape(cited)
        try require(broken.rows != [3, 3, 3, 3] || broken.text.contains("]("), "Unrepaired, the citation table loses its columns (the fault being fixed): \(broken.rows)")
        for (name, prepared) in [("reply", MarkdownRepair.apply(SourceFormatter.apply(cited))), ("document", MarkdownRepair.apply(cited))] {
            let shape = probe.shape(prepared)
            try require(shape.rows == [3, 3, 3, 3], "The citation table keeps three columns in a \(name): \(shape.rows)")
            try require(shape.links.contains("https://www.johnnyseeds.com/viability") && shape.links.contains("https://extension.example.edu/seeds")
                        && shape.links.contains("https://plain.example/page") && shape.links.contains("https://www.seedsavers.example/storage"),
                        "Every source in the table is a working link in a \(name): \(shape.links)")
            try require(shape.text.contains("Seed Viability Chart | Johnny's Selected Seeds") && !shape.text.contains("]("), "Link titles keep their pipe and no fragments show in a \(name)")
        }
        let urls = SourceFormatter.apply("| a | https://one.example https://two.example |")
        try require(!urls.contains("\n- ") && urls.contains("[one.example](https://one.example)"), "A run of addresses inside a table row isn't turned into bullets: \(urls)")
        let nested = SourceFormatter.apply("[https://plain.example/page](https://plain.example/page)")
        try require(nested == "[https://plain.example/page](https://plain.example/page)", "An address that is already link text isn't linked again: \(nested)")
        try require(SourceFormatter.apply("see https://a.example/x|next") == "see [a.example](https://a.example/x)|next", "A bare address stops at a pipe")

        let untouched = ["```\nlet x = ~1\n```", "Use `~/notes` here", "    indented ~code~", "<https://a.example/~u>", "https://a.example/~u and https://b.example/~v",
                         "~~~\nfenced ~ code\n~~~", "Already \\~ escaped"]
        for sample in untouched {
            try require(MarkdownRepair.apply(sample) == sample, "Code, addresses and escapes are left as written: \(sample)")
        }
        try require(MarkdownRepair.apply("Plain text with no tildes or links.") == "Plain text with no tildes or links.", "Ordinary text is unchanged")
        print("  markdown repair OK (single tildes stay literal in replies, documents and tables, double tildes strike, pipes in link titles keep table columns, links in cells work, code and addresses untouched)")
    }
}
