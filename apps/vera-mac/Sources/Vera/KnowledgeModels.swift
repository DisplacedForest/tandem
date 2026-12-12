import Foundation

enum KnowledgeGrounding {
    static let groundedSourceURLs: Set<String> = ["knowledge", "local"]

    struct Assembly: Sendable {
        let block: String
        let sources: [PulseSource]
    }

    static func decodeSelection(_ raw: String?) -> [String] {
        guard let raw, let data = raw.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [String] else { return [] }
        return arr
    }

    static func encodeSelection(_ ids: [String]) -> String? {
        guard !ids.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: ids) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
