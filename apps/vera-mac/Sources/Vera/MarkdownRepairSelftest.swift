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
        let urls = SourceFormatter.apply("| a | b |\n|---|---|\n| a | https://one.example https://two.example |")
        try require(!urls.contains("\n- ") && urls.contains("[one.example](https://one.example)"), "A run of addresses inside a table row isn't turned into bullets: \(urls)")
        let nested = SourceFormatter.apply("[https://plain.example/page](https://plain.example/page)")
        try require(nested == "[https://plain.example/page](https://plain.example/page)", "An address that is already link text isn't linked again: \(nested)")
        let maps = "Directions: https://maps.example/dir?waypoints=New+York|Philadelphia"
        try require(SourceFormatter.apply(maps) == "Directions: [maps.example](https://maps.example/dir?waypoints=New+York|Philadelphia)",
                    "Outside a table an address keeps its pipe: \(SourceFormatter.apply(maps))")
        let directions = "Directions: https://maps.example/dir?waypoints=Paris|Berlin\n| Plan | Cost |\n|---|---|\n| Basic | $20 |"
        for (name, sample) in [("paragraph", directions),
                               ("list", "- " + directions.replacingOccurrences(of: "\n", with: "\n  ")),
                               ("quote", "> " + directions.replacingOccurrences(of: "\n", with: "\n> "))] {
            try require(MarkdownRepair.tableLines(sample) == [1, 3], "Only the header and body row are table lines in a \(name)")
            let formatted = SourceFormatter.apply(sample)
            for (path, prepared) in [("formatted", formatted), ("repaired", MarkdownRepair.apply(formatted))] {
                let shape = probe.shape(prepared)
                try require(prepared.contains("[maps.example](https://maps.example/dir?waypoints=Paris|Berlin)")
                            && shape.links == ["https://maps.example/dir?waypoints=Paris|Berlin"],
                            "Directions immediately before a table keep their full address in a \(path) \(name): \(prepared)")
                try require(shape.rows == [2] && shape.text.contains("Plan") && shape.text.contains("Cost")
                            && shape.text.contains("Basic") && shape.text.contains("$20"),
                            "The table immediately after directions keeps its header and row in a \(path) \(name): \(shape)")
            }
        }
        let headerOnly = "Directions: https://maps.example/dir?waypoints=Paris|Berlin\n| Plan | Cost |\n|---|---|"
        try require(MarkdownRepair.tableLines(headerOnly) == [1]
                    && SourceFormatter.apply(headerOnly).contains("[maps.example](https://maps.example/dir?waypoints=Paris|Berlin)"),
                    "A table with only a header leaves the preceding directions intact")
        let sourcesBeforeTable = "https://one.example https://two.example\n\n| Plan | Source |\n|---|---|\n| Basic | https://a.example/x|next |"
        let sourcesFormatted = SourceFormatter.apply(sourcesBeforeTable)
        try require(sourcesFormatted.contains("- [one.example](https://one.example)\n- [two.example](https://two.example)")
                    && sourcesFormatted.contains("[a.example](https://a.example/x)|next"),
                    "Turning earlier addresses into bullets preserves the later table's cell edges: \(sourcesFormatted)")
        try require(SourceFormatter.apply("| A | B |\n|---|---|\n| https://a.example/x|next |").contains("[a.example](https://a.example/x)|next"),
                    "Inside a table a bare address stops at the cell's edge")

        let untouched = ["```\nlet x = ~1\n```", "Use `~/notes` here", "    indented ~code~", "<https://a.example/~u>", "https://a.example/~u and https://b.example/~v",
                         "~~~\nfenced ~ code\n~~~", "Already \\~ escaped"]
        for sample in untouched {
            try require(MarkdownRepair.apply(sample) == sample, "Code, addresses and escapes are left as written: \(sample)")
        }
        try require(MarkdownRepair.apply("Plain text with no tildes or links.") == "Plain text with no tildes or links.", "Ordinary text is unchanged")
        let nestedCode = ["> ```sh\n> cd ~/notes\n> ```\n\nAbout ~$20/mo (~$240/yr).", "- ```sh\n  cd ~/notes\n  ```\n\nAbout ~$20/mo (~$240/yr).",
                          "Run `cd\n~/notes` then ~$20/mo (~$240/yr).", "Use ``a ```~b~` ~c~ `` here."]
        for sample in nestedCode {
            let repaired = MarkdownRepair.apply(sample)
            try require(probe.shape(repaired).text.contains("\\~") == false && MarkdownRepair.Tree.signature(repaired, doubleTilde: false).code
                        == MarkdownRepair.Tree.signature(sample, doubleTilde: false).code, "Code inside quotes, lists and spans keeps its text exactly: \(sample)")
        }
        let email = "Write to <sales~us@example.com> or ~$20/mo (~$240/yr)."
        try require(probe.shape(MarkdownRepair.apply(email)).links.contains("mailto:sales~us@example.com"), "An email link keeps its address")
        let crlf = "```\r\ncode\r\n```\r\n\r\n| Plan | Cost |\r\n|---|---|\r\n| Basic | ~$20/mo (~$240/yr) |\r\n"
        let crlfShape = probe.shape(MarkdownRepair.apply(crlf))
        try require(crlfShape.struck.isEmpty && crlfShape.text.contains("~$20/mo (~$240/yr)"), "Text after a closed code block with Windows line endings is still repaired")
        let bracketed = "| Source | Cost |\n|---|---|\n| [Guide [PDF] | Extension](https://example.org) | $20 |\n| [`Guide` | Extension](https://example.net) | $30 |"
        let bracketShape = probe.shape(MarkdownRepair.apply(bracketed))
        try require(bracketShape.rows == [2, 2] && bracketShape.links == ["https://example.org", "https://example.net"] && bracketShape.text.contains("$20"),
                    "Nested brackets and code in a link title keep the table's columns: \(bracketShape)")
        let combined = "| Source | Cost |\n|---|---|\n| [Plan | Vendor](https://example.com/plan) | about ~$20 a month, up to ~$240 a year (~$24 saved) |"
        let combinedShape = probe.shape(MarkdownRepair.apply(combined))
        try require(combinedShape.rows == [2] && combinedShape.struck.isEmpty && combinedShape.text.contains("~$240 a year (~$24 saved)"),
                    "A cell restored by the pipe repair has its amounts repaired too: \(combinedShape)")
        let command = "| Source | Command |\n|---|---|\n| [Install guide | Publisher](https://example.com/install) | `npm install` |"
        let commandRepaired = MarkdownRepair.apply(command)
        try require(probe.shape(commandRepaired).rows == [2] && MarkdownRepair.Tree.signature(commandRepaired, doubleTilde: false).code == ["npm install"],
                    "A code cell restored by fixing the table is kept")
        let codeLabel = "| Source | Cost |\n|---|---|\n| [Understanding `A | B`](https://example.com/guide) | $5 |"
        let codeLabelShape = probe.shape(MarkdownRepair.apply(codeLabel))
        try require(codeLabelShape.rows == [2] && codeLabelShape.links == ["https://example.com/guide"], "A link title holding code keeps the table's columns: \(codeLabelShape)")
        let reference = "| Source | Cost |\n|---|---|\n| [Guide | Publisher][g] | $20 |\n\n[g]: https://example.com/guide"
        let referenceShape = probe.shape(MarkdownRepair.apply(SourceFormatter.apply(reference)))
        try require(referenceShape.rows == [2] && referenceShape.links == ["https://example.com/guide"] && referenceShape.text.contains("$20"),
                    "A reference-style citation keeps the table's columns: \(referenceShape)")
        let autolinked = "| Source | Cost |\n|---|---|\n| [Guide | www.example.com](https://example.com/guide) | $20 |"
        for (name, prepared) in [("reply", MarkdownRepair.apply(SourceFormatter.apply(autolinked))), ("document", MarkdownRepair.apply(autolinked))] {
            let shape = probe.shape(prepared)
            try require(shape.rows == [2] && shape.links == ["https://example.com/guide"] && shape.text.contains("$20"),
                        "A link title holding an address keeps the table's columns in a \(name): \(shape)")
        }
        let heading = "Maps | Directions\n-----------------\nhttps://maps.example/dir?waypoints=Paris|Berlin"
        try require(SourceFormatter.apply(heading).contains("(https://maps.example/dir?waypoints=Paris|Berlin)"),
                    "A heading that only looks like a table doesn't cut an address short: \(SourceFormatter.apply(heading))")
        for (name, nested) in [("list", "1. Sources\n\n    | Source | Cost |\n    |---|---|\n    | [Guide | Publisher](https://example.com/guide) | $20 |"),
                               ("quote", "> | Source | Cost |\n> |---|---|\n> | [Guide | Publisher](https://example.com/guide) | $20 |")] {
            for (path, prepared) in [("reply", MarkdownRepair.apply(SourceFormatter.apply(nested))), ("document", MarkdownRepair.apply(nested))] {
                let shape = probe.shape(prepared)
                try require(shape.rows == [2] && shape.links == ["https://example.com/guide"] && shape.text.contains("$20"),
                            "A citation table inside a \(name) keeps its columns in a \(path): \(shape)")
            }
        }
        let fenced = "```\n[a | b](https://example.com)\n```"
        try require(MarkdownRepair.apply(fenced) == fenced, "A link written inside a code block is left as written")
        for prose in ["[Guide | Publisher][]\n\n[Guide | Publisher]: https://example.com/guide", "[Guide][Publisher|Guide]\n\n[Publisher|Guide]: https://example.com/guide"] {
            try require(MarkdownRepair.apply(prose) == prose && probe.shape(MarkdownRepair.apply(prose)).links == ["https://example.com/guide"],
                        "A reference link outside a table is left as written and still works: \(prose)")
        }
        let mixed = "See [the `A | B` operator](https://example.com/operators).\n\n| Source | Example |\n|---|---|\n| [Guide | Publisher](https://example.com/guide) | `A \\| B` |"
        let mixedRepaired = MarkdownRepair.apply(mixed)
        try require(mixedRepaired.hasPrefix("See [the `A | B` operator](https://example.com/operators).") && probe.shape(mixedRepaired).rows == [2]
                    && MarkdownRepair.Tree.signature(mixedRepaired, doubleTilde: false).code == ["A | B", "A | B"],
                    "Code in ordinary text is untouched while the table beside it is repaired: \(MarkdownRepair.Tree.signature(mixedRepaired, doubleTilde: false).code)")
        let tableReference = "| Source | Cost |\n|---|---|\n| [Guide | Publisher][] | $20 |\n\n[Guide | Publisher]: https://example.com/guide"
        let tableReferenceShape = probe.shape(MarkdownRepair.apply(tableReference))
        try require(tableReferenceShape.rows == [2] && tableReferenceShape.links == ["https://example.com/guide"] && tableReferenceShape.text.contains("$20"),
                    "A collapsed reference inside a table still matches its definition: \(tableReferenceShape)")
        let headerBroken = "| Feature | [Basic | Acme](https://acme.example/basic) |\n|---|---|\n| Sources | https://one.example https://two.example |"
        let headerShape = probe.shape(MarkdownRepair.apply(SourceFormatter.apply(headerBroken)))
        try require(headerShape.rows == [2] && headerShape.links == ["https://acme.example/basic", "https://one.example", "https://two.example"],
                    "A table whose header holds a link pipe keeps its address cell in a reply: \(headerShape)")
        let shortcut = "| Source | Cost |\n|---|---|\n| [Guide | Publisher] | $20 |\n\n[Guide | Publisher]: https://example.com/guide"
        for (name, prepared) in [("reply", MarkdownRepair.apply(SourceFormatter.apply(shortcut))), ("document", MarkdownRepair.apply(shortcut))] {
            let shape = probe.shape(prepared)
            try require(shape.rows == [2] && shape.links == ["https://example.com/guide"] && shape.text.contains("$20"),
                        "A shortcut reference keeps the table's columns in a \(name): \(shape)")
        }
        try require(MarkdownRepair.apply("| A | B |\n|---|---|\n| [draft | v2] | x |") == "| A | B |\n|---|---|\n| [draft | v2] | x |",
                    "Brackets with no matching definition are ordinary text and keep the table as written")
        let started = Date()
        let hostile = String(repeating: "[", count: 16_000) + String(repeating: "x", count: 16_000) + " ~a~ | b"
        _ = MarkdownRepair.apply(SourceFormatter.apply(hostile))
        try require(Date().timeIntervalSince(started) < 2, "Malformed long text is repaired quickly: \(Date().timeIntervalSince(started))")
        print("  markdown repair OK (single tildes stay literal in replies, documents and tables, double tildes strike, pipes in link titles keep table columns, links in cells work, code, email links and Windows line endings handled, malformed text fast)")
    }
}
