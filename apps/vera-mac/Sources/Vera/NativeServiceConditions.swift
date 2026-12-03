import Foundation

enum NativeServiceConditions {
    static let largestUnorderedList = 1000
    static let exactLimit: Double = 9_007_199_254_740_992

    struct Rule: Equatable, Sendable {
        let binding: String
        let pinned: [String: NativeJSONValue]
        let free: [String]
    }

    struct Call: Equatable, Sendable {
        let binding: String
        let arguments: [String: NativeJSONValue]
    }

    static func rule(binding: String, pinned: [String: NativeJSONValue], free: [String]) -> String? {
        guard valid(Rule(binding: binding, pinned: pinned, free: free)) else { return nil }
        let names = unique(free).sorted()
        let object: [String: Any] = ["binding": binding, "pinned": pinned.mapValues(\.any), "free": names]
        return encoded(object)
    }

    static func call(binding: String, arguments: [String: NativeJSONValue]) -> String? {
        guard !binding.isEmpty else { return nil }
        return encoded(["binding": binding, "arguments": arguments.mapValues(\.any)])
    }

    static func canonical(_ value: String) -> String? {
        rule(value) == nil ? nil : value
    }

    static func rule(_ value: String) -> Rule? {
        guard let parsed = parse(value),
              let encoded = rule(binding: parsed.binding, pinned: parsed.pinned, free: parsed.free),
              encoded.utf8.elementsEqual(value.utf8) else { return nil }
        return parsed
    }

    static func exact(_ number: Double) -> Bool {
        number.isFinite && abs(number) < exactLimit
    }

    static func exact(_ value: NativeJSONValue) -> Bool {
        switch value {
        case .number(let number): return exact(number)
        case .array(let items): return items.allSatisfy { exact($0) }
        case .object(let members): return members.values.allSatisfy { exact($0) }
        case .string, .bool, .null: return true
        }
    }

    private static func parse(_ value: String) -> Rule? {
        guard let object = object(value), Set(object.keys) == ["binding", "pinned", "free"],
              let binding = object["binding"] as? String, let pinnedRaw = object["pinned"] as? [String: Any],
              let free = object["free"] as? [String] else { return nil }
        var pinned: [String: NativeJSONValue] = [:]
        for (name, raw) in pinnedRaw {
            guard let decoded = try? NativeJSONValue.piDecode(raw) else { return nil }
            pinned[name] = decoded
        }
        let made = Rule(binding: binding, pinned: pinned, free: free)
        return valid(made) ? made : nil
    }

    static func parsedCall(_ value: String) -> Call? {
        guard let object = object(value), Set(object.keys) == ["binding", "arguments"],
              let binding = object["binding"] as? String, !binding.isEmpty,
              let raw = object["arguments"] as? [String: Any] else { return nil }
        var arguments: [String: NativeJSONValue] = [:]
        for (name, item) in raw {
            guard let decoded = try? NativeJSONValue.piDecode(item) else { return nil }
            arguments[name] = decoded
        }
        return Call(binding: binding, arguments: arguments)
    }

    static func admits(rule value: String, call text: String) -> Bool {
        guard let rule = rule(value), let call = parsedCall(text) else { return false }
        guard rule.binding.utf8.elementsEqual(call.binding.utf8) else { return false }
        for (name, given) in call.arguments {
            if let pinned = entry(rule.pinned, name) {
                guard same(pinned, given, anyOrder: true) else { return false }
                continue
            }
            guard rule.free.contains(where: { $0.utf8.elementsEqual(name.utf8) }) else { return false }
        }
        for name in rule.pinned.keys {
            guard entry(call.arguments, name) != nil else { return false }
        }
        return true
    }

    static func same(_ lhs: NativeJSONValue, _ rhs: NativeJSONValue, anyOrder: Bool = false) -> Bool {
        switch (lhs, rhs) {
        case (.string(let left), .string(let right)):
            return left.utf8.elementsEqual(right.utf8)
        case (.number(let left), .number(let right)):
            return exact(left) && exact(right) && left == right
        case (.bool(let left), .bool(let right)):
            return left == right
        case (.null, .null):
            return true
        case (.object(let left), .object(let right)):
            guard left.count == right.count else { return false }
            return left.allSatisfy { name, value in
                guard let other = entry(right, name) else { return false }
                return same(value, other)
            }
        case (.array(let left), .array(let right)):
            guard left.count == right.count else { return false }
            guard anyOrder else { return zip(left, right).allSatisfy { same($0, $1) } }
            return sameInAnyOrder(left, right)
        default:
            return false
        }
    }

    private static func sameInAnyOrder(_ left: [NativeJSONValue], _ right: [NativeJSONValue]) -> Bool {
        guard left.count <= largestUnorderedList else { return false }
        var unused = right
        for value in left {
            guard let index = unused.firstIndex(where: { same(value, $0) }) else { return false }
            unused.remove(at: index)
        }
        return unused.isEmpty
    }

    private static func entry(_ values: [String: NativeJSONValue], _ name: String) -> NativeJSONValue? {
        values.first { $0.key.utf8.elementsEqual(name.utf8) }?.value
    }

    private static func valid(_ rule: Rule) -> Bool {
        guard !rule.binding.isEmpty, !rule.pinned.isEmpty else { return false }
        guard rule.pinned.keys.allSatisfy({ !$0.isEmpty }), rule.free.allSatisfy({ !$0.isEmpty }) else { return false }
        guard rule.pinned.values.allSatisfy({ exact($0) }) else { return false }
        guard unique(rule.free).count == rule.free.count else { return false }
        return !rule.free.contains { name in rule.pinned.keys.contains { $0.utf8.elementsEqual(name.utf8) } }
    }

    private static func unique(_ names: [String]) -> [String] {
        var seen: Set<[UInt8]> = []
        return names.filter { seen.insert(Array($0.utf8)).inserted }
    }

    private static func object(_ value: String) -> [String: Any]? {
        guard let data = value.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func encoded(_ object: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
