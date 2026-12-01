import Foundation

@MainActor
enum ScheduledRunTimeSelftest {
    static let chicago = TimeZone(identifier: "America/Chicago")!
    static let us = Locale(identifier: "en_US")
    static let gb = Locale(identifier: "en_GB")

    static func run() throws {
        try phrases()
        try dayBoundary()
        try runList()
        try lookup()
    }

    static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    static func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, in zone: TimeZone = chicago) -> Date {
        calendar(zone).date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    static func phrases() throws {
        let require = NativeTaskFixture.require
        let now = at(2026, 11, 30, 12, 0)
        let cases: [(Date, String, String)] = [
            (at(2026, 11, 30, 5, 0), "Ran today at 5:00 AM", "Ran today at 05:00"),
            (at(2026, 11, 29, 17, 5), "Ran yesterday at 5:05 PM", "Ran yesterday at 17:05"),
            (at(2026, 11, 21, 5, 0), "Ran Saturday, November 21 at 5:00 AM", "Ran Saturday 21 November at 05:00"),
            (at(2025, 11, 21, 5, 0), "Ran Friday, November 21, 2025 at 5:00 AM", "Ran Friday, 21 November 2025 at 05:00"),
        ]
        for (date, american, british) in cases {
            let shownUS = plain(NativeScheduleClock.ranLine(date, now: now, calendar: calendar(chicago), locale: us))
            let shownGB = plain(NativeScheduleClock.ranLine(date, now: now, calendar: calendar(chicago), locale: gb))
            try require(shownUS == american, "12 hour line reads \(american), got \(shownUS)")
            try require(shownGB == british, "24 hour line reads \(british), got \(shownGB)")
        }
    }

    static func dayBoundary() throws {
        let require = NativeTaskFixture.require
        let late = at(2026, 11, 29, 23, 30)
        let now = at(2026, 11, 30, 0, 15)
        let local = plain(NativeScheduleClock.ran(late, now: now, calendar: calendar(chicago), locale: us))
        try require(local == "yesterday at 11:30 PM", "A late run is yesterday in its own zone, got \(local)")
        let utc = plain(NativeScheduleClock.ran(late, now: now, calendar: calendar(TimeZone(identifier: "UTC")!), locale: us))
        try require(utc == "today at 5:30 AM", "The same moment is today in UTC, got \(utc)")
        let tokyo = plain(NativeScheduleClock.ran(late, now: now, calendar: calendar(TimeZone(identifier: "Asia/Tokyo")!), locale: gb))
        try require(tokyo == "today at 14:30", "The same moment is today in Tokyo, got \(tokyo)")
    }

    static func runList() throws {
        let require = NativeTaskFixture.require
        let now = at(2026, 11, 30, 12, 0)
        let start = at(2026, 11, 30, 5, 0)
        let finished = NativeScheduleRun(scheduleID: "water", scheduledFor: start, startedAt: start,
                                         finishedAt: start.addingTimeInterval(47 * 60), outcome: .completed)
        let shown = plain(NativeScheduleClock.runLine("Finished", run: finished, now: now, calendar: calendar(chicago), locale: us))
        try require(shown == "Finished, today at 5:00 AM", "A finished run shows when it started, got \(shown)")
        let missed = NativeScheduleRun(scheduleID: "water", scheduledFor: at(2026, 11, 29, 5, 0), finishedAt: now, outcome: .missed)
        let missedLine = plain(NativeScheduleClock.runLine("Missed", run: missed, now: now, calendar: calendar(chicago), locale: gb))
        try require(missedLine == "Missed, yesterday at 05:00", "A missed run keeps its due time, got \(missedLine)")
        let older = NativeScheduleRun(scheduleID: "water", scheduledFor: at(2026, 11, 21, 5, 0), startedAt: at(2026, 11, 21, 5, 2),
                                      finishedAt: at(2026, 11, 21, 6, 0), outcome: .failed)
        let olderLine = plain(NativeScheduleClock.runLine("Couldn't finish", run: older, now: now, calendar: calendar(chicago), locale: us))
        try require(olderLine == "Couldn't finish, Saturday, November 21 at 5:02 AM", "An older run names its day, got \(olderLine)")
        let unrecorded = NativeScheduleRun(scheduleID: "water", scheduledFor: start, finishedAt: start.addingTimeInterval(47 * 60), outcome: .completed)
        let bare = NativeScheduleClock.runLine("Finished", run: unrecorded, now: now, calendar: calendar(chicago), locale: us)
        try require(bare == "Finished", "A run with no recorded start shows no time in the list, got \(bare)")
        let away = plain(NativeScheduleClock.runLine("Finished", run: finished, now: now, calendar: calendar(TimeZone(identifier: "Asia/Tokyo")!), locale: gb))
        let line = plain(NativeScheduleClock.ranLine(start, now: now, calendar: calendar(TimeZone(identifier: "Asia/Tokyo")!), locale: gb))
        try require(away == "Finished, yesterday at 20:00" && line == "Ran yesterday at 20:00", "The list and the conversation agree in one zone, got \(away) and \(line)")
    }

    static func lookup() throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let scheduleStore = NativeScheduleStore(database: repository.database)
        let start = at(2026, 11, 30, 5, 0)
        let schedule = try NativeSchedule(id: "water", owner: .conversation, workerType: "research", title: "Tap water check",
                                          instruction: "Check the water district's notices before I top off the aquarium.",
                                          cadence: .daily(minuteOfDay: 5 * 60), timeZone: chicago, nextRunAt: start.addingTimeInterval(86400))
        try scheduleStore.save(schedule)
        let reference = UUID()
        let unstarted = UUID()
        try scheduleStore.saveRun(NativeScheduleRun(scheduleID: schedule.id, scheduledFor: start, startedAt: start,
                                                    finishedAt: start.addingTimeInterval(6 * 3600), outcome: .completed,
                                                    conversationID: "water-chat", taskReferenceID: reference.uuidString))
        try scheduleStore.saveRun(NativeScheduleRun(scheduleID: schedule.id, scheduledFor: start.addingTimeInterval(-86400),
                                                    outcome: .couldNotStart, taskReferenceID: unstarted.uuidString))
        let conversation = Conversation(id: "water-chat", title: schedule.title, messages: [], updatedAt: start)
        try repository.saveConversation(conversation)
        var result = Message(role: .assistant, text: "No changes this morning.", createdAt: start.addingTimeInterval(6 * 3600))
        result.contentType = .deliveredResult
        result.delivery = NativeDeliveredMessage(referenceID: reference.uuidString, kind: NativeDeliveredMessage.result,
                                                 title: schedule.title, finished: true)
        let note = NativeTaskDelivery.lineMessage(referenceID: reference, text: "Still reading the notices page.", now: start.addingTimeInterval(600))
        try repository.saveMessage(note, conversationID: conversation.id, ordinal: 0)
        try repository.saveMessage(result, conversationID: conversation.id, ordinal: 1)
        let saved = try repository.messages(conversationID: conversation.id)
        let store = ChatStore()
        store.nativeScheduleStore = scheduleStore
        store.reloadSchedules()
        try require(store.scheduleRunStart(reference.uuidString) == start, "A run resolves to its start by stored id")
        try require(store.scheduleRunStart(reference.uuidString.lowercased()) == start, "A run resolves to its start in either casing")
        guard let loaded = saved.first(where: { $0.id == result.id }), let loadedNote = saved.first(where: { $0.id == note.id }) else {
            throw NativeTaskFixture.Failure.assertion("Saved messages reload")
        }
        try require(store.scheduledResultStart(loaded) == start, "A result saved hours later shows when its run started")
        try require(store.scheduledResultStart(loadedNote) == nil, "A progress note shows no run time")
        try require(store.scheduleRunStart(unstarted.uuidString) == nil, "A run with no start shows nothing")
        try require(store.scheduleRunStart(UUID().uuidString) == nil, "An id with no run shows nothing")
        var unscheduled = Message(role: .assistant, text: "Here you go.", createdAt: start)
        unscheduled.delivery = NativeDeliveredMessage(referenceID: UUID().uuidString, kind: NativeDeliveredMessage.result, title: "", finished: true)
        try require(store.scheduledResultStart(unscheduled) == nil, "A result from no schedule shows nothing")
        let later = start.addingTimeInterval(86400)
        let fresh = UUID()
        try require(store.scheduleRunStart(fresh.uuidString) == nil, "A run not yet bound shows nothing")
        try scheduleStore.saveRun(NativeScheduleRun(scheduleID: schedule.id, scheduledFor: later, startedAt: later, outcome: .running,
                                                    taskReferenceID: fresh.uuidString))
        store.reloadSchedules()
        try require(store.scheduleRunStart(fresh.uuidString.lowercased()) == later, "A newly started run appears after a reload")
    }
}
