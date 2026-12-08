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
        "(?m)^[ \\t]*\\|.*$",
        "(?m)^[ \\t]*\\{.*\\}[ \\t,]*$",
        "(?m)^[ \\t]*\\[[ \\t]*[\"\\{\\[].*\\][ \\t,]*$",
        "\u{201C}[^\u{201D}\\n]*\u{201D}",
        "\u{2018}[^\u{2019}\\n]*\u{2019}",
        "\"[^\"\\n]*\"",
        "(?<![\\p{L}\\p{N}])'[^'\\n]+'(?![\\p{L}\\p{N}])",
        "(?i)\\b(?:https?|ftp|file|mailto):[^\\s<>\\]\\)]+",
        "\\b[\\w.+-]+@[\\w-]+\\.[\\w.-]+\\b",
        "\\[\\d+(?:\\s*[,\u{2013}-]\\s*\\d+)*\\]",
        "\\$\\$[\\s\\S]*?\\$\\$",
        "\\\\\\([\\s\\S]*?\\\\\\)",
        "\\\\\\[[\\s\\S]*?\\\\\\]",
        "\\d+!(?=[ \\t]*[=+*/\u{00D7}\u{00F7}-])",
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    private static let documents = try? NSRegularExpression(pattern: "(?m)^:::vera-artifact([^\\n]*)\\n([\\s\\S]*?)(?:\\n:::\\s*$|\\z)")

    static func protectedRanges(_ text: String) -> [NSRange] {
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        var ranges = NativeTaskDelivery.protectedRanges(ns)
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

    static func isEmoji(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        if scalars.contains(where: { $0.properties.isEmojiPresentation }) { return true }
        guard scalars.first?.properties.isEmoji == true else { return false }
        return scalars.contains { $0.value == 0xFE0F || $0.value == 0x20E3 || $0.value == 0x200D }
    }

    static func corrected(_ text: String, rules: NativeOutputRules, final: Bool = true) -> String {
        guard !rules.isEmpty else { return text }
        let protected = protectedRanges(text).compactMap { Range($0, in: text) }
        let end = final ? text.endIndex : settledEnd(text, after: protected.last?.upperBound ?? text.startIndex)
        var output = ""
        var ranges = protected[...]
        var index = text.startIndex
        while index < end {
            while let range = ranges.first, range.upperBound <= index { ranges.removeFirst() }
            if let range = ranges.first, range.lowerBound <= index {
                output += text[index..<range.upperBound]
                index = range.upperBound
                continue
            }
            let character = text[index]
            let next = text.index(after: index)
            if !final, next == text.endIndex, rules.emoji, character.unicodeScalars.first?.properties.isEmoji == true { break }
            if rules.emoji, isEmoji(character) {
                index = next
                if output.last?.isWhitespace != false, index < end, text[index] == " " { index = text.index(after: index) }
                if output.last == " ", index == end || text[index].isNewline || stops.contains(text[index]) { output.removeLast() }
                continue
            }
            guard rules.characters.contains(character) else {
                output.append(character)
                index = next
                continue
            }
            var past = next
            while past < text.endIndex, text[past] == character || (character == emDash && text[past] == " ") { past = text.index(after: past) }
            if !final, past == text.endIndex { break }
            let before = index > text.startIndex ? text[text.index(before: index)] : nil
            let following = past < text.endIndex ? text[past] : nil
            if let before, openers.contains(before), following.map({ closers.contains($0) }) ?? true {
                output += text[index..<past]
                index = past
                continue
            }
            switch character {
            case emDash: correctDash(in: &output, source: text[index..<past], following: following, rules: rules)
            case enDash: output += rules.allows("-") ? "-" : String(text[index..<past])
            default: correctMark(in: &output, source: text[index..<past], before: before, following: following, rules: rules)
            }
            index = past
        }
        let blank = output.allSatisfy(\.isWhitespace)
        return final && blank ? text : output
    }

    private static func correctDash(in output: inout String, source: Substring, following: Character?, rules: NativeOutputRules) {
        let line = output.suffix(while: { !$0.isNewline })
        let previous = line.last { $0 != " " }
        let spaced = source.last == " "
        guard let previous else {
            output += rules.allows("-") ? (spaced ? "- " : "-") : String(source)
            return
        }
        if previous.isNumber, following?.isNumber == true, rules.allows("-") {
            output += spaced ? "- " : "-"
            return
        }
        guard rules.allows(",") else {
            output += source
            return
        }
        while output.last == " " { output.removeLast() }
        guard let following, !following.isNewline else { return }
        if stops.contains(following) { return }
        output += stops.contains(previous) && previous != ")" ? " " : ", "
    }

    private static func correctMark(in output: inout String, source: Substring, before: Character?, following: Character?, rules: NativeOutputRules) {
        let ends = following.map { $0.isWhitespace || closers.contains($0) || isEmoji($0) } ?? true
        guard rules.allows("."), ends, let before, !before.isWhitespace else {
            output += source
            return
        }
        if rules.emoji, isEmoji(before) { while output.last == " " { output.removeLast() } }
        if let last = output.last, ".?".contains(last) { return }
        if let following, ".?".contains(following) { return }
        output += "."
    }

    private static func settledEnd(_ text: String, after start: String.Index) -> String.Index {
        let tail = text[start...]
        let line = tail.lastIndex(where: \.isNewline).map { tail.index(after: $0) } ?? start
        var cuts: [String.Index] = []
        let paragraph = tail.range(of: "\n\n", options: .backwards)?.upperBound ?? start
        if let tick = tail[paragraph...].firstIndex(of: "`") { cuts.append(tick) }
        if let quote = tail[line...].firstIndex(of: "\"") { cuts.append(quote) }
        for mark in ["\u{201C}", "\u{2018}"] as [Character] {
            if let quote = tail[line...].firstIndex(of: mark) { cuts.append(quote) }
        }
        return cuts.min() ?? text.endIndex
    }
}

private extension String {
    func suffix(while matches: (Character) -> Bool) -> Substring {
        var start = endIndex
        while start > startIndex {
            let previous = index(before: start)
            guard matches(self[previous]) else { break }
            start = previous
        }
        return self[start...]
    }
}
