import Foundation

enum NativeCallTranscript {
    struct Turn: Sendable {
        struct Call: Sendable {
            let name: String
            let arguments: String
        }

        let tools: [String]
        let calls: [Call]
        let results: [String]
    }

    static let unmistakableLength = 40

    private struct Line {
        let text: String
        let ended: Bool
        var blank: Bool { text.allSatisfy(\.isWhitespace) }
    }

    private enum Piece {
        case line(Int)
        case block(Int, Int, Bool)

        var start: Int {
            switch self {
            case .line(let index): return index
            case .block(let start, _, _): return start
            }
        }
    }

    private enum Token {
        case kept(Int)
        case gap
    }

    private static let labelShape = try? NSRegularExpression(
        pattern: "^[ \\t]*[*_]{0,3}[ \\t]*tool[ \\t]+(?:call|result)[ \\t]*[*_]{0,3}[ \\t]*:?[ \\t]*(.*?)[ \\t]*$",
        options: [.caseInsensitive])
    private static let heads = ["tool call", "tool result"]
    private static let marks: Set<Character> = ["*", "_"]

    static func removed(_ text: String, arriving: Bool = false, turn: Turn) -> String {
        guard !turn.calls.isEmpty else { return text }
        let lines = split(text)
        let pieces = parse(lines)
        let names = (turn.tools + turn.calls.map(\.name)).map(normalized).filter { !$0.isEmpty }
        let long = unmistakable(turn.results)
        let cut = arriving ? held(lines, pieces, names: names, long: long) : lines.count
        let targets = Set((turn.calls.map(\.arguments) + turn.results).compactMap(canonical))
        var gone = Array(repeating: false, count: lines.count)
        let visible = pieces.filter { $0.start < cut }
        var blocks = Set<Int>()
        for piece in visible {
            switch piece {
            case .line(let index):
                if long.contains(where: { lines[index].text.contains($0) }) { gone[index] = true }
            case .block(let start, let end, let closed):
                let inner = content(lines, start, end, closed)
                if canonical(inner).map(targets.contains) == true || long.contains(where: { inner.contains($0) }) {
                    for index in start..<min(end, cut) { gone[index] = true }
                    blocks.insert(start)
                }
            }
        }
        for (position, piece) in visible.enumerated() {
            guard case .line(let index) = piece, let named = label(lines[index].text, names: names) else { continue }
            if named { gone[index] = true; continue }
            let next = visible[(position + 1)...].first { piece in
                if case .line(let other) = piece { return !lines[other].blank }
                return true
            }
            if let next, case .block(let start, _, _) = next, blocks.contains(start) { gone[index] = true }
        }
        return render(lines, gone: gone, cut: cut)
    }

    private static func split(_ text: String) -> [Line] {
        let parts = text.components(separatedBy: "\n")
        return parts.enumerated().compactMap { index, part in
            let last = index == parts.count - 1
            if last && part.isEmpty { return nil }
            return Line(text: part, ended: !last)
        }
    }

    private static func fence(_ text: String) -> (Character, Int)? {
        let lead = text.prefix(while: { $0 == " " })
        guard lead.count <= 3 else { return nil }
        let rest = text.dropFirst(lead.count)
        guard let mark = rest.first, mark == "`" || mark == "~" else { return nil }
        let run = rest.prefix(while: { $0 == mark }).count
        guard run >= 3 else { return nil }
        if mark == "`" && rest.dropFirst(run).contains("`") { return nil }
        return (mark, run)
    }

    private static func closes(_ text: String, _ mark: Character, _ run: Int) -> Bool {
        let lead = text.prefix(while: { $0 == " " })
        guard lead.count <= 3 else { return false }
        let rest = text.dropFirst(lead.count)
        let count = rest.prefix(while: { $0 == mark }).count
        return count >= run && rest.dropFirst(count).allSatisfy(\.isWhitespace)
    }

    private static func parse(_ lines: [Line]) -> [Piece] {
        var pieces: [Piece] = []
        var index = 0
        while index < lines.count {
            guard let (mark, run) = fence(lines[index].text) else {
                pieces.append(.line(index))
                index += 1
                continue
            }
            var end = index + 1
            while end < lines.count && !closes(lines[end].text, mark, run) { end += 1 }
            let closed = end < lines.count
            let stop = closed ? end + 1 : end
            pieces.append(.block(index, stop, closed))
            index = stop
        }
        return pieces
    }

    private static func content(_ lines: [Line], _ start: Int, _ end: Int, _ closed: Bool) -> String {
        lines[(start + 1)..<(closed ? end - 1 : end)].map(\.text).joined(separator: "\n")
    }

    private static func canonical(_ text: String) -> Data? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let value = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8), options: [.fragmentsAllowed]) else { return nil }
        return try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
    }

    private static func unmistakable(_ results: [String]) -> [String] {
        var found: [String] = []
        for result in results {
            let whole = result.trimmingCharacters(in: .whitespacesAndNewlines)
            if whole.count >= unmistakableLength { found.append(whole) }
            guard let object = try? JSONSerialization.jsonObject(with: Data(whole.utf8)) as? [String: Any] else { continue }
            for case let value as String in object.values where value.count >= unmistakableLength {
                found.append(value)
                if let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]) {
                    let escaped = String(decoding: data, as: UTF8.self).dropFirst().dropLast()
                    if escaped != value { found.append(String(escaped)) }
                }
            }
        }
        return found
    }

    private static func normalized(_ name: String) -> String {
        name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "*_` \t\r"))
    }

    private static func label(_ text: String, names: [String]) -> Bool? {
        let ns = text as NSString
        guard let match = labelShape?.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let tail = normalized(ns.substring(with: match.range(at: 1)))
        if tail.isEmpty { return false }
        return names.contains(tail) ? true : nil
    }

    private static func couldBeLabel(_ text: String, names: [String]) -> Bool {
        let start = text.lowercased().drop { $0.isWhitespace || marks.contains($0) }
        let words = String(start)
        if heads.contains(where: { $0.hasPrefix(words) }) { return true }
        guard let head = heads.first(where: { words.hasPrefix($0) }) else { return false }
        let rest = normalized(String(words.dropFirst(head.count).drop { $0.isWhitespace || marks.contains($0) || $0 == ":" }))
        return rest.isEmpty || names.contains { $0.hasPrefix(rest) }
    }

    private static func couldBeFence(_ text: String) -> Bool {
        let lead = text.prefix(while: { $0 == " " })
        let rest = text.dropFirst(lead.count)
        guard lead.count <= 3, let mark = rest.first, mark == "`" || mark == "~" else { return false }
        let run = rest.prefix(while: { $0 == mark }).count
        if run == rest.count { return true }
        return run >= 3 && (mark == "~" || !rest.dropFirst(run).contains("`"))
    }

    private static func held(_ lines: [Line], _ pieces: [Piece], names: [String], long: [String]) -> Int {
        var cut = lines.count
        if let last = pieces.last {
            switch last {
            case .line(let index):
                let line = lines[index]
                if !line.ended && !line.text.isEmpty && (couldBeLabel(line.text, names: names) || couldBeFence(line.text)) { cut = index }
            case .block(let start, let end, let closed):
                let inner = String(content(lines, start, end, closed).drop(while: \.isWhitespace))
                let echo = long.contains { $0.hasPrefix(inner) || inner.contains($0) }
                if !closed && (inner.isEmpty || echo || ["{", "[", "\""].contains(where: inner.hasPrefix) || !lines[start].ended) { cut = start }
            }
        }
        for (position, piece) in pieces.enumerated().reversed() {
            guard case .line(let index) = piece, index < cut, lines[index].ended, let named = label(lines[index].text, names: names) else { continue }
            let next = pieces[(position + 1)...].first { piece in
                guard piece.start < cut else { return false }
                if case .line(let other) = piece { return !lines[other].blank }
                return true
            }
            switch next {
            case .none where !named: cut = index
            case .some(.block(_, _, let closed)) where !closed: cut = index
            default: break
            }
        }
        return cut
    }

    private static func render(_ lines: [Line], gone: [Bool], cut: Int) -> String {
        var tokens: [Token] = []
        for index in 0..<cut {
            guard gone[index] else { tokens.append(.kept(index)); continue }
            if case .gap = tokens.last { continue }
            var back = tokens.count
            while back > 0, case .kept(let other) = tokens[back - 1], lines[other].blank { back -= 1 }
            if back > 0, back < tokens.count, case .gap = tokens[back - 1] {
                tokens.removeSubrange(back...)
                continue
            }
            tokens.append(.gap)
        }
        guard tokens.contains(where: { if case .gap = $0 { return true }; return false }) else {
            return tokens.map { token -> String in
                guard case .kept(let index) = token else { return "" }
                return lines[index].text + (lines[index].ended ? "\n" : "")
            }.joined()
        }
        var drop = Set<Int>()
        var trimEnd = false
        func blank(_ position: Int) -> Bool {
            if case .kept(let index) = tokens[position] { return lines[index].blank }
            return false
        }
        func solid(_ position: Int) -> Bool {
            if case .kept(let index) = tokens[position] { return !lines[index].blank }
            return false
        }
        for (position, token) in tokens.enumerated() {
            guard case .gap = token else { continue }
            var before = position
            while before > 0 && blank(before - 1) { before -= 1 }
            var after = position + 1
            while after < tokens.count && blank(after) { after += 1 }
            let earlier = (0..<position).contains(where: solid)
            let later = ((position + 1)..<tokens.count).contains(where: solid)
            if !earlier || !later {
                drop.formUnion(before..<position)
                drop.formUnion((position + 1)..<after)
                if earlier && !later { trimEnd = true }
            } else if before < position {
                drop.formUnion((position + 1)..<after)
            }
        }
        var output = ""
        for (position, token) in tokens.enumerated() where !drop.contains(position) {
            guard case .kept(let index) = token else { continue }
            output += lines[index].text + (lines[index].ended ? "\n" : "")
        }
        if trimEnd {
            if output.hasSuffix("\n") { output.removeLast() }
        }
        return output.allSatisfy(\.isWhitespace) ? "" : output
    }
}

extension NativeCallTranscript.Turn {
    init(offered: [String], activities: [NativeToolActivity]) {
        self.init(tools: offered, calls: activities.map { Call(name: $0.name, arguments: $0.request) },
                  results: activities.compactMap(\.result))
    }
}
