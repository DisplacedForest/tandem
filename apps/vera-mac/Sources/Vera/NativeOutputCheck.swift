import Foundation

struct NativeOutputRules: Equatable, Sendable {
    static let correctable: Set<Character> = ["\u{2014}", "\u{2013}", "!"]

    var characters: Set<Character> = []
    var emoji = false
    private var forbidden: Set<Character> = []

    init() {}

    init(_ preferences: [NativePreference]) {
        for check in preferences.filter({ $0.status == .active }).compactMap(\.check) {
            forbidden.formUnion((check.forbidChars ?? []).compactMap { $0.count == 1 ? $0.first : nil })
            if check.forbidEmoji == true { emoji = true }
        }
        characters = forbidden.intersection(Self.correctable)
    }

    var isEmpty: Bool { characters.isEmpty && !emoji }

    func allows(_ character: Character) -> Bool { !forbidden.contains(character) }

    var dashesOnly: NativeOutputRules {
        var rules = self
        rules.characters.remove("!")
        rules.emoji = false
        return rules
    }
}

enum NativeOutputCheck {
    private static let emDash: Character = "\u{2014}"
    private static let enDash: Character = "\u{2013}"
    private static let openers: Set<Character> = ["(", "[", "{", "<"]
    private static let closers: Set<Character> = [")", "]", "}", ">", "\"", "'", "\u{201D}", "\u{2019}", "*", "_", "~", "|",
                                                  ",", ".", ";", ":", "?", "!", "\u{2026}", emDash, enDash]
    private static let stops: Set<Character> = [",", ".", ";", ":", "?", "!", ")"]

    private static let patterns: [NSRegularExpression] = [
        "(?m)^:::[^\\n]*$",
        "(?m)^[ \\t]*>.*$",
        "(?m)^(?: {4}|\\t)(?![ \\t]*[-*+] |[ \\t]*\\d+[.)] ).*$",
        "(?m)^[ \\t]*\\|.*$",
        "(?m)^[ \\t]*\\{.*\\}[ \\t,]*$",
        "(?m)^[ \\t]*\\[[ \\t]*[\"\\{\\[].*\\][ \\t,]*$",
        "\u{201C}(?:[^\u{201C}\u{201D}\\n]|\\n(?![ \\t]*\\n))*\u{201D}",
        "\u{2018}(?:[^\u{2018}\u{2019}\\n]|\\n(?![ \\t]*\\n)|(?<=\\p{L})\u{2019}(?=\\p{L}))*\u{2019}(?!\\p{L})",
        "(?<![\\p{L}\\p{N}])\"(?=\\S)(?:[^\"\\n]|\\n(?![ \\t]*\\n))*\"",
        "(?<![\\p{L}\\p{N}])'(?=\\S)(?:[^'\\n]|\\n(?![ \\t]*\\n)|(?<=[\\p{L}\\p{N}])'(?=[\\p{L}\\p{N}]))+'(?![\\p{L}\\p{N}])",
        "(?i)\\b(?:https?|ftp|file|mailto):[^\\s<>\\]\\)]+",
        "\\b[\\w.+-]+@[\\w-]+\\.[\\w.-]+\\b",
        "\\[\\d+(?:\\s*[,\u{2013}-]\\s*\\d+)*\\]",
        "\\$\\$[\\s\\S]*?\\$\\$",
        "(?<![\\\\$\\p{L}\\p{N}])\\$(?=[^\\s$])[^$\\n]*(?<=[^\\s$])\\$(?![\\p{L}\\p{N}])",
        "!?\\[[^\\[\\]\\n]+\\]\\[[^\\[\\]\\n]*\\]",
        "(?m)^ {0,3}\\[[^\\[\\]\\n]+\\]:.*$",
        "\\\\\\([^\\\\]*(?:\\\\(?![()])[^\\\\]*)*\\\\\\)",
        "\\\\\\[[^\\\\]*(?:\\\\(?![\\[\\]])[^\\\\]*)*\\\\\\]",
        "(?:\\d|\\)|(?<![\\p{L}\\p{N}])\\p{L})!(?=[ \\t]*[=+*/\u{00D7}\u{00F7}-])",
        "(?:\\d|\\)|(?<![\\p{L}\\p{N}'\u{2019}])\\p{L})!(?=[ \\t]+\\p{Ll}|[.,;:])",
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    private static let documents = try? NSRegularExpression(pattern: "(?m)^:::vera-artifact([^\\n]*)\\n([\\s\\S]*?)(?:\\n:::\\s*$|\\z)")

    static func protectedRanges(_ text: String) -> [NSRange] {
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        var ranges = NativeTaskDelivery.protectedRanges(ns) + tables(ns) + shortcutLinks(text)
        for pattern in patterns { ranges += pattern.matches(in: text, range: whole).map(\.range) }
        for match in documents?.matches(in: text, range: whole) ?? []
        where Artifact.make(attrs: ns.substring(with: match.range(at: 1)), body: "").type != .markdown {
            ranges.append(match.range)
        }
        var merged: [NSRange] = []
        for range in ranges.filter({ $0.length > 0 }).sorted(by: { $0.location < $1.location }) {
            if let last = merged.last, range.location <= last.location + last.length {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    private static let definition = try? NSRegularExpression(pattern: "(?m)^ {0,3}\\[([^\\[\\]\\n]+)\\]:")
    private static let bracketed = try? NSRegularExpression(pattern: "\\[([^\\[\\]\\n]+)\\]")

    private static func shortcutLinks(_ text: String) -> [NSRange] {
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        let names = Set((definition?.matches(in: text, range: whole) ?? []).map { ns.substring(with: $0.range(at: 1)).lowercased() })
        guard !names.isEmpty else { return [] }
        return (bracketed?.matches(in: text, range: whole) ?? []).filter { names.contains(ns.substring(with: $0.range(at: 1)).lowercased()) }.map(\.range)
    }

    private static func tables(_ text: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        var previous: NSRange?
        var inside = false
        var location = 0
        while location < text.length {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            location = line.location + line.length
            let row = text.range(of: "|", options: [], range: line).location != NSNotFound
            if inside, row {
                ranges.append(line)
            } else {
                inside = false
                if row, let previous, text.substring(with: line).allSatisfy({ $0.isWhitespace || "|:-".contains($0) }), text.range(of: "-", options: [], range: line).location != NSNotFound {
                    ranges += [previous, line]
                    inside = true
                }
            }
            previous = row ? line : nil
        }
        return ranges
    }

    static func isEmoji(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        if scalars.contains(where: { $0.properties.isEmojiPresentation }) { return true }
        guard scalars.first?.properties.isEmoji == true else { return false }
        return scalars.contains { $0.value == 0xFE0F || $0.value == 0x20E3 || $0.value == 0x200D }
    }

    private struct Written {
        var text = ""
        var lastOnLine: Character?
        private let heading: Bool?
        private var opening = ""
        private var colon = false

        init(heading: Bool?) { self.heading = heading }

        var wantsColon: Bool { !colon && (heading ?? (opening.range(of: "^ {0,3}#{1,6}[ \\t]", options: .regularExpression) != nil)) }

        mutating func add(_ piece: some StringProtocol) {
            text += piece
            let line = piece.lastIndex(where: \.isNewline).map { piece[piece.index(after: $0)...] }
            if line != nil {
                lastOnLine = nil
                opening = ""
                colon = false
            }
            if opening.count < 10 { opening += String((line ?? piece[...]).prefix(10)) }
            if (line ?? piece[...]).contains(":") { colon = true }
            if let last = (line ?? piece[...]).last(where: { !$0.isWhitespace }) { lastOnLine = last }
        }

        mutating func dropSpaces() {
            while text.last?.isWhitespace == true, text.last?.isNewline == false { text.removeLast() }
        }
    }

    static func corrected(_ text: String, rules: NativeOutputRules, final: Bool = true, heading: Bool? = nil) -> String {
        guard !rules.isEmpty else { return text }
        let protected = protectedRanges(text).compactMap { Range($0, in: text) }
        let end = final ? text.endIndex : settledEnd(text, protected: protected)
        var output = Written(heading: heading)
        var ranges = protected[...]
        let cellRules = rules.dashesOnly
        var rows = (cellRules.isEmpty ? [] : correctableRows(text)).compactMap { Range($0, in: text) }[...]
        var index = text.startIndex
        while index < end {
            while let range = ranges.first, range.upperBound <= index { ranges.removeFirst() }
            if let range = ranges.first, range.lowerBound <= index {
                while let row = rows.first, row.lowerBound < range.upperBound {
                    rows.removeFirst()
                    guard row.lowerBound >= index, row.upperBound <= range.upperBound else { continue }
                    output.add(text[index..<row.lowerBound])
                    output.add(correctedRow(text[row], rules: cellRules, final: final || row.upperBound < text.endIndex))
                    index = row.upperBound
                }
                output.add(text[index..<range.upperBound])
                index = range.upperBound
                continue
            }
            let character = text[index]
            let next = text.index(after: index)
            if !final, next == text.endIndex, rules.emoji, character.unicodeScalars.first?.properties.isEmoji == true { break }
            if rules.emoji, isEmoji(character) {
                index = next
                if output.text.last?.isWhitespace != false, index < end, text[index] == " " { index = text.index(after: index) }
                if output.text.last == " ", index == end || text[index].isNewline || stops.contains(text[index]) { output.text.removeLast() }
                continue
            }
            guard rules.characters.contains(character) else {
                output.add(text[index..<next])
                index = next
                continue
            }
            var past = next
            while past < text.endIndex, text[past] == character || (character == emDash && text[past] == " ") { past = text.index(after: past) }
            var beyond = past
            while beyond < text.endIndex, text[beyond].isWhitespace, !text[beyond].isNewline { beyond = text.index(after: beyond) }
            if !final, beyond == text.endIndex { break }
            let before = index > text.startIndex ? text[text.index(before: index)] : nil
            let following = past < text.endIndex ? text[past] : nil
            if let before, openers.contains(before), following.map({ closers.contains($0) }) ?? true {
                output.add(text[index..<past])
                index = past
                continue
            }
            switch character {
            case emDash: correctDash(in: &output, source: text[index..<past], following: following,
                                     colonAhead: text[past...].prefix { !$0.isNewline }.contains(":"), rules: rules)
            case enDash: output.add(rules.allows("-") ? "-" : text[index..<past])
            default: correctMark(in: &output, source: text[index..<past], before: before, following: following,
                                 beyond: beyond < text.endIndex ? text[beyond] : nil, rules: rules)
            }
            index = past
        }
        let blank = output.text.allSatisfy(\.isWhitespace)
        return final && blank ? text : output.text
    }

    private static func correctableRows(_ text: String) -> [NSRange] {
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        var blocks = NativeTaskDelivery.protectedRanges(ns).filter { ns.range(of: "\n", options: [], range: $0).location != NSNotFound }
        for match in documents?.matches(in: text, range: whole) ?? []
        where Artifact.make(attrs: ns.substring(with: match.range(at: 1)), body: "").type != .markdown {
            blocks.append(match.range)
        }
        let leading = outerRow?.matches(in: text, range: whole).map(\.range) ?? []
        var rows: [NSRange] = []
        for row in (tables(ns) + leading).sorted(by: { ($0.location, $1.length) < ($1.location, $0.length) }) where rows.last?.location != row.location {
            let content = ns.substring(with: row)
            let indented = content.hasPrefix("    ") || content.hasPrefix("\t")
            if !indented, content.contains(emDash) || content.contains(enDash), !blocks.contains(where: { NSIntersectionRange($0, row).length > 0 }) { rows.append(row) }
        }
        return rows
    }

    private static let outerRow = try? NSRegularExpression(pattern: "(?m)^[ \\t]*\\|.*$")

    private static func correctedRow(_ row: Substring, rules: NativeOutputRules, final: Bool) -> String {
        var cells: [Substring] = []
        var start = row.startIndex
        var escaped = false
        for index in row.indices {
            if row[index] == "|", !escaped {
                cells.append(row[start..<index])
                start = row.index(after: index)
            }
            escaped = row[index] == "\\" && !escaped
        }
        cells.append(row[start...])
        let opensTheLine = cells.count > 1 && !cells[0].allSatisfy(\.isWhitespace)
        return cells.enumerated().map { position, cell in
            guard cell.contains(where: { rules.characters.contains($0) }) else { return String(cell) }
            let settled = final || position < cells.count - 1
            let lead = cell.prefix(while: \.isWhitespace)
            let body = cell.dropFirst(lead.count)
            let trail = settled ? String(body.reversed().prefix(while: \.isWhitespace).reversed()) : ""
            let words = String(body.dropLast(trail.count))
            var fixed = corrected(words, rules: rules, final: settled, heading: position == 0 && opensTheLine ? nil : false)
            if position == 0, opensTheLine, let first = words.first, rules.characters.contains(first), fixed.hasPrefix("-") { fixed = "\\" + fixed }
            return lead + fixed + trail
        }.joined(separator: "|")
    }

    private static func correctDash(in output: inout Written, source: Substring, following: Character?, colonAhead: @autoclosure () -> Bool, rules: NativeOutputRules) {
        let spaced = source.last == " "
        guard let previous = output.lastOnLine else {
            output.add(rules.allows("-") ? (spaced ? "- " : "-") : source)
            return
        }
        if previous.isNumber, following?.isNumber == true, rules.allows("-") {
            output.add(spaced ? "- " : "-")
            return
        }
        guard rules.allows(",") else {
            output.add(source)
            return
        }
        output.dropSpaces()
        guard let following, !following.isNewline, !stops.contains(following) else { return }
        let joins = output.wantsColon && !colonAhead() && rules.allows(":") ? ": " : ", "
        output.add(stops.contains(previous) && previous != ")" ? " " : joins)
    }

    private static func correctMark(in output: inout Written, source: Substring, before: Character?, following: Character?, beyond: Character?,
                                    rules: NativeOutputRules) {
        let unspaced = following.map(isUnspacedScript) ?? false
        let ends = following.map { $0.isWhitespace || closers.contains($0) || isEmoji($0) } ?? true
        let spacedOff = before?.isWhitespace == true
        let narrow = before == "\u{A0}" || before == "\u{202F}"
        let closesSentence = beyond.map { $0.isNewline || $0.isUppercase || closers.contains($0) } ?? true
        guard rules.allows("."), ends || unspaced, let previous = output.lastOnLine, before?.isNewline == false,
              !spacedOff || narrow || closesSentence else {
            output.add(source)
            return
        }
        if spacedOff || (rules.emoji && before.map(isEmoji) == true) { output.dropSpaces() }
        if ".?\u{3002}".contains(previous) { return }
        if let following, ".?".contains(following) { return }
        output.add(isUnspacedScript(previous) ? "\u{3002}" : ".")
    }

    private static func isUnspacedScript(_ character: Character) -> Bool {
        character.unicodeScalars.first.map { $0.properties.isIdeographic || (0x3040...0x30FF).contains($0.value) } ?? false
    }

    private static func settledEnd(_ text: String, protected: [Range<String.Index>]) -> String.Index {
        var index = text.range(of: "\n\n", options: .backwards)?.upperBound ?? text.startIndex
        var ranges = protected.drop { $0.upperBound <= index }
        var single: String.Index?
        while index < text.endIndex {
            if let range = ranges.first, range.lowerBound <= index {
                index = range.upperBound
                ranges = ranges.drop { $0.upperBound <= index }
                continue
            }
            let character = text[index]
            let next = text.index(after: index)
            if character.isNewline { single = nil }
            if character == "`" || character == "\u{201C}" { return min(single ?? index, index) }
            if character == "\"" {
                let before = index > text.startIndex ? text[text.index(before: index)] : " "
                let opens = !before.isLetter && !before.isNumber && (next == text.endIndex || !text[next].isWhitespace)
                if opens { return min(single ?? index, index) }
            }
            if character == "\u{2018}", single == nil { single = index }
            index = next
        }
        return single ?? text.endIndex
    }
}

extension ChatStore {
    func settleWritten(_ message: inout Message, turn: NativeConversationTurn) {
        guard let execution = turnExecutions[turn.id], execution.settlesTo == nil, let written = execution.written else { return }
        let rules = nativePreferenceStore?.outputRules() ?? NativeOutputRules()
        guard execution.corrects || !rules.isEmpty else { return }
        let (afterArtifacts, artifacts) = Artifact.parse(NativeOutputCheck.corrected(written, rules: rules))
        let (clean, ask) = VeraAsk.parse(afterArtifacts)
        message.text = clean
        message.artifacts = artifacts
        if message.ask == nil { message.ask = ask }
    }

    func followArtifact(_ message: Message) {
        guard let latest = message.artifacts.last, latest.id == activeArtifact?.id, latest.content != activeArtifact?.content else { return }
        activeArtifact = latest
    }
}
