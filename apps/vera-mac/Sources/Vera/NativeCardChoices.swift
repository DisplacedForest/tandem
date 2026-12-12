import Foundation

enum NativeCardPlace: Equatable, Sendable {
    case chat(conversationID: String)
    case task(taskID: String, conversationID: String, scheduleID: String?)

    var conversationID: String {
        switch self {
        case .chat(let conversationID): return conversationID
        case .task(_, let conversationID, _): return conversationID
        }
    }

    var hereScope: NativeRuleScope {
        switch self {
        case .chat(let conversationID): return .conversation(conversationID)
        case .task(let taskID, _, _): return .task(taskID)
        }
    }

    var hereWords: String {
        switch self {
        case .chat: return "in this chat"
        case .task: return "for this"
        }
    }

    var neverWords: String {
        switch self {
        case .chat: return "in this chat"
        case .task: return "for this"
        }
    }

    var neverThing: String {
        switch self {
        case .chat: return "this"
        case .task: return "it"
        }
    }
}

enum NativeCardChoiceKind: String, CaseIterable, Sendable {
    case allowOnce = "approve"
    case allowHere = "allow_here"
    case allowSchedule = "allow_schedule"
    case allowAlways = "allow_always"
    case allowWhen = "allow_when"
    case never
    case decline

    var approves: Bool {
        switch self {
        case .allowOnce, .allowHere, .allowSchedule, .allowAlways, .allowWhen: return true
        case .never, .decline: return false
        }
    }

    var saves: Bool {
        switch self {
        case .allowHere, .allowSchedule, .allowAlways, .allowWhen, .never: return true
        case .allowOnce, .decline: return false
        }
    }
}

struct NativeCardChoice: Equatable, Hashable, Sendable {
    let kind: NativeCardChoiceKind
    let title: String
}

struct NativeCardSubject: Equatable, Hashable, Sendable {
    var action: NativeActionClass
    var toolID: String
    var toolTitle: String
    var targets: [NativeRuleTarget] = []
    var command: String?
    var governed = true
    var fixed = false
    var scheduleInstructed = false
    var phrase: String? = nil
    var alwaysAsks = false
    var service: NativeServiceTool? = nil
    var place: String? = nil
    var spokenAsk = false
}

enum NativeCardCoverage: Equatable, Sendable {
    case commandPrefix(NativeRuleTarget)
    case commandsOnly
    case folders([NativeRuleTarget])
    case sendTargets([NativeRuleTarget])
    case wholeTool
    case none
}

enum NativeCardChoices {
    static let commandNever = "never_commands"
    static let serviceAlways = "allow_service_tool"
    static let serviceWhen = NativeCardChoiceKind.allowWhen.rawValue
    static let whenTitle = "Always allow when\u{2026}"

    static func wire(_ choice: NativeCardChoice, subject: NativeCardSubject) -> String {
        if choice.kind == .never && subject.toolID == NativeCommandTools.toolID { return commandNever }
        return choice.kind == .allowAlways && subject.service != nil ? serviceAlways : choice.kind.rawValue
    }

    static func kind(wire: String) -> NativeCardChoiceKind? {
        switch wire {
        case commandNever: return .never
        case serviceAlways: return .allowAlways
        default: return NativeCardChoiceKind(rawValue: wire)
        }
    }

    static func confirmedWire(_ confirmed: ServiceAllowConfirmed) -> String { serviceAlways + ":" + confirmed.digest }

    static func whenWire(_ free: [String]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: free.sorted(), options: [.withoutEscapingSlashes])) ?? Data("[]".utf8)
        return serviceWhen + ":" + String(decoding: data, as: UTF8.self)
    }

    static func whenFree(_ wire: String) -> [String]? {
        let lead = serviceWhen + ":"
        guard wire.hasPrefix(lead) else { return nil }
        let data = Data(wire.utf8.dropFirst(lead.utf8.count))
        return (try? JSONSerialization.jsonObject(with: data)) as? [String]
    }

    static func split(_ wire: String) -> (choice: String, confirmed: ServiceAllowConfirmed?) {
        if whenFree(wire) != nil { return (serviceWhen, nil) }
        let lead = serviceAlways + ":"
        guard wire.hasPrefix(lead), wire.count > lead.count else { return (wire, nil) }
        return (serviceAlways, ServiceAllowConfirmed(digest: String(wire.dropFirst(lead.count))))
    }

    static func confirmation(_ kind: NativeCardChoiceKind, subject: NativeCardSubject) -> ServiceAllowConfirm? {
        kind == .allowAlways ? subject.service.map(ServiceAllowConfirm.tool) : nil
    }

    static func earlierWires(_ subject: NativeCardSubject) -> [String] {
        guard !subject.spokenAsk else { return [] }
        return subject.service != nil && subject.action == .serviceChanges && !subject.alwaysAsks ? [NativeCardChoiceKind.allowHere.rawValue] : []
    }

    static func alwaysTitle(_ service: NativeServiceTool) -> String { "Always allow \(service.quotedTool) everywhere" }
    static func everything(_ service: NativeServiceTool) -> String { "Everything it can do in \(service.service)" }

    static let declineMenu = true

    static func wireTitle(_ wire: String) -> String? {
        switch wire {
        case NativeCardChoiceKind.allowOnce.rawValue: return "Allow once"
        case NativeCardChoiceKind.allowHere.rawValue: return "Always allow for this"
        case NativeCardChoiceKind.allowSchedule.rawValue: return "Always allow for this schedule"
        case NativeCardChoiceKind.allowAlways.rawValue, serviceAlways: return "Always allow everywhere"
        case serviceWhen: return whenTitle
        case NativeCardChoiceKind.never.rawValue: return "Never allow it for this"
        case commandNever: return "Never run commands for this"
        case NativeCardChoiceKind.decline.rawValue: return "Decline"
        default: return nil
        }
    }

    static func scope(_ subject: NativeCardSubject) -> String? {
        switch coverage(subject) {
        case .none, .commandsOnly: return nil
        case .commandPrefix(let prefix): return "Commands that start with \(prefix.value)"
        case .folders(let folders):
            let names = list(folders.map { name($0.value) })
            return subject.action == .trash ? "Moving things in \(names) to the Trash" : "Edits in \(names)"
        case .sendTargets(let targets): return "Messages to " + list(targets.map(\.value))
        case .wholeTool: return subject.service.map(everything) ?? "\(subject.toolTitle), every time"
        }
    }

    static func sentence(actor: String, subject: NativeCardSubject?, title: String) -> String {
        let plain = subject?.phrase ?? (title.prefix(1).lowercased() + title.dropFirst())
        return actor + " wants to " + (subject.map { wants($0, phrase: plain) } ?? plain) + "."
    }

    static func wants(_ subject: NativeCardSubject, phrase: String) -> String {
        if let place = subject.place { return phrase + " in " + place }
        switch coverage(subject) {
        case .folders(let folders): return phrase + " in " + list(folders.map { name($0.value) })
        case .sendTargets(let targets): return phrase + " to " + list(targets.map(\.value))
        case .commandPrefix, .commandsOnly, .wholeTool, .none: return phrase
        }
    }

    static let neverHelp = "Commands you allowed everywhere still run."

    static func coverage(_ subject: NativeCardSubject) -> NativeCardCoverage {
        guard subject.governed else { return .none }
        if subject.toolID == NativeCommandTools.toolID {
            guard subject.action == .commands, let command = subject.command, NativeCommandPrefix.isSimple(command),
                  let prefix = NativeRuleTarget.make(.commandPrefix, command) else { return .commandsOnly }
            return .commandPrefix(prefix)
        }
        switch subject.action {
        case .fileEdits, .trash:
            var folders: [NativeRuleTarget] = []
            for target in subject.targets where target.kind == .folder {
                let parent = (target.value as NSString).deletingLastPathComponent
                guard parent.hasPrefix("/"), parent != "/", let folder = NativeRuleTarget.make(.folder, parent) else { continue }
                if !folders.contains(folder) { folders.append(folder) }
            }
            if folders.isEmpty { return subject.toolID == NativeFolderTools.toolID ? .none : .wholeTool }
            return .folders(folders)
        case .networkSends:
            let named = subject.targets.filter { $0.kind == .recipient || $0.kind == .service }
            return named.isEmpty ? .wholeTool : .sendTargets(named)
        default:
            return .wholeTool
        }
    }

    static func signature(_ subject: NativeCardSubject) -> String {
        var parts = [subject.action.rawValue, subject.toolID]
        switch coverage(subject) {
        case .none: parts.append("none")
        case .commandsOnly: parts.append("commands")
        case .wholeTool: parts.append(subject.alwaysAsks ? "tool-asks" : remembers(subject) ? "tool" : "tool-once")
        case .commandPrefix(let prefix): parts += ["prefix", prefix.kind.rawValue, prefix.value]
        case .folders(let folders): parts += ["folders"] + folders.flatMap { [$0.kind.rawValue, $0.value] }
        case .sendTargets(let targets): parts += ["recipients"] + targets.flatMap { [$0.kind.rawValue, $0.value] }
        }
        if subject.spokenAsk { parts.append("spoken-ask") }
        guard let data = try? JSONEncoder().encode(parts), let text = String(data: data, encoding: .utf8) else { return UUID().uuidString }
        return text
    }

    static func remembers(_ subject: NativeCardSubject) -> Bool {
        subject.action != .networkSends || subject.fixed
    }

    static func offered(_ subject: NativeCardSubject, place: NativeCardPlace) -> [NativeCardChoice] {
        if subject.spokenAsk { return NativeSpokenAskCard.choices() }
        let once = NativeCardChoice(kind: .allowOnce, title: "Allow once")
        let decline = NativeCardChoice(kind: .decline, title: "Decline")
        let covered = coverage(subject)
        var standing = !subject.alwaysAsks
        var never: NativeCardChoice? = NativeCardChoice(kind: .never, title: neverTitle(covered, action: subject.action, place: place))
        switch covered {
        case .none: return [decline, once]
        case .commandPrefix:
            never = NativeCardChoice(kind: .never, title: "Never run commands \(place.neverWords)")
        case .commandsOnly:
            standing = false
            never = NativeCardChoice(kind: .never, title: "Never run commands \(place.neverWords)")
        case .wholeTool:
            standing = standing && remembers(subject)
            if let service = subject.service {
                let never = NativeCardChoice(kind: .never, title: "Never allow \(service.quotedTool) \(place.neverWords)")
                let always = NativeCardChoice(kind: .allowAlways, title: alwaysTitle(service))
                let when = NativeCardChoice(kind: .allowWhen, title: whenTitle)
                let wide = standing && service.fits
                return [decline] + (service.fits ? [never] : []) + (wide && whenShown(subject) ? [when] : []) + (wide ? [always] : []) + [once]
            }
        case .folders, .sendTargets:
            break
        }
        var choices = [decline]
        if let never { choices.append(never) }
        if standing {
            choices.append(NativeCardChoice(kind: .allowAlways, title: "Always allow everywhere"))
            if case .task(_, _, let scheduleID) = place, scheduleID != nil, subject.scheduleInstructed {
                choices.append(NativeCardChoice(kind: .allowSchedule, title: "Always allow for this schedule"))
            }
            choices.append(NativeCardChoice(kind: .allowHere, title: "Always allow \(place.hereWords)"))
        }
        choices.append(once)
        return choices
    }

    static func neverTitle(_ covered: NativeCardCoverage, action: NativeActionClass, place: NativeCardPlace) -> String {
        switch covered {
        case .folders(let folders):
            let names = list(folders.map { name($0.value) })
            return (action == .trash ? "Never move things in \(names) to the Trash " : "Never edit in \(names) ") + place.neverWords
        case .sendTargets(let targets): return "Never send to " + list(targets.map(\.value)) + " " + place.neverWords
        case .wholeTool, .commandPrefix, .commandsOnly, .none: return "Never allow \(place.neverThing) \(place.neverWords)"
        }
    }

    static func name(_ path: String) -> String {
        let last = (path as NSString).lastPathComponent
        return last.isEmpty ? path : last
    }

    static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }

    static func covers(_ subject: NativeCardSubject) -> String? {
        switch coverage(subject) {
        case .none, .commandsOnly: return nil
        case .commandPrefix(let prefix): return "commands that start with \(prefix.value)"
        case .folders(let folders):
            let names = list(folders.map { name($0.value) })
            return subject.action == .trash ? "moving things in \(names) to the Trash" : "file edits in \(names)"
        case .sendTargets(let targets):
            return "sending to " + list(targets.map(\.value))
        case .wholeTool:
            return "this action every time"
        }
    }

    static func scope(_ kind: NativeCardChoiceKind, place: NativeCardPlace) -> NativeRuleScope? {
        switch kind {
        case .allowHere, .never: return place.hereScope
        case .allowAlways, .allowWhen: return .everywhere
        case .allowSchedule:
            guard case .task(_, _, let scheduleID?) = place else { return nil }
            return .schedule(scheduleID)
        case .allowOnce, .decline: return nil
        }
    }

    static func serviceTag(_ subject: NativeCardSubject) -> NativeRuleTarget? {
        guard subject.action == .serviceChanges else { return nil }
        return subject.targets.first { $0.kind == .service }
    }

    static func call(_ subject: NativeCardSubject) -> NativeServiceConditions.Call? {
        guard subject.service != nil, let tag = serviceTag(subject) else { return nil }
        return subject.targets.lazy.filter { $0.kind == .conditions }.compactMap { NativeServiceConditions.parsedCall($0.value) }
            .first { $0.binding.utf8.elementsEqual(tag.value.utf8) }
    }

    static func freeable(_ free: [String], of arguments: [String: NativeJSONValue]) -> Bool {
        var seen: Set<[UInt8]> = []
        guard free.allSatisfy({ seen.insert(Array($0.utf8)).inserted }) else { return false }
        guard free.allSatisfy({ name in arguments.keys.contains { $0.utf8.elementsEqual(name.utf8) } }) else { return false }
        return free.count < arguments.count
    }

    static func condition(binding: String, arguments: [String: NativeJSONValue], free: [String]) -> NativeRuleTarget? {
        guard freeable(free, of: arguments) else { return nil }
        let pinned = arguments.filter { key, _ in !free.contains { $0.utf8.elementsEqual(key.utf8) } }
        guard let text = NativeServiceConditions.rule(binding: binding, pinned: pinned, free: free) else { return nil }
        return NativeRuleTarget.make(.conditions, text)
    }

    static func readsOneWay(_ arguments: [String: NativeJSONValue]) -> Bool {
        let names = Array(arguments.keys)
        let shown = names.map(RuleRows.argumentName)
        for index in shown.indices where shown[(index + 1)...].contains(where: { NativeMCPAuthority.sameName($0, shown[index]) }) { return false }
        func texts(_ value: NativeJSONValue) -> [String] {
            switch value {
            case .string(let text): return [text]
            case .array(let items): return items.flatMap(texts)
            case .object(let members): return members.flatMap { [$0.key] + texts($0.value) }
            case .number, .bool, .null: return []
            }
        }
        guard names.allSatisfy(RuleRows.visible), arguments.values.flatMap(texts).allSatisfy(RuleRows.visible) else { return false }
        let starts = shown.map { RuleRows.conditionJoiner + $0 + RuleRows.valueJoiner }
        for value in arguments.values {
            let read = [RuleRows.shownValue(value)] + texts(value)
            for text in read where text.contains(RuleRows.freeLead) || starts.contains(where: text.contains) { return false }
        }
        return true
    }

    static func condition(_ subject: NativeCardSubject, free: [String]) -> NativeRuleTarget? {
        guard let call = call(subject), readsOneWay(call.arguments), let target = condition(binding: call.binding, arguments: call.arguments, free: free),
              whenStatement(subject, target: target) != nil else { return nil }
        return target
    }

    static func whenStatement(_ subject: NativeCardSubject, target: NativeRuleTarget) -> String? {
        let statement = "Always allow: \(subject.service?.words ?? subject.toolTitle)" + RuleRows.conditions(target)
        return statement.count <= NativeRuleRecord.maximumStatementCharacters ? statement : nil
    }

    static func whenShown(_ subject: NativeCardSubject) -> Bool {
        guard let call = call(subject), readsOneWay(call.arguments), let target = condition(subject, free: []) else { return false }
        return CardAnswers.shown(RuleRows.conditions(target)) != nil
    }

    static let notSaved = "The change couldn't be saved, so nothing was changed. Try again."

    static func setting(_ kind: NativeCardChoiceKind, subject: NativeCardSubject) -> NativeServiceSetting? {
        guard kind == .allowAlways, subject.action == .serviceChanges, subject.service != nil, coverage(subject) == .wholeTool,
              let tag = serviceTag(subject) else { return nil }
        return NativeServiceSetting(tag: tag.value, toolID: subject.toolID, allowed: true)
    }

    static func writesSetting(_ kind: NativeCardChoiceKind, subject: NativeCardSubject) -> Bool {
        kind == .allowAlways && subject.action == .serviceChanges && subject.service != nil
    }

    static func lead(_ kind: NativeCardChoiceKind, place: NativeCardPlace) -> String {
        switch kind {
        case .allowAlways, .allowWhen: return "Always allow"
        case .allowSchedule: return "For this schedule, allow"
        case .allowHere:
            if case .chat = place { return "In this chat, allow" }
            return "For this, allow"
        case .never, .allowOnce, .decline: return "Never allow"
        }
    }

    static func records(_ kind: NativeCardChoiceKind, subject: NativeCardSubject, place: NativeCardPlace, originMessageID: String?,
                        originToolCallID: String? = nil, now: Date = Date(), free: [String]? = nil) -> [NativeRuleRecord] {
        guard kind.saves, !writesSetting(kind, subject: subject),
              offered(subject, place: place).contains(where: { $0.kind == kind }) || earlierWires(subject).contains(kind.rawValue),
              let scope = scope(kind, place: place) else { return [] }
        let effect: NativeRuleEffect = kind == .never ? .forbid : .allow
        func record(_ action: NativeActionClass?, tool: String?, target: NativeRuleTarget?, statement: String) -> NativeRuleRecord {
            NativeRuleRecord(scope: scope, action: action, toolID: tool, target: target, effect: effect, statement: statement,
                             origin: .confirmCard, originConversationID: place.conversationID, originMessageID: originMessageID,
                             originToolCallID: originMessageID == nil ? nil : originToolCallID,
                             reason: "You chose this on a confirmation card.", createdAt: now)
        }
        if kind == .allowWhen {
            guard let free, let target = condition(subject, free: free), let statement = whenStatement(subject, target: target) else { return [] }
            return [record(subject.action, tool: subject.toolID, target: target, statement: statement)]
        }
        let covered = coverage(subject)
        if kind == .never {
            switch covered {
            case .commandPrefix, .commandsOnly:
                return [record(nil, tool: subject.toolID, target: nil, statement: "Never run commands \(place.neverWords)")]
            case .folders(let folders):
                return folders.map { record(subject.action, tool: nil, target: $0, statement: "Never allow \(covers(subject) ?? "this")") }
            case .sendTargets(let targets):
                return targets.map { record(subject.action, tool: nil, target: $0, statement: "Never allow sending to \($0.value)") }
            case .wholeTool:
                return [record(subject.action, tool: subject.toolID, target: serviceTag(subject), statement: "Never allow: \(subject.service?.words ?? subject.toolTitle)")]
            case .none:
                return []
            }
        }
        let statement = covered == .wholeTool ? "\(lead(kind, place: place)): \(subject.service?.words ?? subject.toolTitle)" : "\(lead(kind, place: place)) \(covers(subject) ?? "this")"
        switch covered {
        case .commandPrefix(let prefix):
            return [record(.commands, tool: subject.toolID, target: prefix, statement: statement)]
        case .folders(let folders):
            return folders.map { record(subject.action, tool: nil, target: $0, statement: statement) }
        case .sendTargets(let targets):
            return targets.map { record(subject.action, tool: subject.toolID, target: $0, statement: statement) }
        case .wholeTool:
            return [record(subject.action, tool: subject.toolID, target: serviceTag(subject), statement: statement)]
        case .commandsOnly, .none:
            return []
        }
    }
}
