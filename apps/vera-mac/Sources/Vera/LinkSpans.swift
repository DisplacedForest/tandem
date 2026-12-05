import Foundation

enum LinkSpans {
    private static let backslash = UInt16(UInt8(ascii: "\\"))
    private static let tick = UInt16(UInt8(ascii: "`"))
    private static let openBracket = UInt16(UInt8(ascii: "["))
    private static let closeBracket = UInt16(UInt8(ascii: "]"))
    private static let leftParen = UInt16(UInt8(ascii: "("))
    private static let rightParen = UInt16(UInt8(ascii: ")"))

    static func inside(_ text: String) -> [Bool] { inside(Array(text.utf16)) }

    static func label(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    static func inside(_ chars: [UInt16], labels: Set<String> = []) -> [Bool] {
        let count = chars.count
        var marks = Array(repeating: 0, count: count + 1)
        func mark(_ from: Int, _ through: Int) {
            guard from <= through, from >= 0, through < count else { return }
            marks[from] += 1
            marks[through + 1] -= 1
        }
        let closers = codeClosers(chars)
        let parens = closingParens(chars)
        var nextClose = Array(repeating: -1, count: count + 1)
        if count > 0 {
            for index in stride(from: count - 1, through: 0, by: -1) { nextClose[index] = chars[index] == closeBracket ? index : nextClose[index + 1] }
        }
        var opens: [Int] = []
        var position = 0
        while position < count {
            let char = chars[position]
            if char == backslash { position += 2; continue }
            if char == tick {
                position = closers[position] ?? (position + runLength(chars, position))
                continue
            }
            if char == openBracket { opens.append(position) }
            if char == closeBracket, let start = opens.popLast() {
                if position + 1 < count, chars[position + 1] == leftParen, let close = parens[position + 1] {
                    mark(start, close)
                    opens.removeAll()
                    position = close + 1
                    continue
                }
                if position + 1 < count, chars[position + 1] == openBracket, position + 2 <= count, nextClose[position + 2] >= 0 {
                    let end = nextClose[position + 2]
                    mark(start, end)
                    opens.removeAll()
                    position = end + 1
                    continue
                }
                if !labels.isEmpty, labels.contains(label(String(decoding: chars[(start + 1)..<position], as: UTF16.self))) {
                    mark(start, position)
                    opens.removeAll()
                }
            }
            position += 1
        }
        var result = Array(repeating: false, count: count)
        var depth = 0
        for index in 0..<count {
            depth += marks[index]
            result[index] = depth > 0
        }
        return result
    }

    private static func runLength(_ chars: [UInt16], _ start: Int) -> Int {
        var length = 0
        while start + length < chars.count, chars[start + length] == tick { length += 1 }
        return length
    }

    private static func codeClosers(_ chars: [UInt16]) -> [Int: Int] {
        var runs: [(start: Int, length: Int)] = []
        var position = 0
        while position < chars.count {
            if chars[position] == backslash { position += 2; continue }
            if chars[position] == tick {
                let length = runLength(chars, position)
                runs.append((position, length))
                position += length
                continue
            }
            position += 1
        }
        var closers: [Int: Int] = [:]
        var waiting: [Int: Int] = [:]
        for run in runs {
            if let open = waiting[run.length] {
                closers[open] = run.start + run.length
                waiting.removeAll()
            } else {
                waiting[run.length] = run.start
            }
        }
        return closers
    }

    private static func closingParens(_ chars: [UInt16]) -> [Int: Int] {
        var closes: [Int: Int] = [:]
        var stack: [Int] = []
        var position = 0
        while position < chars.count {
            let char = chars[position]
            if char == backslash { position += 2; continue }
            if char == leftParen { stack.append(position) }
            if char == rightParen, let open = stack.popLast() { closes[open] = position }
            position += 1
        }
        return closes
    }
}
