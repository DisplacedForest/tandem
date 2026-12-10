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
        try names()
        try nextRuns()
        try await naming()
        try await store()
        print("  schedule sheet OK (title and repeat names, every stored rule opens as its kind and comes back unchanged, the time text, Save waits for a change, the time list, next runs for each kind, the name a new one starts with, Pause, an unedited save)")
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = T.chicago
        return calendar
    }

    static func words() throws {
        let require = NativeTaskFixture.require
        try require(Sheet.title(new: false).hasPrefix("Edit ") && Sheet.title(new: true).hasPrefix("Schedule a ") && Sheet.title(new: false) != Sheet.title(new: true),
                    "The sheet is titled for editing and for a new one")
        try require(Sheet.Repeat.allCases.map(\.title) == ["Interval", "Daily", "Weekdays", "Weekly"], "The repeat names are in the reference's order")
        try require(Sheet.promptPlaceholder == "Instructions...", "An empty prompt box says what goes in it")
    }

    static func rules() throws {
        let require = NativeTaskFixture.require
        let once = T.at(2026, 12, 12, 16, 7).addingTimeInterval(13)
        let stored: [(NativeScheduleCadence, Sheet.Repeat)] = [
            (.everyHours(1), .hours), (.everyHours(6), .hours), (.daily(minuteOfDay: 1410), .daily), (.weekdays(minuteOfDay: 475), .weekdays),
            (.weekly(weekday: 6, minuteOfDay: 553), .weekly),
        ]
        for (cadence, kind) in stored {
            let rule = Sheet.Rule(cadence, calendar: calendar)
            try require(rule.repeats && rule.mode == kind, "\(cadence) opens as \(kind.title)")
            try require(rule.cadence() == cadence, "\(cadence) comes back unchanged when nothing was edited")
        }
        var moved = Sheet.Rule(.once(once), calendar: calendar)
        try require(!moved.repeats && moved.cadence() == .once(once), "A one-time schedule opens as not repeating and comes back unchanged")
        try require(moved.minute == 16 * 60 + 7, "A one-time rule opens with its own start time")
        moved.setStart(9 * 60 + 15, calendar: calendar)
        try require(moved.cadence() == .once(T.at(2026, 12, 12, 9, 15)), "A new start time keeps the day")
        moved.setDay(T.at(2027, 1, 9, 0, 0), calendar: calendar)
        try require(moved.cadence() == .once(T.at(2027, 1, 9, 9, 15)), "A new day keeps the start time")
        var weekly = Sheet.Rule(.daily(minuteOfDay: 540), calendar: calendar)
        weekly.mode = .weekly
        try require(weekly.cadence() == .weekly(weekday: 2, minuteOfDay: 540), "Switching to Weekly keeps the time and starts on Monday")
        weekly.mode = .hours
        try require(weekly.cadence() == .everyHours(1), "Switching to Interval starts at one hour")
    }

    static func lines() throws {
        let require = NativeTaskFixture.require
        try require(T.plain(Sheet.timeText(540, zone: T.chicago, on: nil)) == "9:00 AM CT", "A new schedule's time carries its zone the short way")
        try require(T.plain(Sheet.timeText(900, zone: T.chicago, on: T.at(2026, 12, 10, 15, 0))) == "3:00 PM CST", "A one-time schedule's time carries the zone as it is on that day")
    }

    static func saving() throws {
        let require = NativeTaskFixture.require
        var loaded = NativeScheduleDraft()
        loaded.title = "Reef watch"
        loaded.instruction = "Check it."
        loaded.cadence = .daily(minuteOfDay: 475)
        try require(!Sheet.changed(loaded, from: loaded), "Save waits while nothing has changed")
        var edited = loaded
        edited.cadence = Sheet.Rule(loaded.cadence, calendar: calendar).cadence()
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
        try require(!Sheet.allowsSave(new: false, current: loaded, loaded: loaded) && Sheet.allowsSave(new: false, current: edited, loaded: loaded), "Save waits for a change on an existing schedule")
        var fresh = NativeScheduleDraft()
        try require(!Sheet.allowsSave(new: true, current: fresh, loaded: fresh), "Create waits for instructions")
        fresh.instruction = "   \n"
        try require(!Sheet.allowsSave(new: true, current: fresh, loaded: NativeScheduleDraft()), "Blank instructions don't count")
        fresh.instruction = "Check the reef."
        try require(Sheet.allowsSave(new: true, current: fresh, loaded: NativeScheduleDraft()), "Create is ready once there are instructions")
        var single = loaded
        single.cadence = .once(T.at(2027, 1, 9, 9, 0))
        try require(Sheet.showsSwitch(new: false, loaded: single) && !Sheet.showsSwitch(new: false, loaded: loaded) && !Sheet.showsSwitch(new: true, loaded: single),
                    "The repeat switch shows only when editing a one-time schedule")
        let low = Sheet.placement(row: CGRect(x: 0, y: 300, width: 600, height: 47), count: 97, sheet: 442)
        try require(low.y >= 8 && low.y + ScheduleSheetDropdown.height(low.rows) <= 442 - 8 + 0.5 && low.rows >= 1, "A long menu on a short sheet stays inside the sheet")
        let roomy = Sheet.placement(row: CGRect(x: 0, y: 100, width: 600, height: 47), count: 4, sheet: 600)
        try require(roomy.y == 148.5 && roomy.rows == 4, "A menu with room opens right under its row")
    }

    static func names() throws {
        let require = NativeTaskFixture.require
        try require(Sheet.name(from: "Throwaway test, safe to delete. Reply with the single word hello.") == "Throwaway test, safe to delete. Reply with the single word hello.",
                    "A new schedule starts out named by its instructions")
        try require(Sheet.name(from: "\n  Check the reef.  \nThen the sump.") == "Check the reef.", "Only the first line names it")
        try require(Sheet.name(from: String(repeating: "a", count: 300)).count == 120, "A long first line is cut to what a name can hold")
        try require(Sheet.name(from: String(repeating: "a", count: 119) + " tail") == String(repeating: "a", count: 119), "A cut that lands on a space leaves no space at the end")
        let flags = String(repeating: "\u{1F1FA}\u{1F1F8}", count: 80)
        try require(Sheet.name(from: flags).unicodeScalars.count == 120 && Sheet.name(from: flags).count == 60, "A cut never splits one character in two")
        try require(Sheet.name(from: "  \n \n") == "", "Instructions with nothing in them give no name")
        try require(Sheet.promptHeight("Short.") == 122 && Sheet.promptHeight(String(repeating: "Check the reef and the sump. ", count: 60)) == 174,
                    "The prompt box is as tall as the reference for short text and stops growing at the reference's tall one")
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

    static func naming() async throws {
        let require = NativeTaskFixture.require
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try LocalChatRepository(url: directory.appendingPathComponent("chat.sqlite"))
        let transport = ConversationTitleStubTransport(.reply("Reply with hello"))
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository, nativeAssistantName: "Ada",
                              nativeSearchAvailable: { false }, artifactPersistenceEnabled: false)
        await store.connect()
        defer { store.stopNativeTaskRecovery() }
        store.generatesConversationTitles = true
        func draft(_ instruction: String, names: Bool) -> NativeScheduleDraft {
            var draft = NativeScheduleDraft()
            draft.instruction = instruction
            draft.title = Sheet.name(from: instruction)
            draft.namesItself = names
            return draft
        }
        func title(_ id: String) -> String? { store.schedules.first { $0.id == id }?.title }
        guard let made = store.createSchedule(draft("Throwaway test, safe to delete. Reply with the single word hello.", names: true)) else {
            throw NativeTaskFixture.Failure.assertion("The schedule saves: \(store.scheduleError ?? "")")
        }
        try require(made.title == "Throwaway test, safe to delete. Reply with the single word hello.", "A new schedule starts out named by its instructions")
        for _ in 0..<400 where title(made.id) != "Reply with hello" { try await Task.sleep(for: .milliseconds(5)) }
        try require(title(made.id) == "Reply with hello", "Then it gets a short written name")
        guard let chosen = store.createSchedule(draft("Water the plants", names: false)) else {
            throw NativeTaskFixture.Failure.assertion("The schedule saves: \(store.scheduleError ?? "")")
        }
        try await Task.sleep(for: .milliseconds(120))
        try require(title(chosen.id) == "Water the plants", "A schedule that came with its name keeps it")
        store.generatesConversationTitles = false
        guard let plain = store.createSchedule(draft("Check the sump level.", names: true)) else {
            throw NativeTaskFixture.Failure.assertion("The schedule saves: \(store.scheduleError ?? "")")
        }
        try await Task.sleep(for: .milliseconds(120))
        try require(title(plain.id) == "Check the sump level.", "With written names off the first line stays")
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
        unedited.cadence = Sheet.Rule(saved.cadence, calendar: calendar).cadence()
        store.updateSchedule(saved.id, with: unedited)
        var after = store.schedules.first { $0.id == saved.id }
        after?.updatedAt = saved.updatedAt
        try require(after == saved, "Saving with nothing edited leaves the schedule as it was")
        store.setSchedule(saved.id, enabled: false)
        let paused = store.schedules.first { $0.id == saved.id }
        try require(paused?.enabled == false && paused?.nextRunAt == nil, "Pause stops the schedule and clears its next run")
        store.setSchedule(saved.id, enabled: true)
        let resumed = store.schedules.first { $0.id == saved.id }
        try require(resumed?.enabled == true && resumed?.nextRunAt != nil, "Resume gives it a next run again")
    }
}
