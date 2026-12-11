import Foundation

@MainActor
enum WorkCardWordsSelftest {
    static let banned = ["ver" + "a", "ta" + "sk", "back" + "ground", "work" + "er", "ag" + "ent", "eng" + "ine", "model request", "reservation", "\u{2014}"]

    static func run() throws {
        try waitingCards()
        try notStartedReasons()
        try retryHeadings()
        try documentCard()
        try missingAnswerLines()
        try notFinishedReport()
        try copy()
    }

    static func waitingCards() throws {
        let require = NativeTaskFixture.require
        let sources = [PulseSource(n: 1, title: "Installation reference", url: "local")]
        for (workerType, heading) in [(nil, "Researching"), ("document", "Writing"), ("companion", "Working on it")] as [(String?, String)] {
            let card = NativeTaskCardPresentation(id: "waiting-card", title: "Compare insulation options", status: .working,
                                                  milestone: "Gathered one source.", sources: sources, canCancel: true, canRetry: true,
                                                  workerType: workerType, choices: ["retry"])
            let away = NativeDisplayBlocksView.displayed(card, connected: false)
            let awayView = NativeTaskCardView(card: away.card, waiting: away.waiting)
            try require(away.waiting && awayView.heading == NativeTaskCardPresentation.waitingTitle && awayView.headingIcon == .scheduled
                        && away.card.connectionNote == NativeTaskCardPresentation.waitingLine,
                        "A card whose work can't be reached waits to reconnect: \(heading)")
            try require(!away.card.canCancel && !away.card.canRetry && away.card.offeredChoices.isEmpty,
                        "A card waiting to reconnect offers no buttons: \(heading)")
            try require(away.card.title == card.title && away.card.milestone == card.milestone && away.card.sources == card.sources,
                        "A card waiting to reconnect keeps its title, progress and sources: \(heading)")
            let saved = String(decoding: try JSONEncoder().encode(NativeDisplayBlock.taskCard(card)), as: UTF8.self)
            let back = NativeDisplayBlocksView.displayed(card, connected: true)
            let backView = NativeTaskCardView(card: back.card, waiting: back.waiting)
            try require(!back.waiting && backView.heading == heading && back.card.connectionNote == nil
                        && !saved.contains(NativeTaskCardPresentation.waitingTitle) && !saved.contains(NativeTaskCardPresentation.waitingLine),
                        "Once connected the card shows its own heading and nothing saved keeps the waiting one: \(heading)")
        }
        for note in NativeTaskProjection.reconnectingNotes.sorted() {
            var card = NativeTaskCardPresentation(id: "noted-card", title: "Compare insulation options", status: .needsInput,
                                                  milestone: "Gathered one source.", sources: sources, canCancel: true, canRetry: true,
                                                  choices: ["retry", "approve"])
            card.connectionNote = note
            let noted = NativeDisplayBlocksView.displayed(card, connected: true)
            let notedView = NativeTaskCardView(card: noted.card, waiting: noted.waiting)
            try require(noted.waiting && notedView.heading == NativeTaskCardPresentation.waitingTitle && notedView.headingIcon == .scheduled
                        && noted.card.connectionNote == NativeTaskCardPresentation.waitingLine
                        && !noted.card.canCancel && !noted.card.canRetry && noted.card.offeredChoices.isEmpty
                        && noted.card.milestone == card.milestone,
                        "Work that can't be reached over a failed connection waits to reconnect and never shows the raw reason: \(note)")
        }
        var denied = NativeTaskCardPresentation(id: "denied-card", title: "Compare insulation options", status: .working, milestone: "Gathered one source.")
        denied.connectionNote = NativeTaskHTTPError.status(404).localizedDescription
        let deniedShown = NativeDisplayBlocksView.displayed(denied, connected: true)
        try require(!deniedShown.waiting && deniedShown.card == denied, "A note that isn't about reconnecting doesn't promise the work carries on")
        var unstarted = NativeTaskCardPresentation(id: "unstarted-card", title: "Compare insulation options", status: .preparing,
                                                   milestone: NativeTaskError.invalidEngine.localizedDescription, canCancel: true)
        unstarted.notStarted = true
        let unstartedAway = NativeDisplayBlocksView.displayed(unstarted, connected: false)
        try require(!unstartedAway.waiting && unstartedAway.card.canCancel && unstartedAway.card.stopTitle == "Stop"
                    && unstartedAway.card.connectionNote == nil && unstartedAway.card.milestone == unstarted.milestone,
                    "Work that hasn't started keeps its Stop button when nothing is set to run it")
        let retryLine = NativeTaskWorkerFailures.retryPrompt(NativeTaskWorkerFailures.pauseMessage("request_timeout"))
        for saved in [retryLine, "The model request took too long. Retry this step?"] {
            let own = ChatStore.checkInQuestion(saved, companion: true)
            let other = ChatStore.checkInQuestion(saved, companion: false)
            try require(own.hasPrefix(NativeTaskWorkerFailures.companionNoAnswerLead) && other.hasPrefix(NativeTaskWorkerFailures.noAnswerLead)
                        && !banned.contains { own.lowercased().contains($0) || other.lowercased().contains($0) },
                        "A scheduled check-in in the companion's conversation asks in the first person: \(saved)")
        }
        try require(NativeTaskCardView.spokenMilestone(retryLine, companionThread: true).hasPrefix(NativeTaskWorkerFailures.companionNoAnswerLead)
                    && NativeTaskCardView.spokenMilestone(retryLine, companionThread: false) == retryLine
                    && NativeTaskCardView.spokenMilestone("Gathered one source.", companionThread: true) == "Gathered one source.",
                    "In its own conversation the companion's retry line is in the first person, and other lines are left alone")
        var finished = NativeTaskCardPresentation(id: "finished-card", title: "Compare insulation options", status: .completed, milestone: "The report is ready.")
        finished.sources = sources
        let finishedAway = NativeDisplayBlocksView.displayed(finished, connected: false)
        try require(!finishedAway.waiting && finishedAway.card.connectionNote == nil
                    && NativeTaskCardView(card: finishedAway.card, waiting: finishedAway.waiting).heading == "Research complete",
                    "Finished work never says it carries on")
        try require(SavedWording.current("Saved here. This continues once it reconnects.") == NativeTaskCardPresentation.waitingLine,
                    "A saved copy of the old waiting line reads with the new one")
    }

    static var ownReasons: [String] {
        let http: [NativeTaskHTTPError] = [.unavailable, .status(401), .status(404), .status(409), .status(422), .status(503), .invalidResponse]
        var reasons = http.map(\.localizedDescription)
        reasons.append(NativeTaskError.persistenceUnavailable.localizedDescription)
        reasons += ["The request is saved and waiting to reconnect.", "The saved research request no longer matches its original payload.",
                    "Research progress couldn't be refreshed."]
        do { _ = try NativeResearchTaskRequest(objective: "Lumber prices this month", deliverables: ["A short summary"], workerType: "other") }
        catch { reasons.append(error.localizedDescription) }
        do { _ = try NativeTaskGenerationLimits(maximumRequests: 0) } catch { reasons.append(error.localizedDescription) }
        let settled = Set(reasons)
        reasons += SavedWording.earlier.filter { settled.contains($0.1) && !settled.contains($0.0) }.map(\.0)
        return reasons
    }

    static var actionableReasons: [(String, String)] {
        let unset = "Nothing is set to run this. Choose where work runs in Settings, Services."
        let elsewhere = "This was started while work ran somewhere else. Set Runs back in Settings, Services to carry on, or stop it."
        let older = SavedWording.earlier.filter { [unset, elsewhere].contains($0.1) }
        return [(NativeTaskError.invalidEngine.localizedDescription, unset), (NativeTaskError.engineChanged.localizedDescription, elsewhere)]
            + older.map { ($0.0, $0.1) }
    }

    static func notStartedReasons() throws {
        let require = NativeTaskFixture.require
        let own = ownReasons
        try require(own.count == 22 && Set(own).count == own.count, "Every reason of ours is listed once: \(own.count)")
        let cases = own.map { ($0, NativeTaskCardPresentation.keepsTryingLine) } + actionableReasons
        for (reason, shown) in cases {
            var waiting = try OngoingWorkFixture.reference(conversationID: "not-started", title: "Lumber prices this month", state: nil)
            waiting.deliveryState = .pending
            waiting.lastDeliveryError = reason
            let card = try NativeTaskProjection.display(reference: waiting, snapshot: nil).card
            try require(card.statusTitle == NativeTaskCardPresentation.notStartedTitle && card.statusIcon == .scheduled
                        && card.milestone == shown && card.connectionNote == nil,
                        "Work that hasn't started shows its reason in the group it belongs to: \(reason)")
            try require(card.canCancel && card.stopTitle == "Stop" && card.offeredChoices.isEmpty, "The card's one button is Stop: \(reason)")
            try require(own.allSatisfy { !card.milestone.contains($0) || $0 == shown }, "No reason of ours reaches the card: \(reason)")
            var refused = waiting
            refused.deliveryState = .rejected
            let refusedCard = try NativeTaskProjection.display(reference: refused, snapshot: nil).card
            let refusedLine = shown == NativeTaskCardPresentation.keepsTryingLine ? "Research couldn't start." : shown
            try require(refusedCard.statusTitle == "Couldn't finish" && refusedCard.notStarted == nil && refusedCard.milestone == refusedLine
                        && !refusedCard.milestone.contains("keeps trying") && !refusedCard.canCancel,
                        "Work refused outright never claims it keeps trying: \(reason)")
            let noted = try OngoingWorkFixture.reference(conversationID: "not-started", title: "Lumber prices this month", state: nil)
            try require(try NativeTaskProjection.display(reference: noted, snapshot: nil, connectionNote: reason).card.milestone == shown,
                        "A saved note on work that hasn't started is sorted the same way: \(reason)")
        }
        for reason in [NativeTaskError.invalidEngine, .engineChanged].map(\.localizedDescription) + actionableReasons.map(\.0) {
            var stopping = try OngoingWorkFixture.reference(conversationID: "not-started", title: "Lumber prices this month", state: nil)
            stopping.lastDeliveryError = reason
            stopping.cancelRequested = true
            let card = try NativeTaskProjection.display(reference: stopping, snapshot: nil).card
            try require(card.status == .stopping && card.milestone == NativeTaskCardPresentation.stoppingBlockedLine && !card.canCancel
                        && card.notStarted == nil,
                        "Stopping that can't be confirmed because of where work runs says so: \(reason)")
        }
        var unreached = try OngoingWorkFixture.reference(conversationID: "not-started", title: "Lumber prices this month", state: nil)
        unreached.lastDeliveryError = NativeTaskHTTPError.unavailable.localizedDescription
        unreached.cancelRequested = true
        try require(try NativeTaskProjection.display(reference: unreached, snapshot: nil).card.milestone == "Waiting to confirm that research has stopped.",
                    "Stopping that is only waiting on a connection keeps its own line")
        let fresh = try OngoingWorkFixture.reference(conversationID: "not-started", title: "Lumber prices this month", state: nil)
        let starting = try NativeTaskProjection.display(reference: fresh, snapshot: nil).card
        try require(starting.notStarted == nil && starting.statusTitle == "Starting research", "Work that is only starting keeps its own heading")
    }

    static func retryHeadings() throws {
        let require = NativeTaskFixture.require
        var retry = NativeTaskCardPresentation(id: "retry-card", title: "Compare insulation options", status: .needsInput,
                                               milestone: "The report didn't cite its sources correctly. Retry this step?")
        retry.canRetry = true
        try require(retry.statusTitle == "Couldn't finish", "A failed check is headed Couldn't finish")
        var companionRetry = retry
        companionRetry.workerType = "companion"
        companionRetry.choices = ["retry"]
        try require(companionRetry.statusTitle == "Couldn't finish", "A companion's failed check is headed Couldn't finish")
        let decided = try OngoingWorkFixture.reference(conversationID: "retry", title: "Lumber prices this month", state: "needs_decision",
                                                       decision: OngoingWorkFixture.decision)
        try require(try NativeTaskProjection.display(reference: decided, snapshot: decided.snapshot).card.statusTitle == "Couldn't finish",
                    "A saved retry question is headed Couldn't finish")
        var approval = companionRetry
        approval.choices = ["decline", "approve"]
        var check = companionRetry
        check.choices = ["it_happened", "it_did_not", "stop"]
        var research = retry
        research.canRetry = false
        research.choices = ["approve", "decline"]
        try require([approval, check, research].allSatisfy { $0.statusTitle == "Needs your answer" }, "A real question still needs an answer")
    }

    static func documentCard() throws {
        let require = NativeTaskFixture.require
        let reference = try OngoingWorkFixture.reference(conversationID: "document", title: "Workshop plan", workerType: "document",
                                                         state: "completed", result: OngoingWorkFixture.documentResult("Workshop plan"))
        let display = try NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot)
        try require(display.card.statusTitle == "Document ready" && display.card.milestone.isEmpty && display.artifact?.isDocument == true,
                    "A finished document says Document ready once and keeps its document card")
    }

    static func missingAnswerLines() throws {
        let require = NativeTaskFixture.require
        let later = "Tandem couldn't get an answer just now. Try again in a moment."
        let step = "Tandem couldn't get an answer just now. Try this step again?"
        let old = ["Tandem can't line up the model request right now. Try again in a moment.": later,
                   "The model reservation came back unreadable. Try again.": later,
                   "The model request did not complete. Retry this step?": step]
        for (saved, shown) in old {
            try require(SavedWording.current(saved) == shown && SavedWording.question(saved) == shown, "A saved copy reads with the new line: \(saved)")
        }
        let admission: [NativeInferenceAdmission.AdmissionError] = [.unavailable, .expired, .malformed]
        try require(admission.allSatisfy { $0.localizedDescription == later }, "A missing answer in chat says what to do")
        try require(NativeTaskWorkerFailures.retryPrompt(NativeTaskWorkerFailures.pauseMessage("provider_response")) == step,
                    "A missing answer on a card asks once to try the step again")
        try require(SavedWording.spoken(later) == "I couldn't get an answer just now. Try again in a moment."
                    && SavedWording.spoken("Stopped.") == "Stopped.",
                    "In its own conversation the companion says it couldn't get an answer")
    }

    static func notFinishedReport() throws {
        let require = NativeTaskFixture.require
        let title = "Water the north bed"
        let notRun = NativeCompanionWorker.notRunLine([NativeCompanionEffectNote(title: title, outcome: NativeToolRepair.neverRanOutcome, reason: NativeToolRepair.notCorrected)]) ?? ""
        try require(notRun == "Not run: \(title)." && !notRun.contains(NativeToolRepair.notCorrected),
                    "A step that didn't run is named with its short status and no reason or advice: \(notRun)")
        let done = "I watered the south bed and the herb pots."
        let checkpoint: [String: Any] = ["failure_reason": NativeDSHWorker.notFinishedReason,
                                         "effects": [["title": title, "outcome": NativeToolRepair.neverRanOutcome, "reason": NativeToolRepair.notCorrected]]]
        let result: [String: Any] = ["kind": "companion_report", "query": title, "title": title, "report": done + "\n\n" + notRun,
                                     "summary": done, "sources": [["n": 1, "title": "Bed notes", "url": "https://garden.example/beds"]]]
        let reference = try OngoingWorkFixture.reference(conversationID: "unfinished", title: title, workerType: "companion", state: "failed",
                                                         result: result, checkpoint: checkpoint)
        let card = try NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot).card
        try require(card.status == .failed && card.milestone == NativeTaskProjection.couldNotFinish && card.answer == nil
                    && card.sources == [PulseSource(n: 1, title: "Bed notes", url: "https://garden.example/beds")],
                    "Work that couldn't finish says only that on its card, keeps its sources and doesn't repeat the reply: \(card.milestone)")
        try require(!card.milestone.contains(NativeToolRepair.notCorrected) && !card.milestone.contains("Not run"),
                    "The card never carries a step's reason")
        try require(NativeTaskProjection.answerDocument(card) == nil && card.statusTitle == "Couldn't finish",
                    "What got done is never offered as finished work")
        guard let snapshot = reference.snapshot else { throw NativeTaskFixture.Failure.assertion("The unfinished work has a saved state") }
        let message = NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: false)
        try require(message?.text.hasPrefix(done) == true && message?.text.contains("couldn't finish") == false
                    && message?.delivery?.finished == false && message?.delivery?.unseen?.hasPrefix(NativeTaskProjection.couldNotFinish) == true,
                    "The delivered message is the model's own words with nothing put in front, and the outcome rides along for the model: \(message?.text ?? "-")")
        let bare = try OngoingWorkFixture.reference(conversationID: "unfinished", title: title, workerType: "companion", state: "failed",
                                                    checkpoint: checkpoint)
        let bareCard = try NativeTaskProjection.display(reference: bare, snapshot: bare.snapshot).card
        try require(bareCard.status == .failed && bareCard.milestone == NativeTaskProjection.couldNotFinish && bareCard.answer == nil && bareCard.sources.isEmpty,
                    "A card without a saved report says only that the work couldn't finish")
        let bareMessage = bare.snapshot.flatMap { NativeTaskDelivery.resultMessage(reference: bare, snapshot: $0, scheduled: false) }
        try require(bareMessage?.text == "" && bareMessage?.delivery?.unseen == NativeTaskProjection.couldNotFinish
                    && bareMessage.map(TranscriptVisibility.shows) == false,
                    "With nothing written, no words are made up: the message is hidden and only tells the model the outcome")
        let other = try OngoingWorkFixture.reference(conversationID: "unfinished", title: title, workerType: "companion", state: "failed",
                                                     result: result, checkpoint: ["failure_reason": "execution_failed"])
        try require(try NativeTaskProjection.display(reference: other, snapshot: other.snapshot).card.answer == nil,
                    "A card that couldn't finish never shows the report")
        var oversized = result
        oversized["report"] = String(repeating: "a", count: NativeTaskStore.maximumResultBytes + 1)
        let large = try OngoingWorkFixture.reference(conversationID: "unfinished", title: title, workerType: "companion", state: "failed",
                                                     result: oversized, checkpoint: checkpoint)
        try require(try NativeTaskProjection.display(reference: large, snapshot: large.snapshot).card.sources.isEmpty,
                    "Sources from a report past the saved size are left out")
    }

    static func stopBeforeStart() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let steps = NativeChatRulesCounter()
        let acted = NativeChatRulesCounter()
        let gate = NativeSessionGate()
        let engine = NativeTaskLocalEngine(database: repository.database, pollSeconds: 0.05, workers: { _ in
            ["document": NativeTaskWorker(timeoutSeconds: 60) { task in
                steps.hit()
                if steps.count > 1 { acted.hit() }
                await gate.wait()
                return NativeTaskStepResult(checkpoint: task.checkpoint)
            }]
        })
        let base = CompanionTalkBox<URL?>(nil)
        let service = NativeTaskHandoffService(repository: repository, client: engine.client, configuredBase: { base.value })
        let tracker = NativeTaskTracker(repository: repository, client: engine.client, service: service, configuredBase: { base.value })
        let request = try NativeResearchTaskRequest(objective: "Write a short guide to repotting seedlings.", deliverables: [],
                                                    workerType: "document", title: "Repotting seedlings")
        let waiting = try repository.prepareTaskReference(origin: try NativeTaskFixture.origin(repository), engine: NativeTaskLocalEngine.identity,
                                                          request: request, profile: nil)
        try await engine.start()
        await tracker.cancel(waiting.id)
        guard let stopping = try repository.taskReference(id: waiting.id) else { throw NativeTaskFixture.Failure.assertion("The request is still saved") }
        let card = try NativeTaskProjection.display(reference: stopping, snapshot: nil).card
        let sent = try await repository.database.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM native_engine_tasks") ?? 0 }
        try require(stopping.cancelRequested && !stopping.cancelDelivered && stopping.remoteTaskID == nil && sent == 0
                    && card.status == .stopping && card.milestone == NativeTaskCardPresentation.stoppingBlockedLine,
                    "Stop on work that hasn't started is saved when nothing is set to run it, and nothing is sent")
        base.value = NativeTaskLocalEngine.identity.base
        await service.recoverPending()
        let confirmed = try repository.taskReference(id: waiting.id)
        try require(confirmed?.remoteTaskID != nil && confirmed?.cancelRequested == true && confirmed?.lastDeliveryError == nil,
                    "When the setting comes back the saved stop is sent straight away")
        await gate.release()
        var states: [String] = []
        for _ in 0..<200 {
            states = try await repository.database.read { db in try String.fetchAll(db, sql: "SELECT state FROM native_engine_tasks") }
            if states == ["canceled"] { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try require(states == ["canceled"] && acted.count == 0,
                    "With work running elsewhere switched back on, the stopped work ends stopped and never gets as far as acting")
        await engine.stop()

        let started = try await service.submit(origin: try NativeTaskFixture.origin(repository), request: request)
        try require(started.remoteTaskID != nil && started.deliveryState == .accepted, "A second request starts while work can run")
        base.value = nil
        await tracker.cancel(started.id)
        let asked = try repository.taskReference(id: started.id)
        let held = try asked.map { try NativeTaskProjection.display(reference: $0, snapshot: $0.snapshot).card }
        try require(asked?.cancelRequested == true && asked?.cancelDelivered == false && held?.status == .stopping,
                    "A stop on work that already started is saved even with nowhere to confirm it, and it reads as stopping")
        await tracker.stop()
    }

    static func copy() throws {
        let require = NativeTaskFixture.require
        let lines = [NativeTaskCardPresentation.waitingTitle, NativeTaskCardPresentation.waitingLine,
                     NativeTaskCardPresentation.notStartedTitle, NativeTaskCardPresentation.keepsTryingLine,
                     NativeTaskCardPresentation.stoppingBlockedLine, "Stop", "Couldn't finish",
                     "Research couldn't start.", "Writing couldn't start.", "Work couldn't start.",
                     NativeTaskWorkerFailures.noAnswerTryLater, NativeTaskWorkerFailures.noAnswerRetryStep,
                     NativeTaskWorkerFailures.tookTooLongMessage, NativeTaskWorkerFailures.lastTryUnsavedMessage,
                     NativeTaskWorkerFailures.conflictMessage, NativeTaskWorkerFailures.automaticRetryNote,
                     SavedWording.spoken(NativeTaskWorkerFailures.noAnswerTryLater)]
            + [NativeInferenceAdmission.AdmissionError.unavailable, .expired, .malformed].map(\.localizedDescription)
            + ["provider_response", "request_timeout", "previous_request_uncertain"].map { NativeTaskWorkerFailures.pauseMessage($0) }
            + actionableReasons.map(\.1)
        for line in lines {
            let lowered = line.lowercased()
            try require(!banned.contains { lowered.contains($0) }, "A changed line uses plain words: \(line)")
        }
    }
}
