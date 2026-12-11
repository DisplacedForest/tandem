import Foundation

@MainActor
enum NativeScheduledRunShot {
    static let conversationID = "scheduled-run-shot"
    static let title = "Tap water check"
    static let instruction = "Check the water district's notices for chloramine or pH changes before I top off the aquarium."
    static let report = "No changes this morning. The district's notices page lists no chloramine or pH changes this week [1], and its latest quality report keeps pH between 7.6 and 8.0 [2]. Conditioned tap water is fine for today's top-off."
    static let sources: [[String: Any]] = [
        ["n": 1, "title": "Service notices", "url": "https://example.org/water/notices"],
        ["n": 2, "title": "Water quality report", "url": "https://example.org/water/quality"],
    ]
    static let promised = "I'll read the district's notices page and its latest quality report, then tell you whether the tap water is fine for today's top-off."
    static let askingInstruction = "Check the water district's notices for chloramine or pH changes before I top off the aquarium, and email the reef club if anything changed."
    static let prompt = CompanionSavedText.marker + " wants to email the reef club."
    static let decision: [String: Any] = [
        "id": "reef-club-email", "prompt": prompt, "choices": ["decline", "never", "allow_schedule", "approve"],
        "details": "To: reefclub@example.org\nMessage: Heads up, the water district raises chloramine levels starting Thursday. Use a full dose of conditioner on top-offs this week.",
        "covers": "Emails to this address", "never": "Never allow it for this",
    ]

    static func started(_ view: String, now: Date, calendar: Calendar) -> Date {
        let five = calendar.date(bySettingHour: 5, minute: 0, second: 0, of: now) ?? now
        switch view {
        case "result-ran-asked": return calendar.date(byAdding: .day, value: -1, to: five) ?? five
        case "result-ran-failed": return calendar.date(byAdding: .day, value: -9, to: five) ?? five
        default: return five
        }
    }

    static func seed(_ store: ChatStore, view: String) -> AppSection {
        let calendar = Calendar.autoupdatingCurrent
        let now = Date()
        let start = started(view, now: now, calendar: calendar)
        let landed = start.addingTimeInterval(47 * 60)
        let asking = view == "result-ran-asked"
        let promise = view == "result-ran-promise"
        let companion = asking || promise
        guard let repository = try? LocalChatRepository(inMemory: true),
              let schedule = try? NativeSchedule(id: "shot-water", owner: .conversation, conversationID: conversationID,
                                                 workerType: companion ? NativeSchedule.companionWorkerType : "research",
                                                 title: title, instruction: asking ? askingInstruction : instruction, cadence: .daily(minuteOfDay: 5 * 60),
                                                 timeZone: calendar.timeZone, nextRunAt: calendar.date(byAdding: .day, value: 1, to: start)),
              let request = try? schedule.taskRequest() else { return .chat }
        let state: String
        switch view {
        case "result-ran-asked": state = "needs_decision"
        case "result-ran-failed", "result-ran-promise": state = "failed"
        default: state = "completed"
        }
        guard let reference = try? OngoingWorkFixture.reference(conversationID: conversationID, title: title,
                workerType: companion ? "companion" : "research", state: state,
                result: promise ? ["kind": "companion_report", "query": request.objective, "report": promised, "summary": promised, "sources": [],
                                   "shape": NativeCompanionShape.answer]
                    : state == "completed" ? ["kind": "research_report", "query": request.objective, "report": report, "sources": sources] : nil,
                decision: asking ? decision : nil,
                checkpoint: promise ? ["failure_reason": NativeCompanionPromise.nothingDoneReason] : [:],
                request: request) else { return .chat }
        let scheduleStore = NativeScheduleStore(database: repository.database)
        try? scheduleStore.save(schedule)
        try? scheduleStore.saveRun(NativeScheduleRun(scheduleID: schedule.id, scheduledFor: start, startedAt: start,
                                                     finishedAt: state == "needs_decision" ? nil : landed,
                                                     outcome: state == "needs_decision" ? .waiting : state == "failed" ? .failed : .completed,
                                                     detail: state == "needs_decision" ? prompt : "", conversationID: conversationID,
                                                     taskReferenceID: reference.id.uuidString))
        store.nativeScheduleStore = scheduleStore
        store.reloadSchedules()
        var origin = Message(role: .user, text: schedule.instruction, createdAt: start)
        origin.contentType = .runOrigin
        var empty = Message(role: .assistant, text: "", createdAt: start)
        empty.contentType = .runOrigin
        var messages = [origin, empty]
        if state == "needs_decision" {
            if let snapshot = reference.snapshot, var display = try? NativeTaskProjection.display(reference: reference, snapshot: snapshot) {
                display.card.choices = snapshot.decision?.choices.filter { NativeTaskCardPresentation.choiceTitle($0) != nil }
                var asked = Message(role: .assistant, text: schedule.checkInSentence(CompanionSavedText.plain(
                    ChatStore.checkInQuestion(prompt, companion: false), name: store.companionName, appWritten: true)), createdAt: landed, state: .complete)
                asked.displayBlocks = [.taskCard(display.card)]
                messages.append(asked)
            }
            store.nativeTaskEngine.set(OngoingWorkFixture.engineBase)
            store.nativeTaskReferences = [reference]
        } else if let snapshot = reference.snapshot,
                  let result = NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: true, scheduleChat: true, now: landed) {
            messages.append(result)
            store.nativeTaskReferences = [reference]
        }
        let conversation = Conversation(id: conversationID, title: title, messages: messages, updatedAt: landed,
                                        originType: ChatStore.scheduleOriginType, originID: schedule.id, titleSource: .user)
        store.conversations.insert(conversation, at: 0)
        store.selectedID = conversationID
        store.section = .chat
        return .chat
    }
}
