import Foundation
import cmark_gfm
import cmark_gfm_extensions

enum MarkdownRepair {
    private final class Box { let text: String; init(_ text: String) { self.text = text } }
    nonisolated(unsafe) private static let cache = NSCache<NSString, Box>()

    static func apply(_ text: String) -> String {
        let key = text as NSString
        if let kept = cache.object(forKey: key) { return kept.text }
        let repaired = pipes(tildes(text))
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
        guard text.contains("|"), text.contains("](") else { return text }
        let candidate = tableRows(text)
        guard candidate != text else { return text }
        let before = Tree.signature(text, doubleTilde: false)
        let after = Tree.signature(candidate, doubleTilde: false)
        guard before.code == after.code, before.html == after.html, Set(before.links).isSubset(of: Set(after.links)),
              after.cells >= before.cells else { return text }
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

    private static let delimiterRow = try! NSRegularExpression(pattern: #"^ {0,3}\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$"#)

    static func tableRows(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        var index = 0
        while index + 1 < lines.count {
            let next = lines[index + 1]
            let isDelimiter = next.contains("-") && delimiterRow.firstMatch(in: next, range: NSRange(location: 0, length: (next as NSString).length)) != nil
            guard lines[index].contains("|"), isDelimiter else { index += 1; continue }
            lines[index] = escapeLinkPipes(lines[index])
            var row = index + 2
            while row < lines.count, !lines[row].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines[row] = escapeLinkPipes(lines[row])
                row += 1
            }
            index = row
        }
        return lines.joined(separator: "\n")
    }

    static func escapeLinkPipes(_ row: String) -> String {
        let chars = Array(row)
        var inside = Array(repeating: false, count: chars.count)
        var position = 0
        while position < chars.count {
            let char = chars[position]
            if char == "\\" { position += 2; continue }
            if char == "`" {
                position = skipCode(chars, position)
                continue
            }
            if char == "[", let end = linkEnd(chars, position) {
                for marked in position..<end { inside[marked] = true }
                position = end
                continue
            }
            position += 1
        }
        var out = ""
        var escaped = false
        for (offset, char) in chars.enumerated() {
            if char == "|", inside[offset], !escaped { out += "\\|" } else { out.append(char) }
            escaped = char == "\\" && !escaped
        }
        return out
    }

    private static func skipCode(_ chars: [Character], _ start: Int) -> Int {
        var run = 0
        while start + run < chars.count, chars[start + run] == "`" { run += 1 }
        var scan = start + run
        while scan < chars.count {
            guard chars[scan] == "`" else { scan += 1; continue }
            var length = 0
            while scan + length < chars.count, chars[scan + length] == "`" { length += 1 }
            if length == run { return scan + length }
            scan += length
        }
        return start + run
    }

    private static func linkEnd(_ chars: [Character], _ start: Int) -> Int? {
        var depth = 0
        var position = start
        while position < chars.count {
            let char = chars[position]
            if char == "\\" { position += 2; continue }
            if char == "`" { position = skipCode(chars, position); continue }
            if char == "[" { depth += 1 }
            if char == "]" {
                depth -= 1
                if depth == 0 { break }
            }
            position += 1
        }
        guard depth == 0, position + 1 < chars.count, chars[position] == "]", chars[position + 1] == "(" else { return nil }
        var parens = 0
        var scan = position + 1
        while scan < chars.count {
            let char = chars[scan]
            if char == "\\" { scan += 2; continue }
            if char == "(" { parens += 1 }
            if char == ")" {
                parens -= 1
                if parens == 0 { return scan + 1 }
            }
            scan += 1
        }
        return nil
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
