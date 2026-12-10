import Foundation

enum ScheduledSection: String, CaseIterable, Identifiable, Sendable {
    case active, paused, completed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .active: return "Active"
        case .paused: return "Paused"
        case .completed: return "Completed"
        }
    }

    var startsFolded: Bool { self == .paused }
}

enum ScheduledStatus: String, CaseIterable, Identifiable, Sendable {
    case all, active, paused, completed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .active: return "Active"
        case .paused: return "Paused"
        case .completed: return "Completed"
        }
    }

    var section: ScheduledSection? {
        switch self {
        case .all: return nil
        case .active: return .active
        case .paused: return .paused
        case .completed: return .completed
        }
    }

    func unfolding(_ folded: Set<ScheduledSection>) -> Set<ScheduledSection> {
        guard let section else { return folded }
        return folded.subtracting([section])
    }

    func shows(_ section: ScheduledSection) -> Bool {
        switch self {
        case .all: return true
        case .active: return section == .active
        case .paused: return section == .paused
        case .completed: return section == .completed
        }
    }
}

enum ScheduledSort: String, CaseIterable, Identifiable, Sendable {
    case standard, nextRun, recentlyUpdated, name

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "Default"
        case .nextRun: return "Next run"
        case .recentlyUpdated: return "Recently updated"
        case .name: return "Name"
        }
    }
}

enum ScheduledList {
    static func section(_ schedule: NativeSchedule, now: Date = Date()) -> ScheduledSection {
        if schedule.enabled { return .active }
        if case .once(let at) = schedule.cadence, at <= now, let outcome = schedule.lastOutcome,
           [NativeScheduleOutcome.completed, .failed, .stopped].contains(outcome) { return .completed }
        return .paused
    }

    static func rows(_ schedules: [NativeSchedule], in section: ScheduledSection, search: String = "", now: Date = Date(),
                     sort: ScheduledSort = .standard) -> [NativeSchedule] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = schedules
            .filter { self.section($0, now: now) == section }
            .filter { needle.isEmpty || $0.title.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        switch sort {
        case .standard, .nextRun: return byNextRun(matching)
        case .recentlyUpdated:
            return matching.sorted { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.createdAt > $1.createdAt }
        case .name:
            return matching.sorted {
                let order = $0.title.localizedStandardCompare($1.title)
                return order == .orderedSame ? $0.createdAt < $1.createdAt : order == .orderedAscending
            }
        }
    }

    static func byNextRun(_ schedules: [NativeSchedule]) -> [NativeSchedule] {
        schedules
            .sorted { first, second in
                switch (first.nextRunAt, second.nextRunAt) {
                case let (one?, two?) where one != two: return one < two
                case (_?, nil): return true
                case (nil, _?): return false
                default: return first.createdAt < second.createdAt
                }
            }
    }

    static func repeats(_ cadence: NativeScheduleCadence) -> String? {
        switch cadence {
        case .daily(let minute): return "Daily at \(NativeScheduleCadence.clock(minute))"
        case .weekdays(let minute): return "Weekdays at \(NativeScheduleCadence.clock(minute))"
        case .weekly(let weekday, let minute): return "\(NativeScheduleCadence.weekdayName(weekday))s at \(NativeScheduleCadence.clock(minute))"
        case .everyHours(let hours): return hours == 1 ? "Hourly" : "Every \(hours) hours"
        case .once: return nil
        }
    }

    static func when(_ date: Date, once: Bool, now: Date, calendar: Calendar, locale: Locale) -> String {
        let minute = calendar.component(.minute, from: date)
        let hour = NativeScheduleClock.formatter(minute == 0 ? "j" : "jmm", calendar: calendar, locale: locale)
        let time = NativeScheduleClock.guarded { hour.string(from: date) }
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(time)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "Tomorrow \(time)"
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let day = NativeScheduleClock.formatter(sameYear ? "MMMd" : "yMMMd", calendar: calendar, locale: locale)
        let dated = NativeScheduleClock.guarded { day.string(from: date) }
        guard once else { return dated }
        let full = NativeScheduleClock.formatter("jmm", calendar: calendar, locale: locale)
        return "\(dated), \(NativeScheduleClock.guarded { full.string(from: date) })"
    }

    static func line(_ schedule: NativeSchedule, now: Date, locale: Locale = .autoupdatingCurrent, base: Calendar = .autoupdatingCurrent,
                     held: String? = nil) -> String {
        var calendar = base
        calendar.timeZone = schedule.timeZone
        let once: Date? = { if case .once(let at) = schedule.cadence { return at } else { return nil } }()
        var parts: [String] = []
        if let held {
            parts.append(held)
        } else if schedule.enabled, let next = schedule.nextRunAt {
            parts.append(when(next, once: once != nil, now: now, calendar: calendar, locale: locale))
        } else if let once {
            parts.append(when(once, once: true, now: now, calendar: calendar, locale: locale))
        }
        if let repeats = repeats(schedule.cadence) { parts.append(repeats) }
        return parts.joined(separator: " \u{00B7} ")
    }
}
