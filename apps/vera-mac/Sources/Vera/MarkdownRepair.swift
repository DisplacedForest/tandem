import Foundation
import cmark_gfm
import cmark_gfm_extensions

enum MarkdownRepair {
    private final class Box { let text: String; init(_ text: String) { self.text = text } }
    nonisolated(unsafe) private static let cache = NSCache<NSString, Box>()

    static func apply(_ text: String) -> String {
        let key = text as NSString
        if let kept = cache.object(forKey: key) { return kept.text }
        let repaired = tildes(pipes(text))
        cache.setObject(Box(repaired), forKey: key)
        return repaired
    }

    static func tildes(_ text: String) -> String {
        guard text.contains("~") else { return text }
        let intended = Tree.signature(text, doubleTilde: true)
        guard Tree.signature(text, doubleTilde: false) != intended else { return text }
        let candidate = escapeTildes(text)
        return Tree.signature(candidate, doubleTilde: false) == intended ? candidate : text
    }

    static func pipes(_ text: String) -> String {
        guard text.contains("|"), text.contains("](") || text.contains("][") || text.contains("]:") else { return text }
        let candidate = tableRows(text)
        guard candidate != text else { return text }
        let before = Tree.signature(text, doubleTilde: false)
        let after = Tree.signature(candidate, doubleTilde: false)
        guard contained(before.code, in: after.code), contained(before.html, in: after.html), after.cells >= before.cells else { return text }
        return candidate
    }

    private static let protectedSpan = try! NSRegularExpression(
        pattern: #"<[A-Za-z][A-Za-z0-9+.-]*:[^>\s]*>|<[^>\s@]+@[^>\s]+>|(?:https?://|www\.)[^\s<]*"#)
    private static let lone = try! NSRegularExpression(pattern: #"(?<![~\\])~(?!~)"#)

    static func escapeTildes(_ text: String) -> String {
        var fence: Character?
        var fenceLength = 0
        let lines = text.components(separatedBy: "\n").map { raw -> String in
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            let ending = raw.hasSuffix("\r") ? "\r" : ""
            let trimmed = line.drop { $0 == " " }
            let indent = line.count - trimmed.count
            if let mark = fence {
                let run = trimmed.prefix { $0 == mark }
                if indent < 4, run.count >= fenceLength, trimmed.dropFirst(run.count).allSatisfy({ $0 == " " || $0 == "\t" }) { fence = nil }
                return raw
            }
            if indent < 4, let mark = trimmed.first, mark == "`" || mark == "~" {
                let run = trimmed.prefix { $0 == mark }
                if run.count >= 3 {
                    fence = mark
                    fenceLength = run.count
                    return raw
                }
            }
            if indent >= 4 || line.hasPrefix("\t") { return raw }
            return escapeLine(line) + ending
        }
        return lines.joined(separator: "\n")
    }

    private static func escapeLine(_ line: String) -> String {
        var out = ""
        var rest = Substring(line)
        while let tick = rest.firstIndex(of: "`") {
            out += escapeProse(rest[..<tick])
            let run = rest[tick...].prefix { $0 == "`" }
            var search = rest[run.endIndex...]
            var closed: Range<Substring.Index>?
            while let found = search.range(of: String(run)) {
                let after = search[found.upperBound...].first
                let before = found.lowerBound > search.startIndex ? search[search.index(before: found.lowerBound)] : nil
                if after != "`", before != "`" { closed = found; break }
                search = search[search.index(after: found.lowerBound)...]
            }
            if let closed {
                out += rest[tick..<closed.upperBound]
                rest = rest[closed.upperBound...]
            } else {
                out += run
                rest = rest[run.endIndex...]
            }
        }
        out += escapeProse(rest)
        return out
    }

    private static func escapeProse(_ text: Substring) -> String {
        let source = String(text)
        let ns = source as NSString
        var out = ""
        var last = 0
        for match in protectedSpan.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            out += lone.stringByReplacingMatches(in: ns.substring(with: NSRange(location: last, length: match.range.location - last)),
                                                 range: NSRange(location: 0, length: match.range.location - last), withTemplate: #"\\~"#)
            out += ns.substring(with: match.range)
            last = match.range.location + match.range.length
        }
        let tail = ns.substring(from: last)
        out += lone.stringByReplacingMatches(in: tail, range: NSRange(location: 0, length: (tail as NSString).length), withTemplate: #"\\~"#)
        return out
    }

    static func tableLines(_ text: String) -> Set<Int> { blockLines(text, kinds: ["table_header", "table_row"]) }

    static func blockLines(_ text: String, kinds: Set<String>) -> Set<Int> {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT | CMARK_OPT_SOURCEPOS) else { return [] }
        defer { cmark_parser_free(parser) }
        for name in ["autolink", "strikethrough", "tagfilter", "tasklist", "table"] {
            if let syntax = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, syntax) }
        }
        cmark_parser_feed(parser, text, text.utf8.count)
        guard let root = cmark_parser_finish(parser), let iterator = cmark_iter_new(root) else { return [] }
        defer { cmark_iter_free(iterator); cmark_node_free(root) }
        var lines: Set<Int> = []
        while true {
            let event = cmark_iter_next(iterator)
            if event == CMARK_EVENT_DONE { break }
            guard event == CMARK_EVENT_ENTER, let node = cmark_iter_get_node(iterator),
                  let kind = cmark_node_get_type_string(node).map({ String(cString: $0) }), kinds.contains(kind) else { continue }
            if kind == "table_header" {
                let line: Int
                if let row = cmark_node_next(node) {
                    line = Int(cmark_node_get_start_line(row)) - 3
                } else if let table = cmark_node_parent(node) {
                    line = Int(cmark_node_get_end_line(table)) - 2
                } else {
                    continue
                }
                if line >= 0 { lines.insert(line) }
                continue
            }
            let first = Int(cmark_node_get_start_line(node)) - 1
            let last = Int(cmark_node_get_end_line(node)) - 1
            if first >= 0, last >= first { lines.formUnion(first...last) }
        }
        return lines
    }

    static func tableRows(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        let code = blockLines(text, kinds: ["code_block", "html_block"])
        var trial = lines
        let labels = definitions(lines)
        for index in trial.indices where !code.contains(index) && trial[index].contains("|") { trial[index] = escapeLinkPipes(trial[index], labels: labels) }
        let rows = tableLines(trial.joined(separator: "\n")).union(tableLines(text)).subtracting(code)
        var kept = lines
        for index in rows where index < kept.count { kept[index] = trial[index] }
        return kept.joined(separator: "\n")
    }

    static func contained(_ part: [String], in whole: [String]) -> Bool {
        var counts: [String: Int] = [:]
        for item in whole { counts[item, default: 0] += 1 }
        for item in part {
            guard let count = counts[item], count > 0 else { return false }
            counts[item] = count - 1
        }
        return true
    }

    private static let definition = try! NSRegularExpression(pattern: #"^ {0,3}\[((?:\\.|[^\]\\])+)\]:"#)

    static func definitions(_ lines: [String]) -> Set<String> {
        Set(lines.compactMap { line -> String? in
            let ns = line as NSString
            guard let match = definition.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
            return LinkSpans.label(ns.substring(with: match.range(at: 1)))
        })
    }

    static func escapeLinkPipes(_ row: String, labels: Set<String> = []) -> String {
        let units = Array(row.utf16)
        let inside = LinkSpans.inside(units, labels: labels)
        let pipe = UInt16(UInt8(ascii: "|"))
        let backslash = UInt16(UInt8(ascii: "\\"))
        var out: [UInt16] = []
        out.reserveCapacity(units.count)
        var escaped = false
        for (offset, unit) in units.enumerated() {
            if unit == pipe, inside[offset], !escaped { out.append(backslash) }
            out.append(unit)
            escaped = unit == backslash && !escaped
        }
        return String(utf16CodeUnits: out, count: out.count)
    }

    enum Tree {
        struct Signature: Equatable {
            var nodes: [String] = []
            var code: [String] = []
            var html: [String] = []
            var links: [String] = []
            var cells = 0
        }

        static func signature(_ text: String, doubleTilde: Bool) -> Signature {
            cmark_gfm_core_extensions_ensure_registered()
            let options = CMARK_OPT_DEFAULT | (doubleTilde ? CMARK_OPT_STRIKETHROUGH_DOUBLE_TILDE : 0)
            guard let parser = cmark_parser_new(options) else { return Signature() }
            defer { cmark_parser_free(parser) }
            for name in ["autolink", "strikethrough", "tagfilter", "tasklist", "table"] {
                if let syntax = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, syntax) }
            }
            cmark_parser_feed(parser, text, text.utf8.count)
            guard let root = cmark_parser_finish(parser), let iterator = cmark_iter_new(root) else { return Signature() }
            defer { cmark_iter_free(iterator); cmark_node_free(root) }
            var found = Signature()
            var pending = ""
            func flush() {
                if !pending.isEmpty { found.nodes.append("text:" + pending); pending = "" }
            }
            while true {
                let event = cmark_iter_next(iterator)
                if event == CMARK_EVENT_DONE { break }
                guard let node = cmark_iter_get_node(iterator) else { continue }
                let kind = cmark_node_get_type_string(node).map { String(cString: $0) } ?? ""
                let literal = cmark_node_get_literal(node).map { String(cString: $0) } ?? ""
                if kind == "text", event == CMARK_EVENT_ENTER { pending += literal; continue }
                flush()
                if event == CMARK_EVENT_EXIT { found.nodes.append("/" + kind); continue }
                found.nodes.append(kind)
                switch kind {
                case "code", "code_block": found.code.append(literal)
                case "html_block", "html_inline": found.html.append(literal)
                case "link", "image": found.links.append(cmark_node_get_url(node).map { String(cString: $0) } ?? "")
                case "table_cell": found.cells += 1
                default: break
                }
            }
            flush()
            return found
        }
    }
}
