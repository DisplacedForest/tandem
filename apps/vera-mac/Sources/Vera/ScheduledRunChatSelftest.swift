import Foundation

@MainActor
enum ScheduledRunChatSelftest {
    static func run() throws {
        try promptShows()
        try order()
        try folding()
        try worked()
        try header()
        try divider()
        try failedRun()
        try wording()
    }

    static func prompt(_ text: String = "Check the water district's notices before I top off the aquarium.") -> Message {
        var message = Message(role: .user, text: text)
        message.contentType = .runOrigin
        return message
    }

    static func scheduleChat(_ messages: [Message]) -> Conversation {
        Conversation(id: "scheduled-run-chat", title: "Tap water check", messages: messages, updatedAt: Date(),
                     originType: ChatStore.scheduleOriginType, originID: "schedule-1", titleSource: .user)
    }

    static func promptShows() throws {
        let require = NativeTaskFixture.require
        let asked = prompt()
        let own = scheduleChat([asked])
        try require(TranscriptVisibility.shows(asked, in: own), "A run's prompt shows in the schedule's own chat")
        try require(ScheduledRunPrompt.draws(asked, companionThread: false), "It's drawn as the scheduled prompt bubble")
        try require(!ScheduledRunPrompt.draws(asked, companionThread: true), "The companion's conversation never draws it")
        let ordinary = Conversation(id: "ordinary", title: "Chat", messages: [asked], updatedAt: Date())
        try require(!TranscriptVisibility.shows(asked, in: ordinary), "A run's prompt stays hidden in any other chat")
        let companion = Conversation(id: "companion", title: "Ada", messages: [asked], updatedAt: Date(),
                                     originType: ChatStore.veraThreadOriginType, originID: ChatStore.veraThreadOriginID)
        try require(!TranscriptVisibility.shows(asked, in: companion), "Results that go to the companion don't show the prompt")
        try require(!TranscriptVisibility.shows(prompt("  \n"), in: own), "A run with no saved prompt shows no empty bubble")
        var typed = Message(role: .user, text: "Thanks")
        typed.contentType = .text
        try require(TranscriptVisibility.shows(typed, in: own) && !ScheduledRunPrompt.draws(typed, companionThread: false),
                    "Something the person typed in that chat stays an ordinary message")
    }

    static func order() throws {
        let require = NativeTaskFixture.require
        let asked = prompt()
        var placeholder = Message(role: .assistant, text: "", state: .complete)
        placeholder.contentType = .runOrigin
        var result = Message(role: .assistant, text: "No changes this morning.", state: .complete)
        result.contentType = .deliveredResult
        result.delivery = NativeDeliveredMessage(referenceID: UUID().uuidString, kind: NativeDeliveredMessage.result, title: "", finished: true)
        let chat = scheduleChat([asked, placeholder, result])
        let shown = chat.messages.filter { TranscriptVisibility.shows($0, in: chat) }.map(\.id)
        try require(shown == [asked.id, result.id], "The prompt comes first, then the reply, with nothing in between: \(shown.count)")
        let earlier = scheduleChat([placeholder, result])
        try require(earlier.messages.filter { TranscriptVisibility.shows($0, in: earlier) }.map(\.id) == [result.id],
                    "A run without its prompt still shows its reply")
    }

    static func folding() throws {
        let require = NativeTaskFixture.require
        let row = ScheduledRunPrompt.defaultRowWidth
        try require(!ScheduledRunPrompt.folds("Check the weather.", rowWidth: row), "A short prompt isn't folded")
        let long = Array(repeating: "Read the nightly order export, match each order against the workbook and note anything that changed.", count: 6)
            .joined(separator: " ")
        try require(ScheduledRunPrompt.folds(long, rowWidth: row), "A prompt longer than two lines is folded")
        try require(ScheduledRunPrompt.folds("One\nTwo\nThree", rowWidth: row), "Three short lines are folded too")
        try require(!ScheduledRunPrompt.folds("One\nTwo", rowWidth: row), "Two short lines aren't")
        let width = ScheduledRunPrompt.textWidth(row: row)
        try require(ScheduledRunPrompt.lineCount(long, width: width) > ScheduledRunPrompt.foldedLines,
                    "The fold follows the measured lines")
        try require(ScheduledRunPrompt.folds(long, rowWidth: row / 2) && !ScheduledRunPrompt.folds("Check the weather.", rowWidth: row / 2),
                    "A narrower chat folds by the same rule")
    }

    static func worked() throws {
        let require = NativeTaskFixture.require
        let store = ChatStore()
        let reference = UUID().uuidString
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var result = Message(role: .assistant, text: "Done.", createdAt: start.addingTimeInterval(600), state: .complete)
        result.contentType = .deliveredResult
        result.delivery = NativeDeliveredMessage(referenceID: reference, kind: NativeDeliveredMessage.result, title: "", finished: true)
        try require(store.scheduledResultWorked(result) == nil, "A reply that isn't from a scheduled run has no duration")
        store.scheduleRunStarts = [reference.lowercased(): start]
        try require(store.scheduledResultWorked(result) == 600, "Without a saved finish the reply's own time ends the run")
        store.scheduleRunEnds = [reference.lowercased(): start.addingTimeInterval(116)]
        try require(store.scheduledResultWorked(result) == 116, "The run's own start and finish give the duration")
        store.scheduleRunEnds = [reference.lowercased(): start.addingTimeInterval(-5)]
        try require(store.scheduledResultWorked(result) == nil, "A finish before the start shows no duration")
        let cases: [(TimeInterval, String)] = [
            (0, "Worked for 0s"), (56, "Worked for 56s"), (116, "Worked for 1m 56s"), (201.9, "Worked for 3m 21s"),
            (3600, "Worked for 1h 0m"), (3_725, "Worked for 1h 2m"),
        ]
        for (seconds, line) in cases {
            try require(NativeScheduleClock.worked(seconds) == line, "\(seconds) reads \(line): \(NativeScheduleClock.worked(seconds))")
        }
    }

    static func header() throws {
        let require = NativeTaskFixture.require
        let ran = Date(timeIntervalSince1970: 1_800_000_000)
        try require(ScheduledRunHeader.kind(companionThread: false, ranAt: ran, worked: 116) == .worked(116),
                    "A run in its own chat shows how long it worked, not when it ran")
        try require(ScheduledRunHeader.kind(companionThread: false, ranAt: ran, worked: nil) == .none,
                    "Without a duration it shows nothing above the reply")
        try require(ScheduledRunHeader.kind(companionThread: true, ranAt: ran, worked: 116) == .ran(ran),
                    "Results that go to the companion keep their time line")
        try require(ScheduledRunHeader.kind(companionThread: false, ranAt: nil, worked: nil) == .none, "An ordinary reply shows neither")
    }

    static func divider() throws {
        let require = NativeTaskFixture.require
        let zone = ScheduledRunTimeSelftest.chicago
        let calendar = ScheduledRunTimeSelftest.calendar(zone)
        let us = ScheduledRunTimeSelftest.us
        let now = ScheduledRunTimeSelftest.at(2026, 12, 9, 12, 0)
        let cases: [(Date, String)] = [
            (ScheduledRunTimeSelftest.at(2026, 12, 9, 5, 0), "Today 5:00 AM"),
            (ScheduledRunTimeSelftest.at(2026, 12, 8, 23, 37), "Yesterday 11:37 PM"),
            (ScheduledRunTimeSelftest.at(2026, 12, 4, 23, 29), "Friday 11:29 PM"),
            (ScheduledRunTimeSelftest.at(2026, 12, 3, 23, 29), "Thursday 11:29 PM"),
            (ScheduledRunTimeSelftest.at(2026, 12, 2, 23, 29), "Dec 2 11:29 PM"),
            (ScheduledRunTimeSelftest.at(2025, 12, 2, 23, 29), "Dec 2, 2025 11:29 PM"),
        ]
        for (date, line) in cases {
            let shown = ScheduledRunTimeSelftest.plain(NativeScheduleClock.divider(date, now: now, calendar: calendar, locale: us))
            try require(shown == line, "\(line) is shown as \(shown)")
        }
    }

    static func failedRun() throws {
        let require = NativeTaskFixture.require
        let title = "Water the north bed"
        let done = "I watered the south bed and the herb pots."
        let lead = NativeCompanionWorker.stoppedShortFallback
        let checkpoint: [String: Any] = ["failure_reason": NativeDSHWorker.notFinishedReason]
        let result: [String: Any] = ["kind": "companion_report", "query": title, "title": title, "report": done, "summary": done, "sources": []]
        let reference = try OngoingWorkFixture.reference(conversationID: "scheduled-run-chat", title: title, workerType: "companion", state: "failed",
                                                         result: result, checkpoint: checkpoint)
        guard let snapshot = reference.snapshot else { throw NativeTaskFixture.Failure.assertion("The failed run has a saved state") }
        let own = NativeTaskDelivery.failureText(snapshot: snapshot, workerType: "companion", subject: title, scheduled: true, ownWords: true)
        try require(own == done, "A failed run in its own chat shows only the model's words: \(own)")
        let elsewhere = NativeTaskDelivery.failureText(snapshot: snapshot, workerType: "companion", subject: title, scheduled: true)
        try require(elsewhere.hasPrefix(lead + "\n\n" + done), "Anywhere else the line in front stays as it was: \(elsewhere)")
        let message = NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: true, scheduleChat: true)
        try require(message?.text == done && message?.delivery?.finished == false,
                    "The delivered reply is the model's words and the run still counts as not finished")
        let silent = try OngoingWorkFixture.reference(conversationID: "scheduled-run-chat", title: title, workerType: "companion", state: "failed",
                                                      checkpoint: checkpoint)
        guard let empty = silent.snapshot else { throw NativeTaskFixture.Failure.assertion("The silent run has a saved state") }
        let today = NativeTaskDelivery.failureText(snapshot: empty, workerType: "companion", subject: title, scheduled: true)
        try require(NativeTaskDelivery.failureText(snapshot: empty, workerType: "companion", subject: title, scheduled: true, ownWords: true) == today,
                    "A failed run where the model wrote nothing stays as it is today")
    }

    static func wording() throws {
        let require = NativeTaskFixture.require
        let shown = [ScheduledRunPrompt.label, ScheduledRunPrompt.showMore, NativeScheduleClock.worked(116)]
        for line in shown {
            try require(!line.localizedCaseInsensitiveContains("vera") && !line.contains("_") && !line.contains("\u{2014}"),
                        "\(line) names nothing internal")
        }
    }
}
