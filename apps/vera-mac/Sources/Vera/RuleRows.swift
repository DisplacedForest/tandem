import Foundation

struct RulePlaces: Equatable, Sendable {
    var chats: [String: String] = [:]
    var companionThreadID: String?
    var projects: [String: String] = [:]
    var schedules: [String: String] = [:]
    var work: [String: String] = [:]
    var tools: [String: String] = [:]
    var services: [String: NativeServiceTool] = [:]
    var toolLabels: [String: String] = [:]
    var serviceNames: [String: String] = [:]
    var untitledTools: Set<String> = []

    func serviceNames(for record: NativeRuleRecord) -> [String] {
        guard let tag = record.serviceTag, let id = NativeServiceRuleTag.serviceID(tag) else { return Array(serviceNames.values) }
        return serviceNames[id].map { [$0] } ?? []
    }

    func contains(_ scope: NativeRuleScope) -> Bool {
        switch scope {
        case .everywhere: return true
        case .conversation(let id): return chats[id] != nil || id == companionThreadID
        case .project(let id): return projects[id] != nil
        case .schedule(let id): return schedules[id] != nil
        case .task(let id): return work[id] != nil
        }
    }
}

struct RuleRow: Identifiable, Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case saved(String)
        case chat(conversationID: String, action: NativeActionClass)
    }

    let id: String
    let source: Source
    let sentence: String
    let place: CompanionLine
    let note: CompanionLine?
    let off: Bool
    let widens: Bool
    let widenQuestion: String?
    var confirm: ServiceAllowConfirm? = nil

    var line: CompanionLine { .parts([.text(sentence + ", ")] + place.parts) }
    var toggleTitle: String? {
        guard case .saved = source else { return nil }
        return off ? RuleRows.switchOn : RuleRows.switchOff
    }
    var menuTitles: [String] { [toggleTitle, widens ? RuleRows.applyEverywhere : nil].compactMap { $0 } }
}

enum RuleRows {
    static let sectionTitle = "Rules you saved"
    static let empty = "Nothing saved yet. Rules you save from a card show up here."
    static let remove = "Remove"
    static let more = "More"
    static let switchOff = "Switch off"
    static let switchOn = "Switch on"
    static let applyEverywhere = "Apply everywhere"
    static let widenConfirm = "Apply everywhere"
    static let cancel = "Cancel"
    static let offMark = "Switched off"
    static let carriedOver = "Carried over from an earlier version"
    static let everywhere = "everywhere"
    static let unnamedWork = "for untitled work"
    static let fallbackTool = "this action"

    static func plain(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    static func lead(_ effect: NativeRuleEffect) -> String {
        switch effect {
        case .allow: return "Always allow"
        case .ask: return "Always ask before"
        case .handOff: return "Not allowed:"
        case .forbid: return "Never allow"
        }
    }


    static func wholeServiceTool(_ record: NativeRuleRecord) -> Bool {
        record.action == .serviceChanges && record.wholeTool
    }

    static func readsInternal(_ title: String) -> Bool {
        let text = plain(title)
        guard !text.isEmpty else { return false }
        if text.contains("_") { return true }
        if text.range(of: "[A-Z]{2,}-[A-Z]{2,}", options: .regularExpression) != nil { return true }
        if text.range(of: "^[a-z0-9]+(-[a-z0-9]+)+$", options: .regularExpression) != nil { return true }
        if text.range(of: "^[a-z]{2,}[A-Z][A-Za-z0-9]*$", options: .regularExpression) != nil { return true }
        return false
    }

    static func selectorWord(_ word: Substring) -> Bool {
        let core = word.trimmingCharacters(in: .punctuationCharacters.subtracting(CharacterSet(charactersIn: "_-")))
        guard !core.isEmpty else { return false }
        if core.contains("_") { return true }
        if core.range(of: "^[a-z]{2,}[A-Z][A-Za-z0-9]*$", options: .regularExpression) != nil { return true }
        if core.range(of: "^[A-Z]{2,}-[A-Z]{2,}$", options: .regularExpression) != nil { return true }
        return core.range(of: "^[a-z0-9]+(-[a-z0-9]+)+$", options: .regularExpression) != nil
    }

    static func titleInternal(_ title: String) -> Bool { readsInternal(title) || holdsSelector(title) }

    static func holdsSelector(_ text: String) -> Bool {
        plain(text).split(separator: " ").contains(where: selectorWord)
    }

    static func readable(_ name: String) -> String {
        plain(name).split(separator: " ").map { word -> String in
            guard selectorWord(word) else { return String(word) }
            var spaced = String(word).replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
            spaced = spaced.replacingOccurrences(of: "[_]+", with: " ", options: .regularExpression)
            spaced = spaced.replacingOccurrences(of: "([A-Za-z0-9])-([A-Za-z0-9])", with: "$1 $2", options: .regularExpression)
            let camel = word.range(of: "^[a-z]{2,}[A-Z]", options: .regularExpression) != nil
            return camel ? spaced.lowercased() : spaced
        }.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func doesWhat(_ detail: String?) -> String {
        let text = plain(detail ?? "")
        guard !text.isEmpty else { return "" }
        var end = text.endIndex
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .bySentences) { _, range, _, stop in
            end = range.upperBound
            stop = true
        }
        var first = text[..<end].trimmingCharacters(in: .whitespaces)
        while let last = first.last, ".!:;".contains(last) { first.removeLast() }
        guard let lead = first.first else { return "" }
        let second = first.dropFirst().first
        let keepCase = second.map { $0.isUppercase } ?? true
        return keepCase ? first : lead.lowercased() + first.dropFirst()
    }

    static func plainTool(title: String, detail: String?, service: String?, titled: Bool = true) -> String {
        let name = plain(title)
        let owner = plain(service ?? "")
        if titled, !name.isEmpty, !titleInternal(name) { return owner.isEmpty ? name : "\(name) in \(owner)" }
        let what = doesWhat(detail)
        if !what.isEmpty, !readsInternal(what), !holdsSelector(what) { return owner.isEmpty ? what : "\(owner) (\(what))" }
        let shown = titled ? quoted(name, verbatim: true) : quoted(toolName(raw: name, service: owner.isEmpty ? nil : owner), verbatim: true)
        return owner.isEmpty || shown.isEmpty ? shown : "\(shown) in \(owner)"
    }

    static func toolName(raw: String, service: String?) -> String {
        let named = CompanionPermissionText.actionName(raw, service: service)
        let spaced = named.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: "([A-Za-z0-9])-([A-Za-z0-9])", with: "$1 $2", options: .regularExpression)
        guard spaced != named, let first = spaced.first else { return named }
        return first.uppercased() + spaced.dropFirst().lowercased()
    }

    static func quoted(_ name: String, verbatim: Bool = false, service: String? = nil) -> String {
        let text = plain(name)
        guard !text.isEmpty else { return "" }
        return "\u{201C}\(verbatim ? text : readableTool(text, service: service))\u{201D}"
    }

    static func readableTool(_ name: String, service: String?) -> String {
        let text = plain(name)
        let words = text.split(separator: " ")
        return words.count == 1 && selectorWord(words[0]) ? toolName(raw: text, service: service) : text
    }

    static func savedParts(_ record: NativeRuleRecord, services: [String] = []) -> (tool: String, service: String)? {
        let saved = toolName(record)
        guard saved != fallbackTool else { return nil }
        for name in services.map(plain).filter({ !$0.isEmpty }).sorted(by: { $0.count > $1.count }) where saved.hasSuffix(" in " + name) {
            let tool = String(saved.dropLast(name.count + 4))
            if !tool.isEmpty { return (tool, name) }
        }
        guard let range = saved.range(of: " in ", options: .backwards) else { return (saved, "") }
        return (String(saved[..<range.lowerBound]), String(saved[range.upperBound...]))
    }

    static func serviceSentence(_ record: NativeRuleRecord, tools: [String: String], services: [String] = []) -> String {
        let lead = lead(record.effect)
        let live = plain(record.toolID.flatMap { tools[$0] } ?? "")
        guard live.isEmpty else { return "\(lead) \(live)" }
        guard let parts = savedParts(record, services: services) else { return "\(lead) \(record.action == .serviceChanges ? goneService : fallbackTool)" }
        let tool = titleInternal(parts.tool) ? quoted(parts.tool, service: parts.service) : plain(parts.tool)
        let service = plain(parts.service)
        return "\(lead) \(service.isEmpty ? tool : "\(tool) in \(service)")"
    }

    static let shownValueLimit = 80

    static func argumentName(_ name: String) -> String {
        let spaced = plain(name.replacingOccurrences(of: "_", with: " "))
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }

    static func shownValue(_ value: NativeJSONValue) -> String {
        let text: String
        switch value {
        case .string(let string): text = plain(string).isEmpty ? emptyValue : plain(string)
        case .number(let number):
            text = number == number.rounded() && abs(number) < 1e15 ? String(Int64(number)) : String(number)
        case .bool(let flag): text = flag ? "true" : "false"
        case .null: text = emptyValue
        case .array(let items) where items.count == 1: return shownValue(items[0])
        case .array(let items): return items.map(shownValue).joined(separator: listJoiner)
        case .object: text = plain(NativeEffectProposal.canonicalArguments(value))
        }
        return text.count > shownValueLimit ? String(text.prefix(shownValueLimit - 3)) + "..." : text
    }

    static let listJoiner = " and "

    static func visible(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            guard scalar != " " else { return true }
            guard !scalar.properties.isDefaultIgnorableCodePoint, !scalar.properties.isWhitespace else { return false }
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .nonspacingMark, .spacingMark, .enclosingMark,
                 .decimalNumber, .letterNumber, .otherNumber,
                 .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation,
                 .mathSymbol, .currencySymbol, .modifierSymbol:
                return true
            default:
                return false
            }
        }
    }

    static func showsWhole(_ value: NativeJSONValue) -> Bool {
        switch value {
        case .string(let string): return !string.isEmpty && plain(string) == string && string.count <= shownValueLimit
        case .number(let number): return number.isFinite && shownValue(value).count <= shownValueLimit
        case .bool, .null: return true
        case .array(let items):
            let plainItems = items.allSatisfy { item in
                switch item {
                case .array, .object: return false
                case .string(let string): return showsWhole(item) && !string.contains(listJoiner)
                case .number, .bool, .null: return showsWhole(item)
                }
            }
            return !items.isEmpty && plainItems && shownValue(value).count <= shownValueLimit && items.map(shownValue).joined(separator: listJoiner).count <= shownValueLimit
        case .object:
            let text = NativeEffectProposal.canonicalArguments(value)
            return plain(text) == text && text.count <= shownValueLimit
        }
    }

    static let conditionLead = " when "
    static let valueJoiner = " is "
    static let conditionJoiner = ", "
    static let freeLead = ", with any "
    static let eitherJoiner = " or "

    static func either(_ names: [String]) -> String {
        guard names.count > 1, let last = names.last else { return names.first ?? "" }
        return names.dropLast().joined(separator: conditionJoiner) + eitherJoiner + last
    }

    static func conditions(_ target: NativeRuleTarget) -> String {
        guard target.kind == .conditions, let rule = NativeServiceConditions.rule(target.value) else { return "" }
        let pinned = rule.pinned.keys.sorted().compactMap { name in
            rule.pinned[name].map { argumentName(name) + valueJoiner + shownValue($0) }
        }
        let free = rule.free.sorted().map(argumentName)
        let any = free.isEmpty ? "" : freeLead + either(free)
        return conditionLead + pinned.joined(separator: conditionJoiner) + any
    }

    static func toolName(_ record: NativeRuleRecord) -> String {
        guard let range = record.statement.range(of: ": ") else { return fallbackTool }
        var saved = plain(String(record.statement[range.upperBound...]))
        if let target = record.target, target.kind == .conditions {
            let detail = plain(conditions(target))
            if !detail.isEmpty, saved.hasSuffix(detail) { saved = plain(String(saved.dropLast(detail.count))) }
        }
        let name = saved
        return name.isEmpty ? fallbackTool : name
    }

    static let emptyValue = "empty"
    static let goneService = "a service that's no longer here"
    static let goneTool = "a tool that's no longer here"
    static let lostChat = "in a chat that couldn't be loaded"
    static let lostProject = "in a project that couldn't be loaded"
    static let lostSchedule = "for a schedule that couldn't be loaded"

    static func toolNames(_ entries: [(id: String, title: String, hints: [String])]) -> [String: String] {
        var names: [String: String] = [:]
        let counted = Dictionary(grouping: entries, by: { plain($0.title).lowercased() })
        for (_, group) in counted {
            guard group.count > 1 else {
                if let only = group.first { names[only.id] = plain(only.title) }
                continue
            }
            let ordered = group.sorted { $0.id < $1.id }
            var labels: [String] = []
            for depth in 1...2 {
                labels = ordered.map { entry in plain(entry.hints.prefix(depth).joined(separator: ", ")) }
                if Set(labels.map { $0.lowercased() }).count == ordered.count, !labels.contains("") { break }
                labels = []
            }
            for (index, entry) in ordered.enumerated() {
                names[entry.id] = "\(plain(entry.title)) (\(labels.isEmpty ? String(index + 1) : labels[index]))"
            }
        }
        var taken: Set<String> = []
        for id in names.keys.sorted() {
            guard let label = names[id] else { continue }
            var unique = label
            var number = 2
            while taken.contains(unique.lowercased()) {
                unique = "\(label) (\(number))"
                number += 1
            }
            taken.insert(unique.lowercased())
            names[id] = unique
        }
        return names
    }

    static func through(_ record: NativeRuleRecord, tools: [String: String]) -> String {
        guard let id = record.toolID, id != NativeCommandTools.toolID else { return "" }
        let name = plain(tools[id] ?? "")
        return " through " + (name.isEmpty ? goneTool : name)
    }

    static func sentence(_ record: NativeRuleRecord, tools: [String: String] = [:], services: [String] = []) -> String {
        let lead = lead(record.effect)
        if let target = record.target {
            switch target.kind {
            case .commandPrefix: return "\(lead) commands that start with \(plain(target.value))"
            case .folder:
                let name = plain(NativeCardChoices.name(target.value))
                let covered = record.action == .trash ? "\(lead) moving things in \(name) to the Trash" : "\(lead) file edits in \(name)"
                return covered + through(record, tools: tools)
            case .service where record.action == .serviceChanges: return serviceSentence(record, tools: tools, services: services)
            case .conditions: return serviceSentence(record, tools: tools, services: services) + conditions(target)
            case .recipient, .service: return "\(lead) sending to \(plain(target.value))" + through(record, tools: tools)
            }
        }
        if record.toolID == NativeCommandTools.toolID, record.action == nil || record.action == .commands {
            switch record.effect {
            case .forbid: return "Never run commands"
            case .ask: return "Always ask before running commands"
            case .handOff: return "Not allowed: commands"
            case .allow: return "Always allow commands"
            }
        }
        if wholeServiceTool(record) { return serviceSentence(record, tools: tools, services: services) }
        if let id = record.toolID {
            let live = plain(tools[id] ?? "")
            let saved = toolName(record)
            let shown = !live.isEmpty ? live : titleInternal(saved) ? quoted(saved) : plain(saved)
            return shown.hasPrefix("\u{201C}") ? "\(lead) \(shown)" : "\(colon(lead)) \(shown)"
        }
        if let action = record.action, RuleOffer.offerable(action) { return "\(lead) \(RuleOfferCopy.words(action))" }
        if let action = record.action { return "\(colon(lead)) \(lowered(action.title))" }
        return "\(colon(lead)) \(fallbackTool)"
    }

    static func lowered(_ text: String) -> String { text.prefix(1).lowercased() + text.dropFirst() }

    static func colon(_ lead: String) -> String { lead.hasSuffix(":") ? lead : lead + ":" }

    static func place(_ scope: NativeRuleScope, places: RulePlaces) -> CompanionLine {
        switch scope {
        case .everywhere: return .literal(everywhere)
        case .conversation(let id):
            if id == places.companionThreadID { return .parts([.text("in "), .name, .text("'s thread")]) }
            let title = plain(places.chats[id] ?? "")
            return .literal(title.isEmpty ? lostChat : "in \(title)")
        case .project(let id):
            let name = plain(places.projects[id] ?? "")
            return .literal(name.isEmpty ? lostProject : "in the \(name) project")
        case .schedule(let id):
            let title = plain(places.schedules[id] ?? "")
            return .literal(title.isEmpty ? lostSchedule : "for the schedule \(title)")
        case .task(let id):
            let title = plain(places.work[id] ?? "")
            return .literal(title.isEmpty ? unnamedWork : "for \(title)")
        }
    }

    static func sortKey(_ scope: NativeRuleScope, places: RulePlaces) -> String {
        let line = place(scope, places: places)
        if case .conversation(let id) = scope, id == places.companionThreadID { return line.plain(name: CompanionSentence.placeholder) }
        return line.plain(name: nil).replacingOccurrences(of: CompanionSentence.placeholder, with: "name")
    }

    static func day(_ date: Date, now: Date, calendar: Calendar) -> String {
        let start = calendar.startOfDay(for: now)
        let then = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: then, to: start).day ?? 0
        if days == 0 { return "today" }
        if days == 1 { return "yesterday" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = calendar.component(.year, from: date) == calendar.component(.year, from: now) ? "MMMM d" : "MMMM d, yyyy"
        return formatter.string(from: date)
    }

    static func until(_ date: Date, now: Date, calendar: Calendar) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        if days <= 0 { return "expires today" }
        if days == 1 { return "until tomorrow" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = days > 1 && days < 7 ? "EEEE" : "MMMM d"
        return "until " + formatter.string(from: date)
    }

    static func source(_ record: NativeRuleRecord, places: RulePlaces, now: Date, calendar: Calendar) -> CompanionLine? {
        switch record.origin {
        case .migration: return .literal(carriedOver)
        case .confirmCard:
            let when = day(record.createdAt, now: now, calendar: calendar)
            guard let id = record.originConversationID else { return .literal("From a card, \(when)") }
            if id == places.companionThreadID { return .parts([.text("From a card in "), .name, .text("'s thread, \(when)")]) }
            guard let title = places.chats[id], !plain(title).isEmpty else { return .literal("From a card, \(when)") }
            return .literal("From a card in \(plain(title)), \(when)")
        case .settings, .chat, .modelCard: return nil
        }
    }

    static func limit(_ record: NativeRuleRecord, now: Date, calendar: Calendar) -> String? {
        var parts: [String] = []
        if let uses = record.remainingUses { parts.append(uses == 1 ? "1 use left" : "\(uses) uses left") }
        if let end = record.expiresAt { parts.append(until(end, now: now, calendar: calendar)) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    static func widens(_ record: NativeRuleRecord) -> Bool {
        switch record.scope {
        case .conversation, .project: break
        case .everywhere, .task, .schedule: return false
        }
        if record.effect == .allow, record.action == .serviceChanges, record.toolID == nil, record.target == nil { return false }
        return record.effect == .allow || record.effect == .forbid
    }

    static func confirm(_ record: NativeRuleRecord, places: RulePlaces) -> ServiceAllowConfirm? {
        guard record.effect == .allow, wholeServiceTool(record), let id = record.toolID, let service = places.services[id] else { return nil }
        return titleInternal(service.tool) ? .unnamedTool(service) : .tool(service)
    }

    static func widens(_ record: NativeRuleRecord, places: RulePlaces) -> Bool {
        guard widens(record) else { return false }
        return record.effect == .forbid || !wholeServiceTool(record) || confirm(record, places: places) != nil
    }

    static func widenQuestion(_ record: NativeRuleRecord, tools: [String: String] = [:], services: [String] = []) -> String? {
        guard widens(record), record.effect == .forbid else { return nil }
        return "\(sentence(record, tools: tools, services: services)), everywhere?"
    }

    static func serviceToolName(_ record: NativeRuleRecord, places: RulePlaces) -> String? {
        guard let id = record.toolID, let label = places.toolLabels[id], !plain(label).isEmpty else { return nil }
        guard places.untitledTools.contains(id) else { return plain(label) }
        let names = places.serviceNames(for: record)
        return toolName(raw: label, service: names.count == 1 ? names[0] : nil)
    }

    static func serviceToolSentence(_ record: NativeRuleRecord, places: RulePlaces) -> String {
        let lead = lead(record.effect)
        let shown: String
        if let name = serviceToolName(record, places: places) ?? record.serviceToolName {
            shown = name.isEmpty ? fallbackTool : quoted(name, verbatim: true)
        } else if let parts = savedParts(record, services: places.serviceNames(for: record)), !parts.tool.isEmpty {
            shown = quoted(parts.tool, verbatim: false, service: parts.service)
        } else {
            shown = fallbackTool
        }
        if let target = record.target, target.kind == .conditions { return "\(lead) \(shown)" + conditions(target) }
        return "\(lead) \(shown)"
    }

    static func row(_ record: NativeRuleRecord, places: RulePlaces, now: Date, calendar: Calendar, inService: Bool = false) -> RuleRow {
        var notes: [CompanionLinePart] = []
        func add(_ parts: [CompanionLinePart]) {
            if !notes.isEmpty { notes.append(.text(". ")) }
            notes += parts
        }
        if record.status == .disabled { add([.text(offMark)]) }
        if let limit = limit(record, now: now, calendar: calendar) { add([.text(limit)]) }
        if let source = source(record, places: places, now: now, calendar: calendar) { add(source.parts) }
        return RuleRow(id: record.id, source: .saved(record.id), sentence: inService ? serviceToolSentence(record, places: places) : sentence(record, tools: places.tools, services: places.serviceNames(for: record)),
                       place: place(record.scope, places: places),
                       note: notes.isEmpty ? nil : .parts(notes), off: record.status == .disabled,
                       widens: widens(record, places: places), widenQuestion: widenQuestion(record, tools: places.tools, services: places.serviceNames(for: record)),
                       confirm: widens(record, places: places) ? confirm(record, places: places) : nil)
    }

    static func chatRow(conversationID: String, action: NativeActionClass, choice: NativeRuleChoice, places: RulePlaces) -> RuleRow {
        RuleRow(id: "chat|\(conversationID)|\(action.rawValue)", source: .chat(conversationID: conversationID, action: action),
                sentence: chatSentence(action, choice), place: place(.conversation(conversationID), places: places),
                note: nil, off: false, widens: false, widenQuestion: nil)
    }

    static func doing(_ action: NativeActionClass) -> String {
        switch action {
        case .fileEdits: return "file edits"
        case .commands: return "running commands"
        case .trash: return "moving files to the Trash"
        case .networkSends: return "sending"
        case .riskyCommands: return "running risky commands"
        case .reminders: return "changing reminders"
        case .serviceChanges: return "making changes through connected services"
        case .otherChanges: return "making other changes"
        case .credentialEntry, .payments, .permanentDeletion: return lowered(action.title)
        }
    }

    static func thing(_ action: NativeActionClass) -> String {
        switch action {
        case .fileEdits: return "file edits"
        case .commands: return "commands"
        case .trash: return "moving files to the Trash"
        case .networkSends: return "sending"
        case .riskyCommands: return "risky commands"
        case .reminders: return "reminder changes"
        case .serviceChanges: return "changes through connected services"
        case .otherChanges: return "other changes"
        case .credentialEntry, .payments, .permanentDeletion: return lowered(action.title)
        }
    }

    static func chatSentence(_ action: NativeActionClass, _ choice: NativeRuleChoice) -> String {
        switch choice {
        case .act: return "Always allow \(doing(action))"
        case .ask: return "Always ask before \(doing(action))"
        case .handOff: return "Not allowed: \(thing(action))"
        }
    }

    static func rank(_ scope: NativeRuleScope) -> Int {
        switch scope {
        case .everywhere: return 0
        case .project: return 1
        case .conversation: return 2
        case .schedule: return 3
        case .task: return 4
        }
    }

    static func rows(records: [NativeRuleRecord], chatRules: [(id: String, rules: NativeConversationRules)], places: RulePlaces,
                     defaults: NativeRules = .defaults, now: Date = Date(), calendar: Calendar = .current, inService: Bool = false) -> [RuleRow] {
        let shown = records.filter { $0.status != .revoked && places.contains($0.scope) }
        let ordered = shown.sorted { first, second in
            let left = (rank(first.scope), sortKey(first.scope, places: places))
            let right = (rank(second.scope), sortKey(second.scope, places: places))
            if left != right { return left < right }
            if first.createdAt != second.createdAt { return first.createdAt > second.createdAt }
            return first.id < second.id
        }
        var rows = ordered.map { row($0, places: places, now: now, calendar: calendar, inService: inService) }
        for entry in chatRules.sorted(by: { (places.chats[$0.id] ?? "", $0.id) < (places.chats[$1.id] ?? "", $1.id) })
        where places.contains(.conversation(entry.id)) {
            for action in NativeActionClass.allCases {
                guard let choice = entry.rules.choices[action], !defaults.holds(action),
                      choice.strictness > defaults.choice(for: action).strictness else { continue }
                rows.append(chatRow(conversationID: entry.id, action: action, choice: choice, places: places))
            }
        }
        return rows
    }

    static func leftBehind(_ records: [NativeRuleRecord], exists: (NativeRuleScope) -> Bool?) -> [String] {
        records.compactMap { record in
            guard record.status != .revoked, record.scope != .everywhere, exists(record.scope) == false else { return nil }
            return record.id
        }
    }

    static func screenStrings(_ rows: [RuleRow], name: String?) -> [String] {
        var strings = [sectionTitle, empty, remove, more, switchOff, switchOn, applyEverywhere, widenConfirm, cancel, goneTool, goneService,
                       lostChat, lostProject, lostSchedule]
        for row in rows {
            strings.append(row.line.plain(name: name))
            if let note = row.note { strings.append(note.plain(name: name)) }
            if let question = row.widenQuestion { strings.append(question) }
            if let confirm = row.confirm { strings.append(confirm.question) }
        }
        return strings
    }
}
