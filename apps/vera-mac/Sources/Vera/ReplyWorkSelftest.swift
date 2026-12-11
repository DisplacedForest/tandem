import Foundation

@MainActor
enum ReplyWorkSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Reply work line: " + message) }
    }

    static func call(_ id: String, _ tool: String, _ title: String, _ request: String = "{}", state: NativeToolActivityState = .succeeded,
                     result: String? = "{}") -> NativeToolActivity {
        NativeToolActivity(id: id, toolID: tool, name: tool, title: title, round: 0, request: request, result: result, state: state, confirmationRequired: false)
    }

    static func home(_ id: String, _ tool: String, state: NativeToolActivityState = .succeeded, result: String? = "{}") -> NativeToolActivity {
        call(id, "greenhouse-" + tool, "Greenhouse: " + tool, state: state, result: result)
    }

    static func run() throws {
        try stamping()
        try placing()
        try wording()
        try steps()
    }

    static func stamping() throws {
        let start = Date(timeIntervalSince1970: 2_000_000_000)
        let first = "I'll look first."
        var saved = ReplyWorkModel.stamped([home("a", "get_overview", state: .pending, result: nil)], earlier: [], before: "", text: first, now: start.addingTimeInterval(2))
        try require(saved[0].after == first.count && saved[0].until == nil, "a step remembers how much had been said when it began, and has no end while it runs")
        saved = ReplyWorkModel.stamped([home("a", "get_overview")], earlier: saved, before: first, text: first, now: start.addingTimeInterval(5))
        try require(saved[0].after == first.count && saved[0].until == start.addingTimeInterval(5), "its end is stamped when it finishes")
        let second = first + ReplyWorkModel.separator + "Now the web."
        saved = ReplyWorkModel.stamped([home("a", "get_overview"), call("b", NativeWebTools.searchToolID, "Web search", "{\"query\":\"plugs\"}")],
                                       earlier: saved, before: first, text: second, now: start.addingTimeInterval(9))
        try require(saved[0].until == start.addingTimeInterval(5) && saved[1].after == second.count && saved[1].until == start.addingTimeInterval(9),
                    "an earlier step keeps its stamps and a new one gets its own")
        let whole = second + ReplyWorkModel.separator + "Here is the answer."
        saved = ReplyWorkModel.stamped(saved.map { var copy = $0; copy.after = nil; copy.until = nil; return copy }, earlier: saved, before: second, text: whole,
                                       now: start.addingTimeInterval(20))
        try require(saved[0].after == first.count && saved[1].after == second.count && saved[1].until == start.addingTimeInterval(20),
                    "the last step's end follows the reply to its finish, so the time covers the whole reply")
        var message = Message(role: .assistant, text: whole, toolActivities: saved)
        message.createdAt = start
        let work = try unwrap(ReplyWorkModel.work(message))
        try require(work.seconds == 20 && ReplyWorkModel.header(work, now: start) == "Worked for 20s", "the line says how long the reply worked")
        try require(work.answer == "Here is the answer." && work.parts == [.said(0, first), .stretch(1, [saved[0]]), .said(2, "Now the web."), .stretch(3, [saved[1]])],
                    "what was said between the steps sits in its place, and the answer is what came after the last step")
        let replaced = "Not run: the work."
        let settled = ReplyWorkModel.stamped(saved, earlier: saved, before: whole, text: replaced, now: start.addingTimeInterval(21))
        var corrected = Message(role: .assistant, text: replaced, toolActivities: settled)
        corrected.createdAt = start
        let after = try unwrap(ReplyWorkModel.work(corrected))
        try require(after.answer == replaced && after.parts == [.stretch(0, settled)],
                    "when the reply's text is replaced, the old places are dropped and the whole new text is the answer")
        let again = ReplyWorkModel.stamped(settled, earlier: settled, before: replaced, text: replaced + ReplyWorkModel.separator + "More.", now: start.addingTimeInterval(22))
        try require(again.allSatisfy { $0.after == ReplyWorkModel.unplaced }, "and they stay dropped for the rest of the reply")
        var stopped = [home("a", "get_overview"), home("b", "get_updates", state: .canceled, result: nil)]
        stopped[0].after = 0
        stopped[0].until = start.addingTimeInterval(4)
        stopped[1].after = 0
        stopped[1].until = start.addingTimeInterval(9)
        var cut = Message(role: .assistant, text: "", toolActivities: stopped)
        cut.createdAt = start
        try require(ReplyWorkModel.work(cut)?.seconds == 9, "a reply stopped in the middle of a step still says how long it worked")
        let reloaded = try JSONDecoder().decode([NativeToolActivity].self, from: JSONEncoder().encode(saved))
        try require(reloaded == saved, "both stamps are saved with the step")
    }

    static func unwrap<T>(_ value: T?) throws -> T {
        guard let value else { throw NativeTaskFixture.Failure.assertion("Reply work line: a reply that used a tool has a line") }
        return value
    }

    static func placing() throws {
        let plain = Message(role: .assistant, text: "Just an answer.")
        try require(ReplyWorkModel.work(plain) == nil, "a reply that used no tools has no line")
        try require(ReplyWorkModel.work(Message(role: .user, text: "hi", toolActivities: [home("a", "get_overview")])) == nil, "the person's own message never has one")
        let four = [home("a", "get_overview"), home("b", "get_overview"), home("c", "get_system_health"), home("d", "get_updates")]
        let old = Message(role: .assistant, text: "Took a look around. Here's what I found.", toolActivities: four)
        let earlier = try unwrap(ReplyWorkModel.work(old))
        try require(earlier.seconds == nil && ReplyWorkModel.header(earlier, now: Date()) == "Worked" && earlier.parts == [.stretch(0, four)]
                    && earlier.answer == old.text, "a reply saved before this has the line without a time, its steps as one stretch, and its whole text as the answer")
        var torn = four
        for index in torn.indices { torn[index].after = 7 }
        let rewritten = try unwrap(ReplyWorkModel.work(Message(role: .assistant, text: old.text, toolActivities: torn)))
        try require(rewritten.parts == [.stretch(0, torn)] && rewritten.answer == old.text, "a place that no longer falls between paragraphs is not used to cut the text")
        var talk = Message(role: .assistant, text: "Done.", toolActivities: [call("t", CompanionTalkTools.toolID, "Talk")])
        try require(ReplyWorkModel.work(talk) == nil, "the companion's own talking is not a step")
        talk.toolActivities = four
        talk.delivery = NativeDeliveredMessage(referenceID: UUID().uuidString, kind: NativeDeliveredMessage.result, title: "Morning check", finished: true)
        try require(ReplyWorkModel.work(talk) == nil, "a delivered result from a schedule keeps its own line")
        var streaming = Message(role: .assistant, text: "", toolActivities: [home("a", "get_overview", state: .pending, result: nil)])
        streaming.createdAt = Date(timeIntervalSince1970: 2_000_000_000)
        let live = try unwrap(ReplyWorkModel.work(streaming, running: true))
        try require(ReplyWorkModel.header(live, now: streaming.createdAt.addingTimeInterval(75)) == "Working 1m 15s"
                    && ReplyWorkModel.current(live.stretches[0], running: true) == "Using Greenhouse", "while it runs the line shows the live time and what it is doing now")
        let search = call("s", NativeWebTools.searchToolID, "Web search", "{\"query\":\"plugs\"}")
        let running = call("c", NativeCommandTools.toolID, "Run a command", "{\"command\":\"ls\"}", state: .pending, result: nil)
        try require(ReplyWorkModel.current([search, running], running: true) == "Running a command"
                    && ReplyWorkModel.lead([search, running], running: true)?.isCommand == true
                    && ReplyWorkModel.current([search], running: true) == "Searched the web",
                    "what it is doing now names only the step still running, and a finished stretch reads as done")
    }

    static func wording() throws {
        let search = call("s", NativeWebTools.searchToolID, "Web search", "{\"query\":\"plug firmware\"}")
        let command = call("c", NativeCommandTools.toolID, "Run a command", "{\"command\":\"ls -la\\nwc -l notes.txt\"}")
        let fetch = call("f", NativeWebTools.fetchToolID, "Read a page", "{\"url\":\"https://example.com/a\"}")
        try require(ReplyWorkModel.summary([home("a", "get_overview"), home("b", "get_updates"), search]) == "Used Greenhouse, searched the web",
                    "a stretch is summed up in plain words, each kind once, in the order it happened")
        try require(ReplyWorkModel.summary([fetch, fetch, fetch, command]) == "Read 3 pages, ran a command"
                    && ReplyWorkModel.summary([command, command]) == "Ran commands"
                    && ReplyWorkModel.summary([home("a", "get_overview"), call("k", "kitchen-list", "Pantry: list_items")]) == "Used Greenhouse and Pantry",
                    "counts and several services read naturally")
        for text in [ReplyWorkModel.summary([home("a", "get_overview"), search, command, fetch])] + ReplyWorkModel.rows([home("a", "get_overview"), search, command, fetch]).map(\.line) {
            try require(!text.contains("greenhouse-") && !text.contains("_") && !text.contains(NativeWebTools.searchToolID) && !text.contains(NativeCommandTools.toolID)
                        && !text.contains("{"), "no internal name, id or raw request is shown: \(text)")
        }
    }

    static func steps() throws {
        let search = call("s", NativeWebTools.searchToolID, "Web search", "{\"query\":\"plug firmware\"}")
        let command = call("c", NativeCommandTools.toolID, "Run a command", "{\"command\":\"ls -la\\nwc -l notes.txt\"}")
        let rows = ReplyWorkModel.rows([home("a", "get_overview"), home("b", "get_overview"), home("c", "get_system_health"), search, command])
        try require(rows.map(ReplyWorkModel.line) == ["Get overview \u{00B7} 2 calls", "Get system health", "Searched the web for plug firmware", "Ran ls -la wc -l notes.txt"],
                    "steps have readable names, and identical ones in a row become one with a count: \(rows.map(ReplyWorkModel.line))")
        try require(rows[0].step.service == "Greenhouse" && rows[2].step.service == nil && rows[3].step.isCommand, "each step knows which icon is its own")
        let failed = home("f", "get_updates", state: .failed, result: "{\"error\":\"Greenhouse didn't answer in time.\"}")
        let mixed = ReplyWorkModel.rows([home("a", "get_updates"), failed, failed])
        try require(mixed.count == 3 && mixed[0].problem == nil && mixed[1].problem == "Greenhouse didn't answer in time." && mixed[2].problem == mixed[1].problem,
                    "a failed step keeps its own row with one plain line saying what went wrong")
        let raw = home("r", "get_updates", state: .failed, result: "{\"code\":17,\"detail\":{\"a\":1}}")
        try require(ReplyWorkModel.rows([raw])[0].problem == "This didn't work.", "a failure with nothing plain to say never shows its raw result")
        let declined = home("d", "call_service", state: .failed, result: NativeToolActivityChip.declineMarkers[0])
        let stopped = home("x", "call_service", state: .canceled, result: nil)
        try require(ReplyWorkModel.rows([declined])[0].problem == "You declined this." && ReplyWorkModel.rows([stopped])[0].problem == "This was stopped before it finished.",
                    "a declined or stopped step says so")
        let filing = [call("r", NativeFolderTools.toolID, "Read a file", "{\"path\":\"notes.txt\"}"), call("e", NativeFolderTools.toolID, "Edit a file", "{\"path\":\"notes.txt\"}")]
        try require(ReplyWorkModel.rows(filing).map(ReplyWorkModel.line) == ["Read a file \"notes.txt\"", "Edit a file \"notes.txt\""],
                    "different things done to the same file stay two steps, each with its own name")
        let byID = call("i", "apple-reminders", "Complete a reminder", "{\"id\":\"x-coredata://4F2A/Reminder/p91\"}")
        try require(ReplyWorkModel.rows([byID])[0].line == "Complete a reminder", "an identifier passed to a step is never shown")
    }
}
