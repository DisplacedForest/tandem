import Foundation

@MainActor
enum ScheduledRunChatSelftest {
    static func run() async throws {
        try promptShows()
        try order()
        try folding()
        try worked()
        try manualRun()
        try openingRun()
        try await openingScheduler()
        try createWithoutAModel()
        try ownChat()
        try header()
        try divider()
        try failedRun()
        try promiseRun()
        try wording()
        try steps()
    }

    static func tool(_ id: String, _ title: String, service: String? = nil) -> NativeToolDefinition {
        var definition = NativeToolDefinition(id: id, name: id, title: title, description: "", parameters: .object([:]), confirmation: .none,
                                              isAvailable: { true }, execute: { _ in .null })
        definition.serviceName = service
        return definition
    }

    static func steps() throws {
        let require = NativeTaskFixture.require
        let drive = NativeRunStep.made(tool("mcp_drive", "Google Drive: Get document", service: "Google Drive"), ["title": .string("Purchasing workflow")])
        try require(drive.tool == "mcp_drive" && drive.line == "Get document" && drive.service == "Google Drive" && drive.subject == "Purchasing workflow"
                    && drive.shown == "Get document \"Purchasing workflow\"",
                    "A service step keeps its short line and its service, without the service name in front: \(drive)")
        let search = NativeRunStep.made(tool(NativeWebTools.searchToolID, "Search the web"), ["query": .string("frost dates")])
        try require(search.shown == "Search the web \"frost dates\"" && search.service == nil, "A built-in step reads like the step in an ordinary chat")
        let command = NativeRunStep.made(tool(NativeCommandTools.toolID, "Run a command"), ["command": .string("cat notes.md\n| head -3")])
        try require(command.isCommand && command.shown == "cat notes.md | head -3", "A command step is its command text on one line: \(command.line)")

        let json = #"{"steps":[{"tool":"mcp_drive","line":"Get document","service":"Google Drive"}]}"#
        let decoded = try JSONDecoder().decode(NativeTaskCheckpoint.self, from: Data(json.utf8))
        try require(decoded.steps == [NativeRunStep(tool: "mcp_drive", line: "Get document", service: "Google Drive")], "The saved state carries the steps")
        try require(try JSONDecoder().decode(NativeTaskCheckpoint.self, from: Data("{}".utf8)).steps.isEmpty, "A run saved before this has no steps")
        var companion = NativeCompanionCheckpoint()
        companion.steps = [drive]
        let round = try JSONDecoder().decode(NativeTaskCheckpoint.self, from: try JSONEncoder().encode(companion))
        try require(round.steps == [drive], "Steps the work records reach the saved state the app reads")

        let count = { (item: String) in NativeRunStep.made(tool("mcp_shed", "Garden shed: Count stock", service: "Garden shed"), ["item": .string(item)]) }
        let counted = ScheduledRunSteps.grouped([count("seed-trays"), count("plant-labels"), count("plant-labels")]).map(ScheduledRunSteps.line)
        try require(counted == ["Count stock \"seed-trays\"", "Count stock \"plant-labels\" \u{00B7} 2 calls"],
                    "Calls merge only when they are the same call, and a lone value is the subject: \(counted)")
        let paged = { (page: Double) in NativeRunStep.made(tool("mcp_shop", "Shopify: GraphQL Query", service: "Shopify"), ["page": .number(page), "first": .number(5)]) }
        try require(ScheduledRunSteps.grouped([paged(1), paged(2)]).count == 2 && ScheduledRunSteps.grouped([paged(1), paged(1)]).count == 1,
                    "Two calls with different arguments and nothing to quote stay apart")
        let shop = NativeRunStep(tool: "mcp_shop", line: "GraphQL Query", service: "Shopify")
        let rows = ScheduledRunSteps.grouped([drive, shop, shop, drive, command])
        try require(rows.map(ScheduledRunSteps.line) == ["Get document \"Purchasing workflow\"", "GraphQL Query \u{00B7} 2 calls",
                                                          "Get document \"Purchasing workflow\"", "cat notes.md | head -3"],
                    "Repeats in a row merge, others stay apart: \(rows.map(ScheduledRunSteps.line))")
        try require(ScheduledRunSteps.summary([drive, shop, command]) == "Used Google Drive and Shopify integrations, ran commands",
                    "The summary reads like the screenshot: \(ScheduledRunSteps.summary([drive, shop, command]) ?? "-")")
        try require(ScheduledRunSteps.summary([drive]) == "Used Google Drive integration", "One service")
        let names: (String) -> String? = { $0 == NativeWebTools.searchToolID ? "Web search" : nil }
        try require(ScheduledRunSteps.summary([search, drive], name: names) == "Used web search and the Google Drive integration",
                    "A built-in tool is named as in Settings: \(ScheduledRunSteps.summary([search, drive], name: names) ?? "-")")
        try require(ScheduledRunSteps.summary([command]) == "Ran commands" && ScheduledRunSteps.summary([]) == nil,
                    "Only commands, or nothing at all")
        try require(ScheduledRunSteps.listed(["A", "B", "C"]) == "A, B and C", "Three names")
        try require(ScheduledRunSteps.lead([command, search, drive]) == drive && ScheduledRunSteps.lead([command, search]) == search
                    && ScheduledRunSteps.lead([command]) == command, "The summary carries the first service's icon, else a tool's, else the command's")
        let icons = [command, search].map { ScheduledRunSteps.builtInIcon($0.tool) }
        try require(icons == [.terminal, .search] && !icons.contains(.done), "Steps never show a check mark: \(icons)")

        let store = ChatStore()
        let reference = try OngoingWorkFixture.reference(conversationID: "scheduled-run-chat", title: "Shed check", workerType: "companion",
                                                         state: "completed", checkpoint: ["steps": [["tool": "mcp_drive", "line": "Get document", "service": "Google Drive"]]])
        store.nativeTaskReferences = [reference]
        var result = Message(role: .assistant, text: "Done.", state: .complete)
        result.delivery = NativeDeliveredMessage(referenceID: reference.id.uuidString.uppercased(), kind: NativeDeliveredMessage.result, title: "", finished: true)
        try require(store.scheduledResultSteps(result) == [NativeRunStep(tool: "mcp_drive", line: "Get document", service: "Google Drive")],
                    "A reply finds its run's steps")
        result.delivery = NativeDeliveredMessage(referenceID: UUID().uuidString, kind: NativeDeliveredMessage.result, title: "", finished: true)
        try require(store.scheduledResultSteps(result).isEmpty, "A reply with no recorded run has no steps, so no arrow")
        try require(store.scheduledStepIcon("Home Assistant") == "home_assistant.png" && store.scheduledStepIcon("Garden shed") == nil
                    && store.scheduledStepIcon(nil) == nil,
                    "A service with no saved connection still shows the catalog's own icon for its name, and an unknown one shows none")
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
        try require(store.scheduledResultWorked(result) == nil, "Without a saved finish no duration is made up")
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

    static func result(_ reference: NativeTaskReference, text: String) -> Message {
        var message = Message(role: .assistant, text: text, state: .complete)
        message.contentType = .deliveredResult
        message.delivery = NativeDeliveredMessage(referenceID: reference.id.uuidString, kind: NativeDeliveredMessage.result,
                                                  title: "", finished: true)
        return message
    }

    static func placeholder() -> Message {
        var message = Message(role: .assistant, text: "", state: .complete)
        message.contentType = .runOrigin
        return message
    }

    static func manualRun() throws {
        let require = NativeTaskFixture.require
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let fired = prompt()
        let manual = prompt("")
        let chatID = scheduleChat([]).id
        let firedWork = try OngoingWorkFixture.reference(conversationID: chatID, title: "Tap water check", state: nil, userMessageID: fired.id)
        let manualWork = try OngoingWorkFixture.reference(conversationID: chatID, title: "Tap water check", state: nil, userMessageID: manual.id)
        let firedResult = result(firedWork, text: "No notices this morning.")
        let manualResult = result(manualWork, text: "Still no notices.")
        let chat = scheduleChat([fired, placeholder(), firedResult, manual, placeholder(), manualResult])
        let shown = chat.messages.filter { TranscriptVisibility.shows($0, in: chat) }.map(\.id)
        try require(shown == [fired.id, firedResult.id, manualResult.id],
                    "A Run now reply sits under the last one with no prompt bubble or divider: \(shown.count)")
        let store = ChatStore()
        store.conversations = [chat]
        store.nativeTaskReferences = [firedWork, manualWork]
        store.scheduleRunStarts = [firedWork.id.uuidString.lowercased(): start, manualWork.id.uuidString.lowercased(): start.addingTimeInterval(3600)]
        store.scheduleRunEnds = [firedWork.id.uuidString.lowercased(): start.addingTimeInterval(116),
                                 manualWork.id.uuidString.lowercased(): start.addingTimeInterval(3716)]
        try require(!store.scheduledResultManual(firedResult) && store.scheduledResultManual(manualResult), "Only the Run now reply counts as manual")
        try require(store.scheduledResultWorked(firedResult) == 116, "A run the schedule fired keeps Worked for")
        try require(store.scheduledResultWorked(manualResult) == nil, "A Run now reply has no Worked for")
        try require(store.scheduledResultStart(manualResult) != nil, "A Run now reply is still found as the run's result")
    }

    static func openingRun() throws {
        let require = NativeTaskFixture.require
        let zone = TimeZone(identifier: "UTC")!
        let schedule = try NativeSchedule(owner: .conversation, workerType: "research", title: "Reply with hello",
                                          instruction: "Throwaway test, safe to delete. Reply with the single word hello.",
                                          cadence: .daily(minuteOfDay: 9 * 60), timeZone: zone)
        let line = ChatStore.openingText(schedule)
        try require(line == "Throwaway test, safe to delete. Reply with the single word hello.\n\nSchedule: Daily at " + NativeScheduleCadence.clock(9 * 60),
                    "The opening bubble is the instructions with the schedule under them: \(line)")
        let once = try NativeSchedule(owner: .conversation, workerType: "research", title: "One time", instruction: "Check once.",
                                      cadence: .once(Date(timeIntervalSince1970: 1_900_000_000)), timeZone: zone)
        try require(ChatStore.openingText(once).hasPrefix("Check once.\n\nSchedule: Once on "), "A one-time schedule says when it runs")
        let asked = Message(role: .user, text: line)
        let anchor = prompt("")
        let work = try OngoingWorkFixture.reference(conversationID: scheduleChat([]).id, title: "Reply with hello", state: nil, userMessageID: anchor.id)
        let reply = result(work, text: "hello")
        let chat = scheduleChat([asked, anchor, placeholder(), reply])
        let shown = chat.messages.filter { TranscriptVisibility.shows($0, in: chat) }
        try require(shown.map(\.id) == [asked.id, reply.id] && !ScheduledRunPrompt.draws(asked, companionThread: false),
                    "Create shows the instructions as the person's own bubble, then the reply, with no scheduled-run label: \(shown.count)")
        let store = ChatStore()
        store.conversations = [chat]
        store.nativeTaskReferences = [work]
        let key = work.id.uuidString.lowercased()
        store.scheduleRunStarts = [key: Date(timeIntervalSince1970: 1_800_000_000)]
        store.scheduleRunEnds = [key: Date(timeIntervalSince1970: 1_800_000_007)]
        try require(store.scheduledResultWorked(reply) == nil, "The first run's reply has no Worked for")
    }

    static func openingScheduler() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let store = NativeScheduleStore(database: repository.database)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = NativeSchedulerClock(start)
        let log = NativeSchedulerFireLog()
        let scheduler = NativeScheduler(store: store, now: { clock.now }, grace: 300, downtime: 60, catchUp: 0,
                                        lookup: { run in log.link(run) },
                                        fire: { schedule, run, bind in
                                            await bind("conversation", "message")
                                            return log.record(schedule, run)
                                        })
        var schedule = try NativeSchedule(owner: .conversation, workerType: "research", title: "Reply with hello",
                                          instruction: "Reply with hello.", cadence: .daily(minuteOfDay: 9 * 60),
                                          timeZone: TimeZone(identifier: "UTC")!, createdAt: start)
        schedule.advance(after: start, from: nil)
        try store.save(schedule)
        let next = schedule.nextRunAt
        let first = await scheduler.runNow(schedule.id, opening: true)
        try require(first != nil && log.count == 1 && log.opening == [true] && log.manual == [true],
                    "Create's first run fires once, as the opening run")
        try require(await scheduler.runNow(schedule.id, opening: true) == nil && log.count == 1,
                    "A second start while the first is still going is refused, so it never runs twice")
        try require(try store.get(schedule.id)?.nextRunAt == next, "The regular schedule keeps its next time")
    }

    static func createWithoutAModel() throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, artifactPersistenceEnabled: false)
        store.suspendsTurnScheduling = true
        store.nativeScheduleStore = NativeScheduleStore(database: repository.database)
        var draft = NativeScheduleDraft()
        draft.title = "Tap water check"
        draft.instruction = "Check the water district's notices."
        draft.workerType = "research"
        guard let created = store.createAndStart(draft), let chatID = created.conversationID else {
            throw NativeTaskFixture.Failure.assertion("Create saves the schedule and gives it a chat")
        }
        store.openSchedule(created.id)
        let saved = try repository.messages(conversationID: chatID)
        try require(saved.count == 1 && saved[0].role == .user && saved[0].text == ChatStore.openingText(created)
                    && store.selectedScheduleID == created.id && store.selectedID == chatID
                    && store.conversations.first { $0.id == chatID }?.messages.map(\.id) == saved.map(\.id),
                    "With nothing able to run yet, Create still opens the chat with the instructions and the schedule line: \(saved.map(\.text))")
        var companion = NativeScheduleDraft()
        companion.title = "Morning notes"
        companion.instruction = "Collect the morning notes."
        companion.owner = .dot
        guard let other = store.createAndStart(companion) else { throw NativeTaskFixture.Failure.assertion("A companion schedule saves") }
        store.openSchedule(other.id)
        try require(store.selectedScheduleID == other.id && (try repository.messages(conversationID: chatID)).count == 1,
                    "A schedule that goes to the companion is selected after Create, and no instructions message is added anywhere")
    }

    static func ownChat() throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let scheduleStore = NativeScheduleStore(database: repository.database)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, artifactPersistenceEnabled: false)
        store.suspendsTurnScheduling = true
        store.nativeScheduleStore = scheduleStore
        let zone = TimeZone(identifier: "UTC")!
        var schedule = try NativeSchedule(owner: .conversation, workerType: "research", title: "Tap water check",
                                          instruction: "Check the water district's notices.", cadence: .daily(minuteOfDay: 7 * 60), timeZone: zone)
        schedule.advance(after: Date(), from: nil)
        try scheduleStore.save(schedule)
        store.reloadSchedules()
        guard let chatID = store.scheduleConversation(schedule) else { throw NativeTaskFixture.Failure.assertion("The schedule gets its chat") }
        var reply = Message(role: .assistant, text: "No notices this morning.", state: .complete)
        reply.contentType = .deliveredResult
        try repository.saveMessage(reply, conversationID: chatID, ordinal: 0)
        if let index = store.conversations.firstIndex(where: { $0.id == chatID }) { store.conversations[index].messages = [reply] }
        let listed = store.sidebarGroups(search: "").flatMap(\.convos).map(\.id)
        try require(listed.contains(chatID), "A schedule's chat appears in the chat list")
        try require(store.sidebarGroups(search: "tap water").flatMap(\.convos).contains { $0.id == chatID }, "It's found by search like any chat")
        store.deleteSchedule(schedule.id)
        try require(try scheduleStore.get(schedule.id) == nil, "The schedule is gone")
        try require(store.conversations.contains { $0.id == chatID }, "Deleting the schedule leaves its chat open in the app")
        try require(try repository.listConversations().contains { $0.id == chatID }, "The chat stays saved")
        try require(try repository.messages(conversationID: chatID).map(\.id) == [reply.id], "Its replies stay too")
        try require(store.sidebarGroups(search: "").flatMap(\.convos).contains { $0.id == chatID }, "It stays in the chat list")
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
        try require(ScheduledRunTimeSelftest.plain(NativeScheduleClock.time(ScheduledRunTimeSelftest.at(2026, 12, 8, 23, 37), calendar: calendar, locale: us)) == "11:37 PM",
                    "Under the bubble only the time shows, since the divider already carries the day")
        for (date, line) in cases {
            let shown = ScheduledRunTimeSelftest.plain(NativeScheduleClock.divider(date, now: now, calendar: calendar, locale: us))
            try require(shown == line, "\(line) is shown as \(shown)")
        }
    }

    static func failedRun() throws {
        let require = NativeTaskFixture.require
        let title = "Water the north bed"
        let done = "I watered the south bed and the herb pots."
        let checkpoint: [String: Any] = ["failure_reason": NativeDSHWorker.notFinishedReason]
        let result: [String: Any] = ["kind": "companion_report", "query": title, "title": title, "report": done, "summary": done, "sources": []]
        let reference = try OngoingWorkFixture.reference(conversationID: "scheduled-run-chat", title: title, workerType: "companion", state: "failed",
                                                         result: result, checkpoint: checkpoint)
        guard let snapshot = reference.snapshot else { throw NativeTaskFixture.Failure.assertion("The failed run has a saved state") }
        let message = NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: true, scheduleChat: true)
        try require(message?.text == done && message?.delivery?.finished == false && message?.displayBlocks.isEmpty == true,
                    "The delivered reply in the schedule's own chat is the model's words and the run still counts as not finished")
        let elsewhere = NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: true)
        try require(elsewhere?.text == done && elsewhere?.displayBlocks.isEmpty == true,
                    "In the companion conversation the reply is the same words, with nothing put in front: \(elsewhere?.text ?? "-")")
        let silent = try OngoingWorkFixture.reference(conversationID: "scheduled-run-chat", title: title, workerType: "companion", state: "failed",
                                                      checkpoint: checkpoint)
        guard let empty = silent.snapshot else { throw NativeTaskFixture.Failure.assertion("The silent run has a saved state") }
        let own = NativeTaskDelivery.resultMessage(reference: silent, snapshot: empty, scheduled: true, scheduleChat: true)
        let card = own?.displayBlocks.compactMap { block -> NativeTaskCardPresentation? in if case .taskCard(let card) = block { card } else { nil } }.first
        try require(own?.text == "" && card?.statusTitle == "Couldn't finish" && card?.milestone == NativeTaskProjection.couldNotFinish
                    && own?.delivery?.unseen == NativeTaskProjection.couldNotFinish,
                    "When the model wrote nothing, the schedule's own chat shows the run's card in its failed state and no words: \(own?.text ?? "-")")
        let companion = NativeTaskDelivery.resultMessage(reference: silent, snapshot: empty, scheduled: true)
        try require(companion?.text == "" && companion?.displayBlocks.isEmpty == true && companion.map(TranscriptVisibility.shows) == false
                    && companion?.delivery?.modelWords(shown: "") == NativeTaskProjection.couldNotFinish,
                    "In the companion conversation the same run leaves no bubble and no card, and the model is told it couldn't finish")
    }

    static func promiseRun() throws {
        let require = NativeTaskFixture.require
        let title = "Check the north bed"
        let promised = "I'll look at the north bed's moisture reading and tell you whether it needs water."
        let checkpoint: [String: Any] = ["failure_reason": NativeCompanionPromise.nothingDoneReason]
        let result: [String: Any] = ["kind": "companion_report", "query": title, "title": title, "report": promised, "summary": promised, "sources": [],
                                     "shape": NativeCompanionShape.answer]
        let reference = try OngoingWorkFixture.reference(conversationID: "scheduled-run-chat", title: title, workerType: "companion", state: "failed",
                                                         result: result, checkpoint: checkpoint)
        guard let snapshot = reference.snapshot,
              let message = NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: true, scheduleChat: true) else {
            throw NativeTaskFixture.Failure.assertion("The promise-only run delivers a reply")
        }
        try require(message.text == promised && message.displayBlocks.isEmpty && message.delivery?.finished == false,
                    "In the schedule's own chat the model's promise stays as the reply, exactly as written, with no card in its place: \(message.text)")
        let store = ChatStore()
        try require(store.scheduledResultOutcome(message) == nil, "With no saved run, no outcome is shown beside the reply")
        store.scheduleRuns = ["water": [NativeScheduleRun(scheduleID: "water", scheduledFor: Date(timeIntervalSince1970: 1_800_000_000),
                                                          outcome: .failed, taskReferenceID: reference.id.uuidString)]]
        try require(store.scheduledResultOutcome(message) == .failed && store.scheduledResultOutcome(message)?.title == "Couldn't finish",
                    "Beside the reply, the run's own outcome reads Couldn't finish")
        store.scheduleRuns = ["water": [NativeScheduleRun(scheduleID: "water", scheduledFor: Date(timeIntervalSince1970: 1_800_000_000),
                                                          outcome: .completed, taskReferenceID: reference.id.uuidString)]]
        try require(store.scheduledResultOutcome(message) == nil, "A run that finished shows nothing extra beside its reply")
        store.scheduleRuns = ["water": [NativeScheduleRun(scheduleID: "water", scheduledFor: Date(timeIntervalSince1970: 1_800_000_000),
                                                          outcome: .failed, taskReferenceID: reference.id.uuidString)]]
        store.scheduleRuns = [:]
        store.nativeTaskReferences = [reference]
        try require(store.scheduledResultOutcome(message) == .failed,
                    "Once the run has left the schedule's recent runs, or the schedule was deleted, the reply still shows its outcome from the work's own record")
        store.nativeTaskReferences = []
        store.scheduleRuns = ["water": [NativeScheduleRun(scheduleID: "water", scheduledFor: Date(timeIntervalSince1970: 1_800_000_000),
                                                          outcome: .failed, taskReferenceID: reference.id.uuidString)]]
        var cardOnly = message
        cardOnly.text = ""
        try require(store.scheduledResultOutcome(cardOnly) == nil, "A run shown as its own card doesn't repeat the outcome beside it")
        let companion = NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: true)
        try require(companion?.text == "" && companion.map(TranscriptVisibility.shows) == false
                    && companion?.delivery?.unseen == NativeTaskProjection.couldNotFinish,
                    "The same promise posted to the companion conversation leaves no bubble, and the model is told it couldn't finish")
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
