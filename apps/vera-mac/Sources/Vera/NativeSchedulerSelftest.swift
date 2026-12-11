import Foundation
import GRDB

final class NativeSchedulerClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) { current = start }

    var now: Date {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        current = current.addingTimeInterval(seconds)
    }

    func set(_ date: Date) {
        lock.lock(); defer { lock.unlock() }
        current = date
    }
}

final class NativeSchedulerFireLog: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var fired: [(schedule: String, scheduledFor: Date)] = []
    private(set) var origins: [NativeRunOrigin?] = []
    private(set) var manual: [Bool] = []
    private(set) var opening: [Bool] = []
    var result: NativeScheduleFireResult = .started(taskReferenceID: "reference-1")
    var status: NativeScheduleTaskStatus = .active
    var overrides: [String: NativeScheduleTaskStatus] = [:]
    var endedAt: Date?

    func record(_ schedule: NativeSchedule, _ run: NativeScheduleRun) -> NativeScheduleFireResult {
        lock.lock(); defer { lock.unlock() }
        fired.append((schedule.id, run.scheduledFor))
        origins.append(Self.origin(schedule))
        manual.append(run.manual)
        opening.append(run.opening)
        return result
    }

    static func origin(_ schedule: NativeSchedule) -> NativeRunOrigin? {
        guard let request = try? schedule.taskRequest(),
              let payload = try? JSONEncoder().encode(NativeResearchTaskPayload(request: request)),
              (try? JSONDecoder().decode(NativeResearchTaskPayload.self, from: payload))?.scheduleID == schedule.id else { return nil }
        return NativeRunOrigin(payload: payload)
    }

    func link(_ run: NativeScheduleRun) -> NativeScheduleTaskLink? {
        lock.lock(); defer { lock.unlock() }
        guard let id = run.taskReferenceID ?? (run.messageID == "recovered" ? "reference-recovered" : nil) else { return nil }
        return NativeScheduleTaskLink(referenceID: id, status: overrides[id] ?? status, endedAt: endedAt)
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return fired.count
    }
}

@MainActor
extension SelfTest {
    static func runNativeScheduler() async throws {
        let require = NativeTaskFixture.require
        let zone = TimeZone(identifier: "America/Chicago")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let monday = calendar.date(from: DateComponents(year: 2026, month: 10, day: 19, hour: 6, minute: 30))!
        try require(calendar.component(.weekday, from: monday) == 2, "The fixture anchor is a Monday")

        let daily = NativeScheduleCadence.daily(minuteOfDay: 7 * 60)
        let dailyNext = daily.nextRun(after: monday, previous: nil, timeZone: zone)!
        try require(calendar.dateComponents([.day, .hour, .minute], from: dailyNext) == DateComponents(day: 19, hour: 7, minute: 0), "Daily fires later the same day when the time is ahead")
        let dailyAfter = daily.nextRun(after: dailyNext, previous: dailyNext, timeZone: zone)!
        try require(calendar.component(.day, from: dailyAfter) == 20, "Daily advances to tomorrow after firing")
        let friday = calendar.date(from: DateComponents(year: 2026, month: 10, day: 23, hour: 9, minute: 0))!
        let weekdays = NativeScheduleCadence.weekdays(minuteOfDay: 8 * 60)
        let weekdayNext = weekdays.nextRun(after: friday, previous: nil, timeZone: zone)!
        try require(calendar.component(.weekday, from: weekdayNext) == 2 && calendar.component(.day, from: weekdayNext) == 26, "Weekdays skip the weekend")
        let weekly = NativeScheduleCadence.weekly(weekday: 4, minuteOfDay: 15 * 60 + 30)
        let weeklyNext = weekly.nextRun(after: monday, previous: nil, timeZone: zone)!
        try require(calendar.component(.weekday, from: weeklyNext) == 4 && calendar.component(.hour, from: weeklyNext) == 15, "Weekly lands on the chosen day and time")
        let hourly = NativeScheduleCadence.everyHours(6)
        let anchor = monday.addingTimeInterval(-20 * 3600)
        let hourlyNext = hourly.nextRun(after: monday, previous: anchor, timeZone: zone)!
        try require(hourlyNext == anchor.addingTimeInterval(24 * 3600), "Every N hours keeps its phase and lands strictly ahead of now")
        try require(NativeScheduleCadence.once(monday).nextRun(after: monday, previous: nil, timeZone: zone) == nil, "A passed one-time cadence has no next run")
        let utc = TimeZone(identifier: "UTC")!
        let utcNext = daily.nextRun(after: monday, previous: nil, timeZone: utc)!
        try require(utcNext != dailyNext && Calendar(identifier: .gregorian).dateComponents(in: utc, from: utcNext).hour == 7, "The recorded time zone drives the clock time")

        let summaries = [daily.summary(timeZone: zone), weekdays.summary(timeZone: zone), weekly.summary(timeZone: zone),
                         hourly.summary(timeZone: zone), NativeScheduleCadence.everyHours(1).summary(timeZone: zone),
                         NativeScheduleCadence.once(monday).summary(timeZone: zone)]
        try require(summaries[0].hasPrefix("Every day at ") && summaries[1].hasPrefix("Weekdays at ") && summaries[2].hasPrefix("Every Wednesday at ")
                    && summaries[3] == "Every 6 hours" && summaries[4] == "Every hour" && summaries[5].hasPrefix("Once on Oct 19 at "),
                    "Cadence summaries are plain words: \(summaries)")
        try require(summaries.allSatisfy { !$0.contains("*") && !$0.contains("/") }, "No cron characters in any summary")
        let encoded = try JSONEncoder().encode(weekly)
        try require(try JSONDecoder().decode(NativeScheduleCadence.self, from: encoded) == weekly, "Cadence round-trips through JSON")
        do {
            _ = try NativeSchedule(owner: .dot, workerType: "research", title: "x", instruction: "y", cadence: .everyHours(0), timeZone: zone)
            throw NativeTaskFixture.Failure.assertion("Zero-hour cadence must be rejected")
        } catch is NativeScheduleError {}
        do {
            _ = try NativeSchedule(owner: .dot, workerType: "voice", title: "x", instruction: "y", cadence: daily, timeZone: zone)
            throw NativeTaskFixture.Failure.assertion("Unknown worker types must be rejected")
        } catch is NativeScheduleError {}

        let repository = try LocalChatRepository(inMemory: true)
        let store = NativeScheduleStore(database: repository.database)
        let clock = NativeSchedulerClock(monday)
        let log = NativeSchedulerFireLog()
        let scheduler = NativeScheduler(store: store, now: { clock.now }, grace: 300, downtime: 60, catchUp: 0,
                                        lookup: { run in log.link(run) },
                                        fire: { schedule, run, bind in
                                            await bind("conversation", "message")
                                            return log.record(schedule, run)
                                        })
        var schedule = try NativeSchedule(owner: .conversation, workerType: "research", title: "Morning check",
                                          instruction: "Look into the fictional moon", cadence: daily, timeZone: zone, createdAt: monday)
        schedule.advance(after: monday, from: nil)
        try store.save(schedule)
        try require(try store.get(schedule.id)?.nextRunAt == dailyNext, "The saved schedule keeps its next run")

        try require(await scheduler.tick() == false && log.count == 0, "Nothing fires before its time")
        clock.set(dailyNext.addingTimeInterval(-20))
        _ = await scheduler.tick()
        clock.set(dailyNext.addingTimeInterval(40))
        try? store.recordHeartbeat(clock.now)
        clock.set(dailyNext.addingTimeInterval(90))
        async let first: Bool = scheduler.tick()
        async let second: Bool = scheduler.tick()
        _ = await (first, second)
        try require(log.count == 1 && log.fired[0].scheduledFor == dailyNext, "A due schedule fires exactly once under concurrent ticks")
        var runs = try store.runs(scheduleID: schedule.id)
        try require(runs.count == 1 && runs[0].outcome == .running && runs[0].taskReferenceID == "reference-1" && runs[0].messageID == "message"
                    && runs[0].detail.contains("1 minute"),
                    "The run is recorded as running, bound to its chat and task, and says it started a minute late")
        var saved = try store.get(schedule.id)!
        try require(saved.nextRunAt == dailyAfter && saved.lastOutcome == .running && saved.lastRunAt == dailyNext, "The schedule advanced to tomorrow and remembers the run")
        clock.advance(60)
        _ = await scheduler.tick()
        try require(try store.runs(scheduleID: schedule.id)[0].outcome == .running, "An active task keeps the run open")
        log.status = .completed
        _ = await scheduler.tick()
        runs = try store.runs(scheduleID: schedule.id)
        try require(runs[0].outcome == .completed && runs[0].finishedAt == clock.now, "A completed task settles the run as finished")
        try require(try store.get(schedule.id)?.lastOutcome == .completed, "The schedule shows the settled outcome")

        clock.set(dailyAfter.addingTimeInterval(3 * 3600))
        _ = await scheduler.tick()
        runs = try store.runs(scheduleID: schedule.id)
        try require(log.count == 1, "A run whose time passed beyond the grace window never fires")
        try require(runs.count == 2 && runs[0].outcome == .missed && runs[0].scheduledFor == dailyAfter && runs[0].detail == NativeScheduler.missedNote,
                    "The missed run records the scheduled time and says why")
        saved = try store.get(schedule.id)!
        try require(saved.nextRunAt == daily.nextRun(after: clock.now, previous: nil, timeZone: zone) && saved.enabled, "The next run proceeds normally after a miss")

        let third = saved.nextRunAt!
        log.status = .active
        clock.set(third.addingTimeInterval(-10))
        _ = await scheduler.tick()
        clock.set(third.addingTimeInterval(10))
        _ = await scheduler.tick()
        let againRuns = try store.runs(scheduleID: schedule.id)
        try require(log.count == 2 && againRuns[0].outcome == .running, "The schedule fires again on time")
        let fourth = try store.get(schedule.id)!.nextRunAt!
        clock.set(fourth.addingTimeInterval(-10))
        _ = await scheduler.tick()
        clock.set(fourth.addingTimeInterval(10))
        _ = await scheduler.tick()
        runs = try store.runs(scheduleID: schedule.id)
        try require(log.count == 2 && runs[0].outcome == .skipped && runs[0].detail.contains("still going"), "A still-running task makes the next occurrence skip instead of overlapping")
        log.status = .stopped
        _ = await scheduler.tick()
        let settled = try store.runs(scheduleID: schedule.id)
        try require(settled.first(where: { $0.scheduledFor == third })?.outcome == .stopped, "A canceled task settles as stopped")

        var paused = try store.get(schedule.id)!
        paused.enabled = false
        paused.nextRunAt = nil
        try store.save(paused)
        clock.advance(48 * 3600)
        _ = await scheduler.tick()
        let pausedRuns = try store.runs(scheduleID: schedule.id)
        try require(log.count == 2 && pausedRuns.count == 4, "A disabled schedule never fires and keeps its history")
        try require(await scheduler.runNow(schedule.id) != nil && log.count == 3, "Run now fires a paused schedule on request")
        try require(log.manual == [false, false, true], "Only the run started from Run now is manual: \(log.manual)")
        try require(log.opening == [false, false, false], "Run now isn't the opening run: \(log.opening)")
        try require(log.origins.count == 3 && log.origins.allSatisfy { $0?.scheduleID == schedule.id && $0?.unattended == true },
                    "A timed run and Run now both start work that carries the schedule and is held to read-only")
        for worker in ["research", "document", "companion"] {
            let kind = try NativeSchedule(owner: .conversation, workerType: worker, title: "Evening check",
                                          instruction: "Look into the fictional moon", cadence: daily, timeZone: zone, createdAt: monday)
            let origin = NativeSchedulerFireLog.origin(kind)
            try require(origin?.scheduleID == kind.id && origin?.unattended == true
                            && (worker != "companion" || origin?.mode == "scheduled"),
                        "A scheduled \(worker) task carries its schedule in the task it starts")
        }
        let started = try NativeResearchTaskRequest(objective: "Look into the fictional moon", deliverables: ["A summary"])
        let startedPayload = try JSONEncoder().encode(NativeResearchTaskPayload(request: started))
        try require(NativeRunOrigin(payload: startedPayload) == .attended && !String(decoding: startedPayload, as: UTF8.self).contains("schedule_id"),
                    "Work the person started carries no schedule")
        try require(await scheduler.runNow(schedule.id) == nil, "Run now refuses while a run is still going")

        log.result = .failed("No model is set up.")
        log.status = .completed
        _ = await scheduler.tick()
        var once = try NativeSchedule(owner: .dot, workerType: "document", title: "One report", instruction: "Write it",
                                      cadence: .once(clock.now.addingTimeInterval(600)), timeZone: zone)
        once.advance(after: clock.now, from: nil)
        try store.save(once)
        clock.advance(590)
        _ = await scheduler.tick()
        clock.advance(30)
        _ = await scheduler.tick()
        let onceRuns = try store.runs(scheduleID: once.id)
        try require(onceRuns.count == 1 && onceRuns[0].outcome == .couldNotStart && onceRuns[0].detail == "No model is set up.", "A refused start is recorded with its reason")
        let onceSaved = try store.get(once.id)!
        try require(onceSaved.enabled == false && onceSaved.nextRunAt == nil, "A one-time schedule turns itself off after its time")

        log.result = .started(taskReferenceID: "reference-2")
        var quiet = try NativeSchedule(owner: .conversation, workerType: "research", title: "Quiet", instruction: "Check", cadence: daily, timeZone: zone)
        quiet.advance(after: clock.now, from: nil)
        try store.save(quiet)
        let quietFirst = quiet.nextRunAt!
        clock.set(quietFirst.addingTimeInterval(-120))
        _ = await scheduler.tick()
        clock.set(quietFirst.addingTimeInterval(120))
        _ = await scheduler.tick()
        var quietRuns = try store.runs(scheduleID: quiet.id)
        try require(quietRuns.count == 1 && quietRuns[0].outcome == .missed && quietRuns[0].scheduledFor == quietFirst,
                    "A time that passed while the scheduler was not ticking is missed even inside the grace window")
        log.status = .completed
        let quietSecond = try store.get(quiet.id)!.nextRunAt!
        clock.set(quietSecond.addingTimeInterval(-20))
        _ = await scheduler.tick()
        clock.set(quietSecond.addingTimeInterval(40))
        _ = await scheduler.tick()
        quietRuns = try store.runs(scheduleID: quiet.id)
        try require(quietRuns.count == 2 && quietRuns[0].scheduledFor == quietSecond && quietRuns[0].outcome != .missed,
                    "Ordinary polling delay still fires on time")
        _ = await scheduler.tick()
        let quietThird = try store.get(quiet.id)!.nextRunAt!
        clock.set(quietThird.addingTimeInterval(3 * 86400 + 600))
        _ = await scheduler.tick()
        quietRuns = try store.runs(scheduleID: quiet.id)
        let missedDays = quietRuns.filter { $0.outcome == .missed && $0.scheduledFor >= quietThird }
        try require(missedDays.count == 4 && Set(missedDays.map(\.scheduledFor)).count == 4, "Every missed occurrence across a long absence is recorded")
        let afterAbsence = try store.get(quiet.id)!
        try require(afterAbsence.nextRunAt! > clock.now && afterAbsence.enabled, "The schedule continues after a long absence")

        let interrupted = NativeScheduleRun(scheduleID: quiet.id, scheduledFor: clock.now, startedAt: clock.now, outcome: .running,
                                            conversationID: "conversation", messageID: "recovered")
        try store.saveRun(interrupted)
        log.status = .active
        _ = await scheduler.tick()
        try require(try store.run(interrupted.id)?.taskReferenceID == "reference-recovered", "A run interrupted during handoff relinks to its task by message")
        let lost = NativeScheduleRun(scheduleID: quiet.id, scheduledFor: clock.now, startedAt: clock.now, outcome: .running,
                                     conversationID: "conversation", messageID: "never-submitted")
        try store.saveRun(lost)
        _ = await scheduler.tick()
        let lostSaved = try store.run(lost.id)!
        try require(lostSaved.outcome == .couldNotStart && lostSaved.detail.contains("closed before"), "A run that never reached the engine says so")
        let claimedOnly = NativeScheduleRun(scheduleID: quiet.id, scheduledFor: clock.now, startedAt: clock.now, outcome: .running)
        try store.saveRun(claimedOnly)
        _ = await scheduler.tick()
        let claimedSaved = try store.run(claimedOnly.id)!
        try require(claimedSaved.outcome == .couldNotStart && claimedSaved.detail.contains("never got started"), "A claimed occurrence that never fired keeps a truthful record")
        try require(try store.heartbeat() == clock.now, "The heartbeat is recorded once the tick has classified its occurrences")
        log.status = .completed
        _ = await scheduler.tick()
        try require(try store.run(interrupted.id)?.outcome == .completed, "The relinked run settles from its task")

        try store.delete(schedule.id)
        let gone = try store.get(schedule.id)
        let goneRuns = try store.runs(scheduleID: schedule.id)
        try require(gone == nil && goneRuns.isEmpty, "Deleting a schedule removes its history")
        try await runWaitingRuns(zone: zone, start: monday, cadence: daily)
        try runOpenRunWindow(zone: zone, start: monday, cadence: daily)
        try await runNativeSchedulerCatchUp()
        print("  native scheduler OK (cadence math, time zones, plain summaries, claim, single fire, late note, settle, missed, downtime, long absence, skip, disable, run now, schedule identity on fired and run now work, refused start, once, relink, waiting, picked up again, waiting does not skip, blocked, run now while waiting, open runs outside the window, claim a check-in once)")
    }

    private static func reachNextRun(_ store: NativeScheduleStore, _ clock: NativeSchedulerClock, _ scheduler: NativeScheduler, _ id: String) async throws {
        let next = try store.get(id)!.nextRunAt!
        clock.set(next.addingTimeInterval(-10))
        _ = await scheduler.tick()
        clock.set(next.addingTimeInterval(10))
        _ = await scheduler.tick()
    }

    private static func runWaitingRuns(zone: TimeZone, start: Date, cadence: NativeScheduleCadence) async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let store = NativeScheduleStore(database: repository.database)
        let clock = NativeSchedulerClock(start)
        let log = NativeSchedulerFireLog()
        let scheduler = NativeScheduler(store: store, now: { clock.now }, grace: 300, downtime: 60,
                                        lookup: { run in log.link(run) },
                                        fire: { schedule, run, bind in
                                            await bind("conversation", "message")
                                            return log.record(schedule, run)
                                        })
        var schedule = try NativeSchedule(owner: .conversation, workerType: "research", title: "Evening check",
                                          instruction: "Look into the fictional moon", cadence: cadence, timeZone: zone, createdAt: start)
        schedule.advance(after: start, from: nil)
        try store.save(schedule)

        try await reachNextRun(store, clock, scheduler, schedule.id)
        let first = try store.runs(scheduleID: schedule.id)
        try require(log.count == 1 && first.count == 1 && first[0].outcome == .running, "The waiting fixture starts a run")
        let firstID = first[0].id
        let prompt = "Retry this step?"
        log.status = .waiting(prompt)
        try require(await scheduler.tick(), "A task waiting on a decision changes its run")
        let waiting = try store.run(firstID)!
        try require(waiting.outcome == .waiting && waiting.detail == prompt && waiting.finishedAt == nil, "The run waits with the question and stays open")
        try require(try store.get(schedule.id)?.lastOutcome == .waiting, "The schedule shows the run is waiting")
        let repeated = await scheduler.tick()
        try require(repeated == false && (try store.run(firstID)) == waiting, "The same question changes nothing on the next tick")

        log.status = .active
        _ = await scheduler.tick()
        let resumed = try store.run(firstID)!
        try require(resumed.outcome == .running && resumed.detail == "Picked up again." && resumed.finishedAt == nil, "An answered question puts the run back to running")
        log.status = .waiting(prompt)
        _ = await scheduler.tick()
        try require(try store.run(firstID)?.outcome == .waiting, "The run can wait again")
        log.status = .completed
        _ = await scheduler.tick()
        let finished = try store.run(firstID)!
        try require(finished.outcome == .completed && finished.finishedAt == clock.now, "A waited run finishes when its task completes")

        log.result = .started(taskReferenceID: "reference-2")
        try await reachNextRun(store, clock, scheduler, schedule.id)
        log.status = .waiting(prompt)
        _ = await scheduler.tick()
        let parked = try store.runs(scheduleID: schedule.id).first { $0.taskReferenceID == "reference-2" }!
        try require(parked.outcome == .waiting, "The second run is waiting for an answer")
        log.result = .started(taskReferenceID: "reference-3")
        try await reachNextRun(store, clock, scheduler, schedule.id)
        let afterWait = try store.runs(scheduleID: schedule.id)
        let fresh = afterWait.first { $0.taskReferenceID == "reference-3" }
        try require(log.count == 3 && fresh?.outcome == .running && !afterWait.contains { $0.outcome == .skipped },
                    "A waiting run does not block the next occurrence")
        try require(try store.run(parked.id)?.outcome == .waiting, "The waiting run stays open beside the new one")

        try require(await scheduler.runNow(schedule.id) == nil && log.count == 3, "Run now refuses while a run is running")
        log.overrides["reference-3"] = .completed
        _ = await scheduler.tick()
        try require(try store.run(fresh!.id)?.outcome == .completed, "The new run finishes on its own")
        log.result = .started(taskReferenceID: "reference-4")
        let manual = await scheduler.runNow(schedule.id)
        try require(manual != nil && log.count == 4, "Run now is allowed while the only open run is waiting")

        let blockedNote = "Open Tandem with the saved model profile so this run can continue."
        log.overrides["reference-4"] = .blocked(blockedNote)
        _ = await scheduler.tick()
        let blocked = try store.run(manual!.id)!
        try require(blocked.outcome == .blocked && blocked.detail == blockedNote && blocked.finishedAt == nil, "A blocked task leaves the run open with what to do")
        log.overrides["reference-4"] = .failed
        _ = await scheduler.tick()
        let failed = try store.run(manual!.id)!
        try require(failed.outcome == .failed && failed.finishedAt == clock.now, "A blocked run settles as failed when its task fails")
    }

    private static func runOpenRunWindow(zone: TimeZone, start: Date, cadence: NativeScheduleCadence) throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let store = NativeScheduleStore(database: repository.database)
        let busy = try NativeSchedule(owner: .conversation, workerType: "research", title: "Busy check",
                                      instruction: "Look into the fictional moon", cadence: cadence, timeZone: zone, createdAt: start)
        let settled = try NativeSchedule(owner: .conversation, workerType: "research", title: "Settled check",
                                         instruction: "Look into the fictional moon", cadence: cadence, timeZone: zone, createdAt: start)
        try store.save(busy)
        try store.save(settled)
        for index in 0..<60 {
            let when = start.addingTimeInterval(Double(index) * 3600)
            try store.saveRun(NativeScheduleRun(scheduleID: busy.id, scheduledFor: when, startedAt: when, outcome: .waiting, detail: "Retry this step?"))
            try store.saveRun(NativeScheduleRun(scheduleID: settled.id, scheduledFor: when, startedAt: when, finishedAt: when, outcome: .completed))
        }
        for index in 0..<5 {
            let when = start.addingTimeInterval(Double(60 + index) * 3600)
            try store.saveRun(NativeScheduleRun(scheduleID: busy.id, scheduledFor: when, startedAt: when, finishedAt: when, outcome: .completed))
        }
        let busyRuns = try store.runs(scheduleID: busy.id)
        try require(busyRuns.count == 65 && busyRuns.filter { $0.outcome == .waiting }.count == 60,
                    "Every open run is listed beside the recent window: \(busyRuns.count)")
        try require(busyRuns.first?.outcome == .completed && busyRuns.last?.outcome == .waiting
                    && zip(busyRuns, busyRuns.dropFirst()).allSatisfy { $0.scheduledFor >= $1.scheduledFor }, "Runs stay newest first")
        try require(try store.runs(scheduleID: settled.id).count == 50, "Settled runs alone keep the default window")

        let target = busyRuns.last!.id
        let claims = try repository.database.write { db in
            [try NativeScheduleStore.claimCheckIn(db, runID: target, key: "first-key"),
             try NativeScheduleStore.claimCheckIn(db, runID: target, key: "first-key"),
             try NativeScheduleStore.claimCheckIn(db, runID: target, key: "second-key")]
        }
        try require(claims == [true, false, true], "A check-in key claims once and a new question claims again: \(claims)")
        try require(try store.run(target)?.checkInKey == "second-key", "The run keeps the latest claimed key")
    }
}
