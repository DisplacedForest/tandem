import Foundation

struct ReplyWorkRow: Equatable, Identifiable {
    let id: String
    let step: NativeRunStep
    let line: String
    var count: Int
    var problem: String?
    var why: NativeRuleWhy? = nil
}

enum ReplyWorkPart: Equatable, Identifiable {
    case said(Int, String)
    case stretch(Int, [NativeToolActivity])

    var id: Int {
        switch self {
        case .said(let index, _), .stretch(let index, _): return index
        }
    }
}

struct ReplyWork: Equatable {
    var parts: [ReplyWorkPart]
    var answer: String
    var seconds: TimeInterval?
    var running: Bool
    var began: Date

    var stretches: [[NativeToolActivity]] {
        parts.compactMap { part in
            if case .stretch(_, let activities) = part { return activities }
            return nil
        }
    }
}

enum ReplyWorkModel {
    static let worked = "Worked"
    static let working = "Working"
    static let separator = "\n\n"

    static func counted(_ message: Message) -> [NativeToolActivity] {
        message.toolActivities.filter { $0.toolID != CompanionTalkTools.toolID }
    }

    static let unplaced = -1

    static func kept(_ offset: Int, before: String, text: String) -> Bool {
        guard offset >= 0, offset <= before.count, offset <= text.count else { return false }
        return before.prefix(offset) == text.prefix(offset)
    }

    static func stamped(_ next: [NativeToolActivity], earlier: [NativeToolActivity], before: String, text: String, now: Date) -> [NativeToolActivity] {
        var known: [String: NativeToolActivity] = [:]
        for activity in earlier { known[activity.id] = activity }
        let moved = earlier.contains { activity in activity.after.map { !kept($0, before: before, text: text) } ?? false }
        var result = next
        for index in result.indices {
            let before = known[result[index].id]
            result[index].after = moved ? unplaced : before?.after ?? result[index].after ?? text.count
            if result[index].state == .pending {
                result[index].until = nil
            } else {
                result[index].until = before?.until ?? result[index].until ?? now
            }
        }
        if let last = result.indices.last, result[last].state != .pending { result[last].until = now }
        return result
    }

    static func placed(_ activities: [NativeToolActivity], in text: String) -> [Int]? {
        let total = text.count
        var offsets: [Int] = []
        for activity in activities {
            guard let after = activity.after, after >= 0, after >= (offsets.last ?? 0), after <= total else { return nil }
            offsets.append(after)
        }
        for offset in Set(offsets) where offset > 0 && offset < total {
            let rest = text[text.index(text.startIndex, offsetBy: offset)...]
            guard rest.hasPrefix(separator) else { return nil }
        }
        return offsets
    }

    static func work(_ message: Message, running: Bool = false) -> ReplyWork? {
        let activities = counted(message)
        guard message.role == .assistant, message.delivery == nil, !activities.isEmpty else { return nil }
        let seconds: TimeInterval? = {
            guard let last = activities.compactMap(\.until).max(), last >= message.createdAt else { return nil }
            return last.timeIntervalSince(message.createdAt)
        }()
        guard let offsets = placed(activities, in: message.text) else {
            return ReplyWork(parts: [.stretch(0, activities)], answer: message.text, seconds: seconds, running: running, began: message.createdAt)
        }
        var parts: [ReplyWorkPart] = []
        var cursor = 0
        var group: [NativeToolActivity] = []
        func slice(_ from: Int, _ to: Int) -> String {
            let start = message.text.index(message.text.startIndex, offsetBy: from)
            let end = message.text.index(message.text.startIndex, offsetBy: to)
            return String(message.text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for (activity, offset) in zip(activities, offsets) {
            if offset > cursor {
                if !group.isEmpty {
                    parts.append(.stretch(parts.count, group))
                    group = []
                }
                let said = slice(cursor, offset)
                if !said.isEmpty { parts.append(.said(parts.count, said)) }
                cursor = offset
            }
            group.append(activity)
        }
        if !group.isEmpty { parts.append(.stretch(parts.count, group)) }
        return ReplyWork(parts: parts, answer: slice(cursor, message.text.count), seconds: seconds, running: running, began: message.createdAt)
    }

    static func saying(_ text: String, in message: Message) -> Message {
        var copy = message
        copy.text = text
        return copy
    }

    static func header(_ work: ReplyWork, now: Date) -> String {
        if work.running { return working + " " + clock(max(0, now.timeIntervalSince(work.began))) }
        guard let seconds = work.seconds else { return worked }
        return NativeScheduleClock.worked(seconds)
    }

    static func clock(_ seconds: TimeInterval) -> String {
        String(NativeScheduleClock.worked(seconds).dropFirst("Worked for ".count))
    }

    static func service(_ activity: NativeToolActivity) -> (name: String, tool: String)? {
        guard !NativeChatToolCatalog.tools.contains(where: { $0.id == activity.toolID }),
              let split = activity.title.range(of: ": ") else { return nil }
        let name = NativeToolRepair.plain(String(activity.title[..<split.lowerBound]))
        guard !name.isEmpty else { return nil }
        return (name, String(activity.title[split.upperBound...]))
    }

    static func arguments(_ activity: NativeToolActivity) -> [String: NativeJSONValue] {
        NativeToolActivityChip.fields(activity.request) ?? [:]
    }

    static func cut(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let limit = NativeResourcePolicy.companionLabelScalars
        return line.unicodeScalars.count > limit ? NativeCompanionWorker.cut(line, scalars: limit - 3) + "..." : line
    }

    static func step(_ activity: NativeToolActivity) -> NativeRunStep {
        let values = arguments(activity)
        if activity.toolID == NativeCommandTools.toolID, case .string(let command)? = values["command"] {
            return NativeRunStep(tool: activity.toolID, line: "Ran " + cut(command))
        }
        if activity.toolID == NativeWebTools.searchToolID, case .string(let query)? = values["query"] {
            return NativeRunStep(tool: activity.toolID, line: "Searched the web for " + cut(query))
        }
        if let service = service(activity) {
            return NativeRunStep(tool: activity.toolID, line: RuleRows.readableTool(service.tool, service: service.name), service: service.name,
                                 subject: NativeCompanionWorker.subject(values))
        }
        return NativeRunStep(tool: activity.toolID, line: activity.title, subject: NativeCompanionWorker.subject(values))
    }

    static func problem(_ activity: NativeToolActivity) -> String? {
        if let why = activity.why { return RefusalCopy.label(why) }
        if activity.unconfirmed == true { return NativeToolActivityChip.unconfirmedLine }
        if NativeToolActivityChip.isDeclined(activity) { return "You declined this." }
        switch activity.state {
        case .pending, .succeeded: return nil
        case .canceled: return "This was stopped before it finished."
        case .failed:
            let shown = activity.result.map { NativeToolActivityChip.shownResult($0, toolID: activity.toolID) } ?? ""
            let first = shown.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            let plain = !first.isEmpty && !first.hasPrefix("{") && !first.hasPrefix("[")
            return plain ? cut(first) : "This didn't work."
        }
    }

    static func rows(_ activities: [NativeToolActivity]) -> [ReplyWorkRow] {
        var rows: [ReplyWorkRow] = []
        for activity in activities {
            let made = step(activity)
            let trouble = problem(activity)
            if trouble == nil, let last = rows.last, last.problem == nil, last.line == made.shown, last.step.tool == made.tool {
                rows[rows.count - 1].count += 1
            } else {
                rows.append(ReplyWorkRow(id: activity.id, step: made, line: made.shown, count: 1, problem: trouble,
                                         why: activity.toolID == NativeCommandTools.toolID ? nil : activity.why))
            }
        }
        return rows
    }

    static func line(_ row: ReplyWorkRow) -> String {
        row.count > 1 ? "\(row.line) \u{00B7} \(row.count) calls" : row.line
    }

    static func phrase(_ tool: String, count: Int, live: Bool) -> String? {
        switch tool {
        case NativeCommandTools.toolID: return (live ? "running " : "ran ") + (count == 1 ? "a command" : "commands")
        case NativeWebTools.searchToolID: return live ? "searching the web" : "searched the web"
        case NativeWebTools.fetchToolID: return (live ? "reading " : "read ") + (count == 1 ? "a page" : "\(count) pages")
        case NativeWebTools.researchToolID: return live ? "researching" : "researched"
        case NativeImageTools.toolID: return (live ? "making " : "made ") + (count == 1 ? "a picture" : "\(count) pictures")
        case NativeTaskTools.toolID: return live ? "starting work" : "started work"
        default: return nil
        }
    }

    static func summary(_ activities: [NativeToolActivity], live: Bool = false) -> String {
        let used = live ? "using " : "used "
        var order: [String] = []
        var counts: [String: Int] = [:]
        var services: [String] = []
        var named: [String: String] = [:]
        for activity in activities {
            if let service = service(activity) {
                if !services.contains(service.name) { services.append(service.name) }
                if !order.contains("service") { order.append("service") }
                continue
            }
            if counts[activity.toolID] == nil {
                order.append(activity.toolID)
                let title = ScheduledRunSteps.toolName(activity.toolID) ?? activity.title
                named[activity.toolID] = used + title.prefix(1).lowercased() + title.dropFirst()
            }
            counts[activity.toolID, default: 0] += 1
        }
        var said: [String] = []
        for key in order {
            let next = key == "service" ? used + ScheduledRunSteps.listed(services) : phrase(key, count: counts[key] ?? 1, live: live) ?? named[key] ?? ""
            if !next.isEmpty, !said.contains(next) { said.append(next) }
        }
        let joined = said.joined(separator: ", ")
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }

    static func current(_ activities: [NativeToolActivity], running: Bool) -> String {
        let pending = activities.filter { $0.state == .pending }
        guard running, !pending.isEmpty else { return summary(activities) }
        return summary(pending, live: true)
    }

    static func lead(_ activities: [NativeToolActivity], running: Bool = false) -> NativeRunStep? {
        let pending = activities.filter { $0.state == .pending }
        if running, !pending.isEmpty { return ScheduledRunSteps.lead(pending.map(step)) }
        return ScheduledRunSteps.lead(activities.map(step))
    }
}
