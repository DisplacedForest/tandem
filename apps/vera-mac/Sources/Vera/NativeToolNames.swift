import Foundation

enum NativeToolNames {
    static let maximumLength = 64
    static let serviceLength = 24
    static let separator = "__"
    static let suffixLength = 6
    static let shortestKey = 3
    static let shortestPrefix = 6

    static func plain(_ text: String, fallback: String) -> String {
        var out = ""
        var gap = false
        for scalar in text.unicodeScalars {
            let kept = scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar))
            if kept {
                if gap, !out.isEmpty { out.append("_") }
                out.unicodeScalars.append(scalar)
                gap = false
            } else {
                gap = true
            }
        }
        return out.isEmpty ? fallback : out
    }

    static func offered(service: String, tool: String) -> String {
        let lead = String(plain(service, fallback: "service").lowercased().prefix(serviceLength))
        let room = maximumLength - lead.count - separator.count
        return lead + separator + String(plain(tool, fallback: "tool").prefix(room))
    }

    static func unique(_ tools: [(id: String, name: String)]) -> [String: String] {
        var counts: [String: Int] = [:]
        for tool in tools { counts[key(tool.name), default: 0] += 1 }
        var names: [String: String] = [:]
        for tool in tools {
            guard counts[key(tool.name)] ?? 0 > 1 else {
                names[tool.id] = tool.name
                continue
            }
            let mark = "_" + String(plain(tool.id, fallback: "x").suffix(suffixLength))
            names[tool.id] = String(tool.name.prefix(maximumLength - mark.count)) + mark
        }
        return names
    }

    static func key(_ name: String) -> String {
        String(String.UnicodeScalarView(name.lowercased().unicodeScalars.filter { $0.isASCII && CharacterSet.alphanumerics.contains($0) }))
    }

    static func toolPart(_ name: String) -> String? {
        guard let cut = name.range(of: separator, options: .backwards) else { return nil }
        return String(name[cut.upperBound...])
    }

    static func resolved(_ name: String, among offered: [String]) -> String {
        guard !offered.contains(name) else { return name }
        let wanted = key(name)
        guard wanted.count >= shortestKey else { return name }
        let same = offered.filter { key($0) == wanted }
        if same.count == 1 { return same[0] }
        guard same.isEmpty else { return name }
        if wanted.count >= shortestPrefix {
            let starts = offered.filter { $0.contains(separator) && key($0).hasPrefix(wanted) }
            if starts.count == 1 { return starts[0] }
            guard starts.isEmpty else { return name }
        }
        let bare = offered.filter { toolPart($0).map(key) == wanted }
        return bare.count == 1 ? bare[0] : name
    }

    static func resolved(_ snapshot: NativeChatStreamSnapshot, among offered: [String]) -> NativeChatStreamSnapshot {
        guard snapshot.toolCalls.contains(where: { !offered.contains($0.name) }) else { return snapshot }
        let calls = snapshot.toolCalls.map { call in
            NativeChatToolCall(id: call.id, name: resolved(call.name, among: offered), arguments: call.arguments)
        }
        return NativeChatStreamSnapshot(content: snapshot.content, toolCalls: calls, finishReason: snapshot.finishReason)
    }

    static func reads(_ definition: NativeToolDefinition?) -> Bool? {
        guard let definition, definition.serviceName != nil, definition.effect == .read else { return nil }
        return true
    }
}
