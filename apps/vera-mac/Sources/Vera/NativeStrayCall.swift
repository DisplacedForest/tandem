import Foundation

enum NativeStrayCall {
    private static let tag = "<tool_call>"
    private static let end = "</tool_call>"
    private static let settings: Set<String> = ["id", "title", "type", "language", "lang"]

    private static func pattern(_ text: String) -> NSRegularExpression? { try? NSRegularExpression(pattern: text) }

    private static let marks = pattern("<tool_call>|</tool_call>|(?m)^[ \\t]*<function=[\\w.:-]+")
    private static let documents = pattern("(?m)^:::vera-artifact[^\\n]*\\n[\\s\\S]*?\\n:::\\s*$")
    private static let opening = pattern("(?m)(?:^|(?<=>))[ \\t]*(?::::|`{3,}[ \\t]*|~{3,}[ \\t]*)vera-artifact\\b")
    private static let artifact = pattern("\\A<function=vera-artifact((?:[^>\"\\n]|\"[^\"\\n]*\")*)>?")
    private static let parameter = pattern("<parameter=([\\w.:-]+)[^>\\n]*>([\\s\\S]*?)</parameter>")
    private static let looseParameter = pattern("<parameter=([\\w.:-]+)[^>\\n]*>([\\s\\S]*?)(?:</parameter>|(?=<parameter=)|(?=</function>)|(?=</tool_call>)|\\z)")
    private static let markup = pattern("</?(?:tool_call|function|parameter|invoke)[^>\\n]*>")
    private static let closers = pattern("(?:\\s*</(?:parameter|function|invoke|tool_call)>)+\\s*\\z")
    private static let partialClosers = pattern("(?:\\s*</(?:parameter|function|invoke|tool_call)>)*\\s*</?\\w*\\z")
    private static let attribute = pattern("(?m)^[ \\t]*(\\w+)=\"([^\"\\n]*)\"[ \\t]*$")
    private static let json = pattern("\\A\\{\\s*\"")

    static func removed(_ text: String, arriving: Bool = false) -> String {
        guard text.contains("<") else { return text }
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        let found = marks?.matches(in: text, range: whole).map(\.range) ?? []
        let held = arriving ? heldBack(text) : ns.length
        guard !found.isEmpty || held < ns.length else { return text }
        let quoted = NativeTaskDelivery.protectedRanges(ns) + (documents?.matches(in: text, range: whole).map(\.range) ?? [])
        let starts = found.filter { mark in !quoted.contains { NSLocationInRange(mark.location, $0) } && !isIndented(mark.location, in: ns) }
        var output = ""
        var cursor = 0
        for mark in starts where mark.location >= cursor {
            output += ns.substring(with: NSRange(location: cursor, length: mark.location - cursor))
            cursor = mark.location + mark.length
            let name = ns.substring(with: mark)
            if name == end { continue }
            let next = starts.first { $0.location >= cursor && ns.substring(with: $0) == tag }?.location ?? ns.length
            let from = name == tag ? cursor : mark.location
            let body = ns.substring(with: NSRange(location: from, length: max(next - from, 0)))
            let (left, used) = read(body, last: next == ns.length, arriving: arriving)
            output += left
            cursor = from + used
        }
        let limit = held < ns.length && !quoted.contains(where: { NSLocationInRange(held, $0) }) ? held : ns.length
        if limit > cursor { output += ns.substring(with: NSRange(location: cursor, length: limit - cursor)) }
        return output.allSatisfy(\.isWhitespace) && !starts.isEmpty ? "" : output
    }

    private static func heldBack(_ text: String) -> Int {
        guard let start = text.lastIndex(of: "<") else { return (text as NSString).length }
        let piece = text[start...]
        let partial = [tag, end, "<function="].contains { $0.hasPrefix(piece) && $0 != piece } || (piece.hasPrefix("<function=") && !piece.contains(">") && !piece.contains("\n"))
        return partial ? NSRange(text.startIndex..<start, in: text).length : (text as NSString).length
    }

    private static func isIndented(_ location: Int, in text: NSString) -> Bool {
        let line = text.substring(with: text.lineRange(for: NSRange(location: location, length: 0)))
        return line.hasPrefix("    ") || line.hasPrefix("\t")
    }

    private static func read(_ body: String, last: Bool, arriving: Bool) -> (String, Int) {
        let ns = body as NSString
        let lead = ns.length - (String(body.drop(while: \.isWhitespace)) as NSString).length
        let text = ns.substring(from: lead)
        if arriving, last, ["<function", ":::vera-artifact", "{"].contains(where: { $0.hasPrefix(text) }) { return ("", ns.length) }
        if json?.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil {
            guard let close = balanced(text) else { return ("", arriving && last ? ns.length : 0) }
            let call = String(text[..<close])
            return writing(call).map { ($0, lead + (call as NSString).length) } ?? ("", 0)
        }
        guard text.hasPrefix("<function") else {
            let first = opening?.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
            return first?.range.location == 0 ? ("\n\n", lead) : ("", 0)
        }
        let (length, ended) = extent(text)
        let call = (text as NSString).substring(to: length)
        let used = lead + length
        let inside = opening?.firstMatch(in: call, range: NSRange(location: 0, length: length))
        if let inside, !(artifact?.firstMatch(in: call, range: NSRange(location: 0, length: length)).map { $0.range.length > inside.range.location } ?? false) {
            let before = free((call as NSString).substring(to: inside.range.location))
            let found = (call as NSString).substring(from: inside.range.location)
            let document = trimmed(arriving && !ended ? without(partialClosers, in: found) : found).drop { $0 == " " || $0 == "\t" }
            return (before + "\n\n" + document + "\n", used)
        }
        if arriving, last, !ended { return ("", ns.length) }
        if let match = artifact?.firstMatch(in: call, range: NSRange(location: 0, length: length)) {
            let header = (call as NSString).substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let rest = (call as NSString).substring(from: match.range.length)
            if !header.isEmpty {
                let lines = trimmed(rest).components(separatedBy: "\n")
                let close = lines.firstIndex { $0.trimmingCharacters(in: .whitespaces) == ":::" } ?? lines.count
                return (written(header, lines[..<close].joined(separator: "\n")) + lines.dropFirst(close + 1).map { "\n" + $0 }.joined(), used)
            }
            let outside = without(looseParameter, in: rest)
            let left = without(attribute, in: without(markup, in: outside)).trimmingCharacters(in: .whitespacesAndNewlines)
            let given = fields(left)
            return (document(pairs(looseParameter, in: rest) + pairs(attribute, in: outside) + (given ?? []), given == nil ? left : ""), used)
        }
        return (free(call), used)
    }

    private static func extent(_ text: String) -> (Int, Bool) {
        let ns = text as NSString
        let close = ns.range(of: "</function>")
        guard close.location != NSNotFound else {
            let outer = ns.range(of: end)
            return outer.location == NSNotFound ? (ns.length, false) : (outer.location + outer.length, true)
        }
        let past = close.location + close.length
        let after = ns.substring(from: past)
        let blank = (String(after.prefix(while: \.isWhitespace)) as NSString).length
        return (after.drop(while: \.isWhitespace).hasPrefix(end) ? past + blank + (end as NSString).length : past, true)
    }

    private static func written(_ heading: String, _ body: String) -> String {
        let lines = body.trimmingCharacters(in: .newlines).components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) == ":::" ? " " + $0 : $0 }
        guard lines.contains(where: { !$0.allSatisfy(\.isWhitespace) }) else { return "" }
        return "\n\n:::vera-artifact " + heading + "\n" + lines.joined(separator: "\n") + "\n:::\n"
    }

    private static func writing(_ call: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(call.utf8)) as? [String: Any], let name = object["name"] as? String else { return nil }
        guard name == "vera-artifact" else { return "" }
        return document(fields(call) ?? [], "")
    }

    private static func fields(_ text: String) -> [(String, String)]? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return nil }
        var found: [(String, String)] = []
        for (key, value) in object.sorted(by: { $0.key < $1.key }) where key != "name" {
            if let nested = value as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: nested) {
                found += fields(String(decoding: data, as: UTF8.self)) ?? []
            } else if let words = value as? String {
                found += (key == "arguments" ? fields(words) : nil) ?? [(key, words)]
            }
        }
        return found
    }

    private static func document(_ values: [(String, String)], _ text: String) -> String {
        var heading: [String] = []
        var body: [String] = []
        for (key, value) in values {
            guard settings.contains(key) else { body.append(value); continue }
            let lines = value.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
            heading.append(key + "=\"" + lines[0].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\"", with: "'") + "\"")
            body.append(lines.dropFirst().joined(separator: "\n"))
        }
        return written(heading.joined(separator: " "), (body + [text]).filter { !$0.allSatisfy(\.isWhitespace) }.map { $0.trimmingCharacters(in: .newlines) }.joined(separator: "\n\n"))
    }

    private static func pairs(_ expression: NSRegularExpression?, in text: String) -> [(String, String)] {
        let ns = text as NSString
        return expression?.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            (ns.substring(with: $0.range(at: 1)), ns.substring(with: $0.range(at: 2)).trimmingCharacters(in: .newlines))
        } ?? []
    }

    private static func free(_ text: String) -> String {
        let left = [parameter, markup, attribute].reduce(text) { without($1, in: $0) }.trimmingCharacters(in: .whitespacesAndNewlines)
        return left.isEmpty || (try? JSONSerialization.jsonObject(with: Data(left.utf8))) is [String: Any] ? "" : "\n\n" + left
    }

    private static func trimmed(_ text: String) -> String { without(closers, in: text) }

    private static func without(_ expression: NSRegularExpression?, in text: String) -> String {
        expression?.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "") ?? text
    }

    private static func balanced(_ text: String) -> String.Index? {
        var depth = 0
        var quoted = false
        var escaped = false
        for index in text.indices {
            let character = text[index]
            if escaped { escaped = false; continue }
            if quoted {
                if character == "\\" { escaped = true } else if character == "\"" { quoted = false }
                continue
            }
            switch character {
            case "\"": quoted = true
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return text.index(after: index) }
            default: break
            }
        }
        return nil
    }
}
