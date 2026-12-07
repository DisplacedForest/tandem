import Foundation

struct NativeMCPStandingPermission: Equatable, Sendable {
    var all = false
    var tools: [String] = []

    init(all: Bool = false, tools: [String] = []) {
        self.all = all
        var seen = Set<Data>()
        self.tools = tools.filter { seen.insert(Data($0.utf8)).inserted }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.all == rhs.all && Set(lhs.tools.map { Data($0.utf8) }) == Set(rhs.tools.map { Data($0.utf8) })
    }

    var isEmpty: Bool { !all && tools.isEmpty }

    func allows(_ name: String) -> Bool {
        all || tools.contains { $0.utf8.elementsEqual(name.utf8) }
    }

    func covers(_ other: Self) -> Bool {
        if all { return true }
        return !other.all && other.tools.allSatisfy { name in tools.contains { $0.utf8.elementsEqual(name.utf8) } }
    }

    func setting(_ name: String?, allowed: Bool) -> Self {
        var next = self
        guard let name else {
            next.all = allowed
            return next
        }
        next.tools = next.tools.filter { !$0.utf8.elementsEqual(name.utf8) }
        if allowed { next.tools.append(name) }
        return next
    }

    static func carrying(from opened: Self, to edited: Self, onto current: Self) -> Self {
        var next = current
        if opened.all != edited.all { next.all = edited.all }
        let removed = opened.tools.filter { name in !edited.tools.contains { $0.utf8.elementsEqual(name.utf8) } }
        let added = edited.tools.filter { name in !opened.tools.contains { $0.utf8.elementsEqual(name.utf8) } }
        next.tools = next.tools.filter { name in !removed.contains { $0.utf8.elementsEqual(name.utf8) } }
        for name in added where !next.tools.contains(where: { $0.utf8.elementsEqual(name.utf8) }) { next.tools.append(name) }
        return next
    }

    static func reconciling(opened: Self, edited: Self, current: Self) -> (opened: Self, edited: Self) {
        (current, carrying(from: opened, to: edited, onto: current))
    }

    static func carrying(from opened: Set<String>, to edited: Set<String>, onto current: Set<String>) -> Set<String> {
        current.subtracting(opened.subtracting(edited)).union(edited.subtracting(opened))
    }

    static func binding(id: String, endpoint: URL) -> String {
        piHash(Data((id.lowercased() + "\n" + endpoint.absoluteString).utf8))
    }

    static func load(_ raw: Any?, id: String, endpoint: URL) throws -> Self {
        guard let raw else { return Self() }
        guard let row = raw as? [String: Any], Set(row.keys) == ["binding", "all", "tools"],
              let bound = row["binding"] as? String, let all = row["all"] as? Bool,
              let tools = row["tools"] as? [String],
              tools.allSatisfy({ !$0.isEmpty && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }) else {
            throw NativeToolError.failed("The saved service permissions could not be read.")
        }
        guard bound == binding(id: id, endpoint: endpoint) else { return Self() }
        return Self(all: all, tools: tools)
    }

    func applying(to existing: [String: Any]) -> [String: Any] {
        var row = existing
        guard !isEmpty, let id = row["id"] as? String, let address = row["url"] as? String,
              let endpoint = URL(string: address) else {
            row.removeValue(forKey: "permissions")
            return row
        }
        row["permissions"] = ["binding": Self.binding(id: id, endpoint: endpoint), "all": all, "tools": tools.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }]
        return row
    }
}

struct NativeServiceSetting: Equatable, Hashable, Sendable {
    let tag: String
    let toolID: String?
    let allowed: Bool
}
