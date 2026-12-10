import Foundation

@MainActor
enum ScheduleSheetSelftest {
    typealias T = ScheduledRunTimeSelftest
    typealias Sheet = ScheduleEditor

    static func run() async throws {
        try words()
        try rules()
        try lines()
        try saving()
        try times()
        try nextRuns()
        try ending()
        try await store()
        print("  schedule sheet OK (title and repeat names, every stored rule opens as its kind and comes back unchanged, the rule line, Save waits for a change, the time list, next runs for each kind, the end date, Pause, an unedited save)")
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = T.chicago
        return calendar
    }

    static func words() throws {
        let require = NativeTaskFixture.require
        try require(Sheet.title(new: false).hasPrefix("Edit ") && Sheet.title(new: false) != "Edit schedule" && Sheet.title(new: true) == "New schedule", "The sheet is titled for editing and for a new one")
        try require(Sheet.Repeat.allCases.map(\.title) == ["Interval", "Daily", "Weekdays", "Weekly", "Once"], "The repeat names are in the reference's order, with one-time kept")
    }

    static func rules() throws {
        let require = NativeTaskFixture.require
        let once = T.at(2026, 12, 12, 16, 7).addingTimeInterval(13)
        let stored: [(NativeScheduleCadence, Sheet.Repeat)] = [
            (.everyHours(1), .hours), (.everyHours(6), .hours), (.daily(minuteOfDay: 1410), .daily), (.weekdays(minuteOfDay: 475), .weekdays),
            (.weekly(weekday: 6, minuteOfDay: 553), .weekly), (.once(once), .once),
        ]
        for (cadence, kind) in stored {
            let rule = Sheet.Rule(cadence, calendar: calendar)
            try require(rule.mode == kind, "\(cadence) opens as \(kind.title)")
            try require(rule.cadence(calendar: calendar) == cadence, "\(cadence) comes back unchanged when nothing was edited")
        }
        var moved = Sheet.Rule(.once(once), calendar: calendar)
        try require(moved.minute == 16 * 60 + 7, "A one-time rule opens with its own start time")
        moved.setStart(9 * 60 + 15, calendar: calendar)
        try require(moved.cadence(calendar: calendar) == .once(T.at(2026, 12, 12, 9, 15)), "A new start time keeps the day")
        moved.setDay(T.at(2027, 1, 9, 0, 0), calendar: calendar)
        try require(moved.cadence(calendar: calendar) == .once(T.at(2027, 1, 9, 9, 15)), "A new day keeps the start time")
        var weekly = Sheet.Rule(.daily(minuteOfDay: 540), calendar: calendar)
        weekly.mode = .weekly
        try require(weekly.cadence(calendar: calendar) == .weekly(weekday: 2, minuteOfDay: 540), "Switching to Weekly keeps the time and starts on Monday")
        weekly.mode = .hours
        try require(weekly.cadence(calendar: calendar) == .everyHours(1), "Switching to Interval starts at one hour")
    }

    static func lines() throws {
        let require = NativeTaskFixture.require
        let now = T.at(2026, 12, 9, 10, 0)
        let locale = Locale(identifier: "en_US")
        try require(T.plain(Sheet.ruleLine(.daily(minuteOfDay: 1410), now: now, calendar: calendar, locale: locale)) == "Daily at 11:30 PM", "A daily rule reads as one line")
        try require(Sheet.ruleLine(.everyHours(1), now: now, calendar: calendar, locale: locale) == "Hourly"
                    && Sheet.ruleLine(.everyHours(3), now: now, calendar: calendar, locale: locale) == "Every 3 hours", "An interval reads as one line")
        let once = T.at(2027, 2, 8, 10, 0)
        try require(Sheet.ruleLine(.once(once), now: now, calendar: calendar, locale: locale) == ScheduledList.when(once, once: true, now: now, calendar: calendar, locale: locale),
                    "A one-time rule reads the way the list shows it")
        try require(T.plain(Sheet.timeText(540, zone: T.chicago)) == "9:00 AM CT", "A time carries its zone the short way")
    }

    static func saving() throws {
        let require = NativeTaskFixture.require
        var loaded = NativeScheduleDraft()
        loaded.title = "Reef watch"
        loaded.instruction = "Check it."
        loaded.cadence = .daily(minuteOfDay: 475)
        try require(!Sheet.changed(loaded, from: loaded), "Save waits while nothing has changed")
        var edited = loaded
        edited.cadence = Sheet.Rule(loaded.cadence, calendar: calendar).cadence(calendar: calendar)
        try require(!Sheet.changed(edited, from: loaded), "Opening the rule and leaving it alone isn't a change")
        edited.title = "Reef watch, mornings"
        try require(Sheet.changed(edited, from: loaded), "A new name is a change")
        edited = loaded
        edited.instruction = "Check it twice."
        try require(Sheet.changed(edited, from: loaded), "A new prompt is a change")
        edited = loaded
        edited.cadence = .daily(minuteOfDay: 480)
        try require(Sheet.changed(edited, from: loaded), "A new time is a change")
        edited = loaded
        edited.owner = .dot
        try require(Sheet.changed(edited, from: loaded), "A new place for results is a change")
    }

    static func times() throws {
        let require = NativeTaskFixture.require
        let grid = Sheet.times(including: 540)
        try require(grid.count == 96 && grid.first == 0 && grid[1] == 15 && grid.last == 1425, "The time list steps by fifteen minutes")
        let odd = Sheet.times(including: 553)
        try require(odd.count == 97 && odd == odd.sorted() && odd.contains(553), "A time off the steps stays in the list in its place")
    }

    static func nextRuns() throws {
        let require = NativeTaskFixture.require
        let friday = T.at(2026, 12, 11, 10, 0)
        try require(NativeScheduleCadence.daily(minuteOfDay: 1410).nextRun(after: friday, previous: nil, timeZone: T.chicago) == T.at(2026, 12, 11, 23, 30), "Daily runs next at its time today")
        try require(NativeScheduleCadence.daily(minuteOfDay: 540).nextRun(after: friday, previous: nil, timeZone: T.chicago) == T.at(2026, 12, 12, 9, 0), "Daily runs tomorrow once today's time has passed")
        try require(NativeScheduleCadence.weekdays(minuteOfDay: 540).nextRun(after: friday, previous: nil, timeZone: T.chicago) == T.at(2026, 12, 14, 9, 0), "Weekdays skips the weekend")
        try require(NativeScheduleCadence.weekly(weekday: 2, minuteOfDay: 540).nextRun(after: friday, previous: nil, timeZone: T.chicago) == T.at(2026, 12, 14, 9, 0), "Weekly runs on its day")
        try require(NativeScheduleCadence.everyHours(3).nextRun(after: friday, previous: T.at(2026, 12, 11, 8, 30), timeZone: T.chicago) == T.at(2026, 12, 11, 11, 30), "Interval counts hours from the last run")
    }

    static func ending() throws {
        let require = NativeTaskFixture.require
        var daily = try NativeSchedule(owner: .conversation, workerType: NativeSchedule.companionWorkerType, title: "Reef watch", instruction: "Check it.",
                                       cadence: .daily(minuteOfDay: 540), timeZone: T.chicago, endsAt: T.at(2026, 12, 12, 0, 0))
        try require(daily.nextRun(after: T.at(2026, 12, 11, 10, 0), previous: nil) == T.at(2026, 12, 12, 9, 0), "A schedule still runs on its last day")
        try require(daily.nextRun(after: T.at(2026, 12, 12, 10, 0), previous: nil) == nil, "A schedule has no run after its last day")
        daily.advance(after: T.at(2026, 12, 12, 10, 0), from: T.at(2026, 12, 12, 9, 0))
        try require(!daily.enabled && daily.nextRunAt == nil, "After its last run a schedule with an end date stops")
        let hourly = try NativeSchedule(owner: .conversation, workerType: NativeSchedule.companionWorkerType, title: "Inbox", instruction: "Check it.",
                                        cadence: .everyHours(3), timeZone: T.chicago, endsAt: T.at(2026, 12, 12, 0, 0))
        try require(hourly.nextRun(after: T.at(2026, 12, 12, 20, 0), previous: T.at(2026, 12, 12, 20, 0)) == T.at(2026, 12, 12, 23, 0)
                    && hourly.nextRun(after: T.at(2026, 12, 12, 23, 0), previous: T.at(2026, 12, 12, 23, 0)) == nil, "An interval runs through the end of its last day")
        let never = try NativeSchedule(owner: .conversation, workerType: NativeSchedule.companionWorkerType, title: "Reef watch", instruction: "Check it.",
                                       cadence: .daily(minuteOfDay: 540), timeZone: T.chicago)
        try require(never.nextRun(after: T.at(2030, 1, 1, 10, 0), previous: nil) != nil, "With no end date a schedule keeps running")
        let once = try NativeSchedule(owner: .conversation, workerType: NativeSchedule.companionWorkerType, title: "Once", instruction: "Check it.",
                                      cadence: .once(T.at(2026, 12, 20, 9, 0)), timeZone: T.chicago, endsAt: T.at(2026, 12, 12, 0, 0))
        try require(once.endsAt == nil, "A one-time schedule keeps no end date")
        try require(Sheet.firstEnd(from: T.at(2026, 12, 9, 15, 0), calendar: calendar) == T.at(2027, 1, 9, 0, 0), "Choosing an end date starts one month out")
        var loaded = NativeScheduleDraft()
        loaded.title = "Reef watch"
        loaded.instruction = "Check it."
        var edited = loaded
        edited.endsAt = T.at(2027, 1, 9, 0, 0)
        try require(Sheet.changed(edited, from: loaded), "A new end date is a change")
    }

    static func store() async throws {
        let require = NativeTaskFixture.require
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try LocalChatRepository(url: directory.appendingPathComponent("chat.sqlite"))
        let config = NativeChatConfig(baseURL: URL(string: "https://fixture.invalid/v1")!, apiKey: nil, model: "fixture", chatTemplateKwargs: nil)
        let store = ChatStore(nativeConfig: config, nativeTransport: nil, repository: repository, nativeAssistantName: "Ada",
                              nativeSearchAvailable: { false }, artifactPersistenceEnabled: false)
        await store.connect()
        defer { store.stopNativeTaskRecovery() }
        var draft = NativeScheduleDraft()
        draft.title = "Reef watch"
        draft.instruction = "Check it."
        draft.cadence = .daily(minuteOfDay: 475)
        guard let made = store.createSchedule(draft), let saved = store.schedules.first(where: { $0.id == made.id }) else {
            throw NativeTaskFixture.Failure.assertion("The schedule saves: \(store.scheduleError ?? "")")
        }
        var unedited = NativeScheduleDraft(saved)
        unedited.cadence = Sheet.Rule(saved.cadence, calendar: calendar).cadence(calendar: calendar)
        store.updateSchedule(saved.id, with: unedited)
        try require(store.schedules.first { $0.id == saved.id } == saved, "Saving with nothing edited leaves the schedule as it was")
        var ending = NativeScheduleDraft(saved)
        let last = calendar.startOfDay(for: Date().addingTimeInterval(40 * 86_400))
        ending.endsAt = last
        store.updateSchedule(saved.id, with: ending)
        let kept = store.schedules.first { $0.id == saved.id }
        try require(kept?.endsAt == last && kept?.nextRunAt == saved.nextRunAt && kept?.enabled == true, "An end date is saved and the next run stays")
        let reopened = try NativeScheduleStore(database: repository.database).get(saved.id)
        try require(reopened?.endsAt == last, "The end date is still there when the store is read again")
        ending.endsAt = nil
        store.updateSchedule(saved.id, with: ending)
        try require(store.schedules.first { $0.id == saved.id }?.endsAt == nil, "Never clears the end date")
        store.setSchedule(saved.id, enabled: false)
        let paused = store.schedules.first { $0.id == saved.id }
        try require(paused?.enabled == false && paused?.nextRunAt == nil, "Pause stops the schedule and clears its next run")
        store.setSchedule(saved.id, enabled: true)
        let resumed = store.schedules.first { $0.id == saved.id }
        try require(resumed?.enabled == true && resumed?.nextRunAt != nil, "Resume gives it a next run again")
    }
}
