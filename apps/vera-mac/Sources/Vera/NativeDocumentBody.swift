import Foundation
import cmark_gfm
import cmark_gfm_extensions

enum DocumentBody {
    private enum Block {
        case heading(level: Int, text: String)
        case divider
        case prose(Node)
    }

    private final class Node {
        let pointer: UnsafeMutablePointer<cmark_node>
        init(_ pointer: UnsafeMutablePointer<cmark_node>) { self.pointer = pointer }
    }

    static func emptyHeadings(_ markdown: String) -> [String] {
        parsed(markdown) { blocks, nested in nested + unfilled(blocks) } ?? []
    }

    private static func unfilled(_ blocks: [Block]) -> [String] {
        var empty: [String] = []
        for (position, block) in blocks.enumerated() {
            guard case .heading(let level, let text) = block else { continue }
            var filled = false
            for later in blocks[(position + 1)...] {
                if case .heading(let next, _) = later, next <= level { break }
                if case .prose = later { filled = true; break }
            }
            if !filled { empty.append(text) }
        }
        return empty
    }

    static func withoutOpeningHeading(_ markdown: String, deepest level: Int) -> String {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else { return markdown }
        defer { cmark_parser_free(parser) }
        cmark_parser_feed(parser, markdown, markdown.utf8.count)
        guard let root = cmark_parser_finish(parser) else { return markdown }
        defer { cmark_node_free(root) }
        guard let first = cmark_node_first_child(root), kind(first) == "heading",
              Int(cmark_node_get_heading_level(first)) <= level else { return markdown }
        let lines = markdown.components(separatedBy: "\n")
        let start = Int(cmark_node_get_start_line(first)) - 1
        guard start >= 0, start < lines.count else { return markdown }
        if lines[start].range(of: "^ {0,3}#{1,6}([ \t]|$)", options: .regularExpression) != nil {
            return (lines[..<start] + lines[(start + 1)...]).joined(separator: "\n")
        }
        guard let underline = lines.indices.dropFirst(start + 1).first(where: { setextUnderline(lines[$0]) }) else { return markdown }
        let definitions = lines[start..<underline].prefix { $0.range(of: "^ {0,3}\\[[^\\]]+\\]:[ \t]*\\S", options: .regularExpression) != nil }
        return (lines[..<start] + definitions + lines[(underline + 1)...]).joined(separator: "\n")
    }

    static func part(_ markdown: String, own: String, others: [String]) -> String? {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else { return nil }
        defer { cmark_parser_free(parser) }
        cmark_parser_feed(parser, markdown, markdown.utf8.count)
        guard let root = cmark_parser_finish(parser) else { return nil }
        defer { cmark_node_free(root) }
        let outline = others + [own]
        func isOwn(_ shown: String) -> Bool {
            names(shown, among: [own]) || (claims(shown, own) && !names(shown, among: others))
        }
        func isOutline(_ shown: String) -> Bool {
            names(shown, among: outline) || outline.contains { claims(shown, $0) }
        }
        let lines = markdown.components(separatedBy: "\n")
        var start: Int?
        var node = cmark_node_first_child(root)
        while let current = node {
            defer { node = cmark_node_next(current) }
            guard kind(current) == "heading", Int(cmark_node_get_heading_level(current)) <= 2 else { continue }
            let shown = text(current)
            if let from = start {
                guard isOutline(shown) else { continue }
                let end = max(from, Int(cmark_node_get_start_line(current)) - 1)
                return lines[from..<min(end, lines.count)].joined(separator: "\n")
            }
            if isOwn(shown) {
                let headingStart = Int(cmark_node_get_start_line(current)) - 1
                guard headingStart >= 0, headingStart < lines.count else { return nil }
                if lines[headingStart].range(of: "^ {0,3}#{1,6}([ \t]|$)", options: .regularExpression) != nil {
                    start = headingStart + 1
                } else {
                    guard let underline = lines.indices.dropFirst(headingStart).first(where: { setextUnderline(lines[$0]) }) else { return nil }
                    start = underline + 1
                }
            }
        }
        guard let from = start else { return nil }
        return lines[from...].joined(separator: "\n")
    }

    static func headings(_ markdown: String, deepest level: Int) -> [String] {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else { return [] }
        defer { cmark_parser_free(parser) }
        cmark_parser_feed(parser, markdown, markdown.utf8.count)
        guard let root = cmark_parser_finish(parser) else { return [] }
        defer { cmark_node_free(root) }
        var found: [String] = []
        func visit(_ parent: UnsafeMutablePointer<cmark_node>) {
            var node = cmark_node_first_child(parent)
            while let current = node {
                let shape = kind(current)
                if shape == "heading", Int(cmark_node_get_heading_level(current)) <= level { found.append(text(current)) }
                if ["list", "item", "block_quote"].contains(shape) { visit(current) }
                node = cmark_node_next(current)
            }
        }
        visit(root)
        return found
    }

    static func comparable(_ heading: String) -> String {
        let unnumbered = strippingNumbering(heading)
        let words = unnumbered.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(words).split(separator: " ").joined(separator: " ")
    }

    static func names(_ heading: String, among headings: [String]) -> Bool {
        let shown = comparable(heading)
        return !shown.isEmpty && headings.contains { comparable($0) == shown }
    }

    static func titled(_ heading: String) -> String {
        let unnumbered = strippingNumbering(heading)
        let title = unnumbered.components(separatedBy: CharacterSet(charactersIn: ":\u{2013}\u{2014}")).first ?? unnumbered
        return comparable(title.components(separatedBy: " - ").first ?? title)
    }

    static func claims(_ heading: String, _ other: String) -> Bool {
        let shown = [comparable(heading), titled(heading)].filter { !$0.isEmpty }
        let wanted = Set([comparable(other), titled(other)].filter { !$0.isEmpty })
        return shown.contains { wanted.contains($0) }
    }

    private static func strippingNumbering(_ heading: String) -> String {
        let unnumbered = heading.replacingOccurrences(of: "^\\s*(\\(?[0-9]+[.):](?=\\s|$)|(step|part|section|stage)\\s+[0-9]+\\s*[.):-]?(?=\\s|$))\\s*",
                                                       with: "", options: [.regularExpression, .caseInsensitive])
        return unnumbered.rangeOfCharacter(from: .alphanumerics) == nil ? heading : unnumbered
    }

    private static func setextUnderline(_ line: String) -> Bool {
        line.range(of: "^ {0,3}(=+|-+)[ \t]*$", options: .regularExpression) != nil
    }

    static func sectionEmpty(heading: String, body: String) -> Bool {
        !emptyHeadings("## \(heading)\n\n\(body)").isEmpty
    }

    static func account(_ markdown: String) -> [String] {
        parsed(markdown) { blocks, _ in
            var points: [String] = []
            for block in blocks {
                switch block {
                case .heading(_, let text):
                    if !text.isEmpty { points.append(text) }
                case .divider:
                    continue
                case .prose(let node):
                    points += summary(node.pointer)
                }
            }
            return points
        } ?? []
    }

    private static func parsed<Value>(_ markdown: String, _ read: ([Block], [String]) -> Value) -> Value? {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else { return nil }
        defer { cmark_parser_free(parser) }
        for name in ["table", "strikethrough", "autolink", "tasklist"] {
            if let syntax = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, syntax) }
        }
        cmark_parser_feed(parser, markdown, markdown.utf8.count)
        guard let root = cmark_parser_finish(parser) else { return nil }
        defer { cmark_node_free(root) }
        var nested: [String] = []
        let blocks = children(root, nested: &nested)
        return read(blocks, nested)
    }

    private static func children(_ parent: UnsafeMutablePointer<cmark_node>, nested: inout [String]) -> [Block] {
        var blocks: [Block] = []
        var child = cmark_node_first_child(parent)
        while let node = child {
            switch kind(node) {
            case "heading":
                blocks.append(.heading(level: Int(cmark_node_get_heading_level(node)), text: text(node)))
            case "thematic_break":
                blocks.append(.divider)
            case "block_quote", "item", "tasklist":
                nested += inner(node)
                blocks.append(filled(node) ? .prose(Node(node)) : .divider)
            case "list":
                var item = cmark_node_first_child(node)
                while let current = item {
                    nested += inner(current)
                    item = cmark_node_next(current)
                }
                blocks.append(filled(node) ? .prose(Node(node)) : .divider)
            default:
                blocks.append(filled(node) ? .prose(Node(node)) : .divider)
            }
            child = cmark_node_next(node)
        }
        return blocks
    }

    private static func inner(_ container: UnsafeMutablePointer<cmark_node>) -> [String] {
        var nested: [String] = []
        let blocks = children(container, nested: &nested)
        return nested + unfilled(blocks)
    }

    private static func filled(_ node: UnsafeMutablePointer<cmark_node>) -> Bool {
        switch kind(node) {
        case "paragraph", "table_cell":
            return !text(node).isEmpty || holdsImage(node)
        case "code_block":
            let literal = cmark_node_get_literal(node).map { String(cString: $0) } ?? ""
            return !literal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "html_block":
            return visible(node)
        case "heading", "thematic_break":
            return false
        default:
            var child = cmark_node_first_child(node)
            while let current = child {
                if filled(current) { return true }
                child = cmark_node_next(current)
            }
            return false
        }
    }

    private static func visible(_ node: UnsafeMutablePointer<cmark_node>) -> Bool {
        let literal = cmark_node_get_literal(node).map { String(cString: $0) } ?? ""
        let stripped = literal.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: "", options: .regularExpression)
        return !stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func kind(_ node: UnsafeMutablePointer<cmark_node>) -> String {
        cmark_node_get_type_string(node).map { String(cString: $0) } ?? ""
    }

    private static func summary(_ node: UnsafeMutablePointer<cmark_node>) -> [String] {
        switch kind(node) {
        case "paragraph":
            return [firstSentence(text(node))].filter { !$0.isEmpty }
        case "list", "block_quote", "item", "tasklist":
            var points: [String] = []
            var child = cmark_node_first_child(node)
            while let inner = child {
                if ["item", "tasklist"].contains(kind(inner)) {
                    if let lead = firstBlock(inner) { points.append(lead) }
                } else {
                    points += summary(inner)
                }
                child = cmark_node_next(inner)
            }
            return points
        case "table":
            guard let header = cmark_node_first_child(node) else { return [] }
            var cells: [String] = []
            var cell = cmark_node_first_child(header)
            while let current = cell {
                let value = text(current)
                if !value.isEmpty { cells.append(value) }
                cell = cmark_node_next(current)
            }
            return cells.isEmpty ? [] : ["A table of " + cells.joined(separator: ", ")]
        case "code_block":
            let literal = cmark_node_get_literal(node).map { String(cString: $0) } ?? ""
            let line = literal.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
            return line.map { ["Code starting " + $0] } ?? []
        default:
            return []
        }
    }

    private static func holdsImage(_ node: UnsafeMutablePointer<cmark_node>) -> Bool {
        guard let iterator = cmark_iter_new(node) else { return false }
        defer { cmark_iter_free(iterator) }
        while true {
            let event = cmark_iter_next(iterator)
            if event == CMARK_EVENT_DONE { return false }
            if event == CMARK_EVENT_ENTER, let current = cmark_iter_get_node(iterator), kind(current) == "image" { return true }
        }
    }

    private static func firstBlock(_ item: UnsafeMutablePointer<cmark_node>) -> String? {
        var child = cmark_node_first_child(item)
        while let inner = child {
            if let lead = summary(inner).first { return lead }
            child = cmark_node_next(inner)
        }
        return nil
    }

    private static func text(_ node: UnsafeMutablePointer<cmark_node>) -> String {
        var out = ""
        guard let iterator = cmark_iter_new(node) else { return "" }
        defer { cmark_iter_free(iterator) }
        while true {
            let event = cmark_iter_next(iterator)
            if event == CMARK_EVENT_DONE { break }
            guard event == CMARK_EVENT_ENTER, let current = cmark_iter_get_node(iterator) else { continue }
            switch kind(current) {
            case "text", "code":
                if let literal = cmark_node_get_literal(current) { out += String(cString: literal) }
            case "softbreak", "linebreak":
                out += " "
            default:
                break
            }
        }
        return out.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func firstSentence(_ text: String) -> String {
        var end = text.endIndex
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .bySentences) { _, range, _, stop in
            end = range.upperBound
            stop = true
        }
        return text[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
