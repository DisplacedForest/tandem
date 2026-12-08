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
        var ranges = NativeTaskDelivery.protectedRanges(ns) + shortcutLinks(text)
        let rows = tableRows(text)
        for pattern in patterns { ranges += withinCells(pattern.matches(in: text, range: whole).map(\.range), rows: rows, in: ns) }
        for match in documents?.matches(in: text, range: whole) ?? []
        where Artifact.make(attrs: ns.substring(with: match.range(at: 1)), body: "").type != .markdown {
            ranges.append(match.range)
        }
        return merged(ranges)
    }

    private static func merged(_ ranges: [NSRange]) -> [NSRange] {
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

    private static func withinCells(_ ranges: [NSRange], rows: [NSRange], in text: NSString) -> [NSRange] {
        guard !rows.isEmpty else { return ranges }
        var waiting = rows[...]
        return ranges.map { range in
            while let row = waiting.first, row.location + row.length <= range.location { waiting.removeFirst() }
            guard let row = waiting.first, row.location <= range.location else { return range }
            var end = range.location
            while end < range.location + range.length {
                let unit = text.character(at: end)
                if unit == 10 || (unit == 124 && (end == 0 || text.character(at: end - 1) != 92)) { break }
                end += 1
            }
            return NSRange(location: range.location, length: end - range.location)
        }
    }

    static func tableRows(_ text: String) -> [NSRange] {
        let ns = text as NSString
        var ranges: [NSRange] = []
        var previous: NSRange?
        var inside = false
        var location = 0
        while location < ns.length {
            let line = ns.lineRange(for: NSRange(location: location, length: 0))
            location = line.location + line.length
            let row = ns.range(of: "|", options: [], range: line).location != NSNotFound
            let content = ns.substring(with: line)
            if row, let previous, !inside, content.contains("-"), content.allSatisfy({ $0.isWhitespace || "|:-".contains($0) }) {
                inside = true
                ranges.append(previous)
            }
            inside = inside && row
            if inside || content.first(where: { $0 != " " && $0 != "\t" }) == "|" { ranges.append(line) }
            previous = row ? line : nil
        }
        return merged(ranges)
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

        mutating func add(_ piece: some StringProtocol) {
            text += piece
            let line = piece.lastIndex(where: \.isNewline).map { piece[piece.index(after: $0)...] }
            if line != nil { lastOnLine = nil }
            if let last = (line ?? piece[...]).last(where: { !$0.isWhitespace }) { lastOnLine = last }
        }

        var endsEscaped: Bool {
            guard let last = text.lastIndex(where: { !$0.isWhitespace }), last > text.startIndex else { return false }
            return text[text.index(before: last)] == "\\"
        }

        mutating func dropSpaces() {
            while text.last?.isWhitespace == true, text.last?.isNewline == false { text.removeLast() }
        }
    }

    static func corrected(_ text: String, rules: NativeOutputRules, final: Bool = true) -> String {
        guard !rules.isEmpty else { return text }
        let protected = protectedRanges(text).compactMap { Range($0, in: text) }
        let table = tableRows(text).compactMap { Range($0, in: text) }
        let end = final ? text.endIndex : settledEnd(text, protected: protected, rows: table)
        var output = Written()
        var ranges = protected[...]
        var rows = table[...]
        var index = text.startIndex
        while index < end {
            while let range = ranges.first, range.upperBound <= index { ranges.removeFirst() }
            if let range = ranges.first, range.lowerBound <= index {
                output.add(text[index..<range.upperBound])
                index = range.upperBound
                continue
            }
            while let row = rows.first, row.upperBound <= index { rows.removeFirst() }
            let inRow = rows.first.map { $0.lowerBound <= index } ?? false
            let character = text[index]
            let next = text.index(after: index)
            if inRow, character == "!" || isEmoji(character) {
                output.add(text[index..<next])
                index = next
                continue
            }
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
            case emDash: correctDash(in: &output, source: text[index..<past], following: following, inRow: inRow, rules: rules)
            case enDash: output.add(rules.allows("-") ? "-" : text[index..<past])
            default: correctMark(in: &output, source: text[index..<past], before: before, following: following,
                                 beyond: beyond < text.endIndex ? text[beyond] : nil, rules: rules)
            }
            index = past
        }
        let blank = output.text.allSatisfy(\.isWhitespace)
        return final && blank ? text : output.text
    }

    private static func correctDash(in output: inout Written, source: Substring, following: Character?, inRow: Bool, rules: NativeOutputRules) {
        let spaced = source.last == " "
        guard let previous = output.lastOnLine, !(inRow && previous == "|" && !output.endsEscaped) else {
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
        if inRow, following == "|" {
            output.add(" ")
            return
        }
        guard let following, !following.isNewline, !stops.contains(following) else { return }
        output.add(stops.contains(previous) && previous != ")" ? " " : ", ")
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

    private static func settledEnd(_ text: String, protected: [Range<String.Index>], rows table: [Range<String.Index>]) -> String.Index {
        var index = text.range(of: "\n\n", options: .backwards)?.upperBound ?? text.startIndex
        var ranges = protected.drop { $0.upperBound <= index }
        var rows = table.drop { $0.upperBound <= index }
        var single: String.Index?
        while index < text.endIndex {
            if let range = ranges.first, range.lowerBound <= index {
                index = range.upperBound
                ranges = ranges.drop { $0.upperBound <= index }
                continue
            }
            let character = text[index]
            let next = text.index(after: index)
            rows = rows.drop { $0.upperBound <= index }
            let inRow = rows.first.map { $0.lowerBound <= index } ?? false
            if character.isNewline || (inRow && character == "|") { single = nil }
            if character == "`" || character == "\u{201C}" {
                guard inRow else { return min(single ?? index, index) }
                single = single ?? index
            }
            if character == "\"" {
                let before = index > text.startIndex ? text[text.index(before: index)] : " "
                let opens = !before.isLetter && !before.isNumber && (next == text.endIndex || !text[next].isWhitespace)
                if opens {
                    guard inRow else { return min(single ?? index, index) }
                    single = single ?? index
                }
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
