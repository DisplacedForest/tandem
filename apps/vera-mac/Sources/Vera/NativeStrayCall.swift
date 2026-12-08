import Foundation

enum NativeStrayCall {
    private static let tag = "<tool_call>"
    private static let end = "</tool_call>"
    private static let function = "<function"
    private static let document = ":::vera-artifact"
    private static let documents = try? NSRegularExpression(pattern: "(?m)^:::vera-artifact[^\\n]*\\n[\\s\\S]*?(?:\\n:::\\s*$|\\z)")
    private static let written = try? NSRegularExpression(pattern: "\\A<function=vera-artifact[ \\t]+([^\\n]*?)>?[ \\t]*\\n([\\s\\S]*?)(?:(?:\\s*</parameter>)?\\s*</function>(?:\\s*</tool_call>)?|\\z)")

    static func removed(_ given: String, arriving: Bool = false) -> String {
        var text = given
        if arriving, let start = text.lastIndex(of: "<"), text[start...] != tag, tag.hasPrefix(text[start...]) || end.hasPrefix(text[start...]),
           !isProtected(start, in: text) {
            text = String(text[..<start])
        }
        while let range = first(tag, in: text) { text = String(text[..<range.lowerBound]) + rest(text[range.upperBound...], arriving: arriving) }
        while let range = first(end, in: text) { text.removeSubrange(range) }
        return text
    }

    private static func rest(_ after: Substring, arriving: Bool) -> String {
        let body = after.drop(while: \.isWhitespace)
        if body.hasPrefix(document) || body.hasPrefix(tag) { return "\n\n" + body }
        if body.hasPrefix("{") {
            let close = body.range(of: end)
            let call = body[..<(close?.lowerBound ?? body.endIndex)]
            if let object = try? JSONSerialization.jsonObject(with: Data(call.utf8)) as? [String: Any], object["name"] is String { return close.map { String(body[$0.upperBound...]) } ?? "" }
            if arriving, close == nil { return "" }
        }
        guard body.hasPrefix(function) else { return arriving && (function.hasPrefix(body) || document.hasPrefix(body)) ? "" : String(after) }
        let text = String(body)
        let ns = text as NSString
        if let match = written?.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
            let past = ns.substring(from: match.range.location + match.range.length)
            let closed = match.range.length > match.range(at: 2).location + match.range(at: 2).length
            return "\n\n" + document + " " + ns.substring(with: match.range(at: 1)) + "\n" + ns.substring(with: match.range(at: 2)) + (closed ? "\n:::\n" : "") + past
        }
        if let line = body.firstIndex(of: ">") {
            let inside = body[body.index(after: line)...].drop(while: \.isWhitespace)
            if inside.hasPrefix(document) { return "\n\n" + inside }
        }
        guard let close = body.range(of: end) ?? body.range(of: "</function>") else { return "" }
        return String(body[close.upperBound...])
    }

    private static func first(_ mark: String, in text: String) -> Range<String.Index>? {
        guard text.contains(mark) else { return nil }
        var from = text.startIndex
        while let found = text.range(of: mark, range: from..<text.endIndex) {
            if !isProtected(found.lowerBound, in: text) { return found }
            from = found.upperBound
        }
        return nil
    }

    private static func isProtected(_ index: String.Index, in text: String) -> Bool {
        let ns = text as NSString
        let location = NSRange(index..<index, in: text).location
        let ranges = NativeTaskDelivery.protectedRanges(ns) + (documents?.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range) ?? [])
        return ranges.contains { NSLocationInRange(location, $0) }
    }
}

extension NativeChatStreamSnapshot {
    var withoutStrayCalls: NativeChatStreamSnapshot {
        NativeChatStreamSnapshot(content: NativeStrayCall.removed(content), toolCalls: toolCalls, finishReason: finishReason)
    }
}
