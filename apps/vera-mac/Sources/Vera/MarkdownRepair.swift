import Foundation

enum MarkdownRepair {
    static func apply(_ text: String) -> String {
        var fence: String?
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.drop { $0 == " " }
            let indent = line.count - trimmed.count
            if let open = fence {
                if indent < 4, trimmed.hasPrefix(open), trimmed.drop(while: { $0 == open.first }).allSatisfy({ $0 == " " || $0 == "\t" }) { fence = nil }
                lines.append(line)
                continue
            }
            if indent < 4, let marker = fenceMarker(trimmed) {
                fence = marker
                lines.append(line)
                continue
            }
            if indent >= 4 || line.hasPrefix("\t") {
                lines.append(line)
                continue
            }
            lines.append(repairLine(line))
        }
        return lines.joined(separator: "\n")
    }

    private static func fenceMarker(_ text: Substring) -> String? {
        for mark in ["```", "~~~"] where text.hasPrefix(mark) {
            let run = text.prefix { $0 == mark.first }
            return String(run)
        }
        return nil
    }

    private static func repairLine(_ line: String) -> String {
        var out = ""
        var rest = Substring(line)
        while let tick = rest.firstIndex(of: "`") {
            out += repairProse(rest[..<tick])
            let run = rest[tick...].prefix { $0 == "`" }
            let after = rest[run.endIndex...]
            if let close = after.range(of: String(run)) {
                out += rest[tick..<close.upperBound]
                rest = after[close.upperBound...]
            } else {
                out += run
                rest = after
            }
        }
        out += repairProse(rest)
        return out
    }

    private static let protected = try! NSRegularExpression(
        pattern: #"\[((?:\\.|[^\]\\\n])*)\]\(((?:\\.|[^)\\\n])*)\)|<[A-Za-z][A-Za-z0-9+.-]*:[^>\s]*>|(?:https?://|www\.)[^\s<]*"#)

    private static func repairProse(_ text: Substring) -> String {
        let source = String(text)
        let ns = source as NSString
        var out = ""
        var last = 0
        for match in protected.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            out += escapeTildes(ns.substring(with: NSRange(location: last, length: match.range.location - last)))
            if match.range(at: 1).location != NSNotFound {
                let label = ns.substring(with: match.range(at: 1))
                let target = ns.substring(with: match.range(at: 2))
                out += "[" + escapePipes(escapeTildes(label)) + "](" + escapePipes(target) + ")"
            } else {
                out += ns.substring(with: match.range)
            }
            last = match.range.location + match.range.length
        }
        out += escapeTildes(ns.substring(from: last))
        return out
    }

    private static let lone = try! NSRegularExpression(pattern: #"(?<![~\\])~(?!~)"#)
    private static let pipe = try! NSRegularExpression(pattern: #"(?<!\\)\|"#)

    static func escapeTildes(_ text: String) -> String {
        lone.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: #"\\~"#)
    }

    static func escapePipes(_ text: String) -> String {
        pipe.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: #"\\|"#)
    }
}
