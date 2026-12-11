import Darwin
import Foundation
import GRDB

@MainActor
enum NativeReplyStopSelftest {
    typealias Rig = NativeWorkStopSelftest.Rig
    static let require = NativeTaskFixture.require

    @discardableResult
    static func turn(_ rig: Rig, _ index: Int = 0) throws -> NativeConversationTurn {
        let origin = rig.origins[index]
        var turn = NativeConversationTurn(id: UUID(), conversationID: origin.conversationID,
            userMessageID: origin.userMessageID, assistantMessageID: origin.assistantMessageID, mode: .chat,
            profile: "fixture", enabledToolIDs: [], persona: "", userScope: "", instructions: "",
            grounding: [], memorySettings: .fresh, createdAt: Date(), history: [])
        turn.state = .running
        turn.attempt = UUID()
        turn.ownerPID = getpid()
        turn.ownerBirth = NativeConversationTurn.processBirth(getpid())
        try rig.repository.database.write { db in try LocalChatRepository.writeTurn(turn, db: db) }
        return turn
    }

    static func saved(_ rig: Rig, _ turn: NativeConversationTurn) throws -> NativeConversationTurn? {
        try rig.repository.database.read { db in try LocalChatRepository.readTurn(turn.id, db: db) }
    }

    static func press(_ rig: Rig, _ index: Int = 0, by ender: ReplyEnder = .person) {
        rig.store.stopAnswer(rig.origins[index].assistantMessageID, by: ender)
    }

    static func run() async throws {
        try words()
        try await stopsItsWork()
        try await staysStoppingUntilConfirmed()
        try await onItsOwnKeepsGoing()
        try await toolRecordsOnItsOwn()
        try await earlierWorkUntouched()
        try await lateStartRefused()
        try await appInterruptStopsNothing()
        try await quitBeforeConfirmation()
        try await retryStartsNothingNew()
        print("NATIVE REPLY STOP SELFTEST OK")
    }

    static func words() throws {
        try require(NativeOnItsOwn.read("{\"on_its_own\": true}") && NativeOnItsOwn.read("Sure.\n{\"on_its_own\":true}\n")
                    && !NativeOnItsOwn.read("{\"on_its_own\": false}") && !NativeOnItsOwn.read("yes") && !NativeOnItsOwn.read("{\"on_its_own\": \"true\"}")
                    && !NativeOnItsOwn.read(""), "only a plain yes from the check counts as on its own")
        try require(CompanionCurrentWork.stopping(title: " Winter reading plan ") == "Stopping Winter reading plan"
                    && CompanionCurrentWork.stopping(title: "") == "Stopping", "the companion's line says the work is stopping")
    }

    static func stopsItsWork() async throws {
        let rig = try Rig()
        try await rig.start()
        let reference = try await rig.runningDocument()
        let turn = try turn(rig)
        press(rig)
        try require(try rig.saved(reference)?.cancelRequested == true && (try saved(rig, turn))?.state == .stopped
                    && (try saved(rig, turn))?.stoppedByPerson == true,
                    "Stopping the reply asks its work to stop in the same write")
        let ended = try await rig.harness.wait(seconds: 10) { try rig.engineState(reference) == "canceled" && rig.card()?.status == .stopped }
        let results = try rig.repository.messages(conversationID: rig.conversationID).filter { $0.contentType == .deliveredResult }
        try require(ended && results.isEmpty, "The work ends stopped and no document arrives: \(String(describing: rig.card()?.status))")
        await rig.stop()
    }

    static func staysStoppingUntilConfirmed() async throws {
        let rig = try Rig()
        try await rig.start()
        let reference = try await rig.runningDocument()
        try turn(rig)
        rig.gate[NativeWorkStopSelftest.down] = true
        press(rig)
        let stopping = try await rig.harness.wait(seconds: 5) { rig.card()?.status == .stopping }
        try await Task.sleep(for: .milliseconds(500))
        try require(stopping && rig.card()?.status == .stopping && (try rig.engineState(reference)) == "running",
                    "Until the stop is confirmed the card reads stopping, never stopped: \(String(describing: rig.card()?.status))")
        rig.gate[NativeWorkStopSelftest.down] = false
        let ended = try await rig.harness.wait(seconds: 10) { try rig.engineState(reference) == "canceled" && rig.card()?.status == .stopped }
        try require(ended, "Once confirmed it reads stopped")
        await rig.stop()
    }

    static func onItsOwnKeepsGoing() async throws {
        let rig = try Rig()
        try await rig.start()
        var origin = rig.origins[0]
        origin.onItsOwn = true
        let request = try NativeResearchTaskRequest(objective: "Winter reading notes", deliverables: ["One page"], workerType: "document", title: "Winter reading plan")
        let reference = try await rig.service.submit(origin: origin, request: request, profile: rig.harness.profile)
        let started = try await rig.harness.wait(seconds: 20) { rig.card()?.status == .working }
        try require(started && (try rig.saved(reference))?.origin.onItsOwn == true, "Work asked to run on its own is saved that way")
        try turn(rig)
        press(rig)
        try await Task.sleep(for: .milliseconds(500))
        try require(try rig.saved(reference)?.cancelRequested == false && (try rig.engineState(reference)) == "running" && rig.card()?.status == .working,
                    "Stopping the reply leaves work on its own running and findable: \(String(describing: rig.card()?.status))")
        rig.store.cancelNativeTask(reference.id.uuidString)
        let ended = try await rig.harness.wait(seconds: 10) { try rig.engineState(reference) == "canceled" && rig.card()?.status == .stopped }
        try require(ended, "Its own Stop stops it")
        await rig.stop()
    }

    static func toolRecordsOnItsOwn() async throws {
        let asked = CompanionTalkBox(0)
        let agree: @Sendable () async -> Bool = { asked.value += 1; return true }
        let disagree: @Sendable () async -> Bool = { asked.value += 1; return false }
        for (index, check, says, expected) in [(0, Optional(agree), true, true), (1, Optional(disagree), true, false), (2, Optional(agree), false, false),
                                               (3, nil as (@Sendable () async -> Bool)?, true, false)] {
            let rig = try Rig(origins: 4)
            try await rig.start()
            let before = asked.value
            let tool = NativeTaskTools.definition(service: rig.service, origin: rig.origins[index], profile: rig.harness.profile,
                                                  onItsOwn: check, didSave: { _ in })
            var arguments: [String: NativeJSONValue] = ["worker_type": .string("document"), "objective": .string("Winter reading notes"),
                                                        NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)]
            if says { arguments[NativeOnItsOwn.argument] = .bool(true) }
            _ = try await tool.execute(arguments)
            let saved = try rig.repository.taskReferences(conversationID: rig.conversationID)
            try require(saved.count == 1 && (saved[0].origin.onItsOwn == true) == expected && (asked.value - before == (says && check != nil ? 1 : 0)),
                        "On its own is saved only when the model says so and the app's check of the typed message agrees (case \(index)): \(String(describing: saved.first?.origin.onItsOwn))")
            await rig.stop()
        }
        let failing = NativeOnItsOwn.check(said: "Write it while I keep talking", ask: { _ in throw NativeChatClient.ClientError.server("down") })
        let unclear = NativeOnItsOwn.check(said: "Write it while I keep talking", ask: { _ in "I can't tell." })
        let yes = NativeOnItsOwn.check(said: "Write it while I keep talking", ask: { messages in NativeOnItsOwn.asks(messages) ? "{\"on_its_own\": true}" : "" })
        let slow = NativeOnItsOwn.check(said: "Write it while I keep talking", ask: { _ in
            try await Task.sleep(for: .seconds(NativeOnItsOwn.seconds + 30))
            return "{\"on_its_own\": true}"
        })
        let began = ContinuousClock.now
        let late = await slow?() ?? true
        try require(!late && began.duration(to: .now) < .seconds(8),
                    "A check that takes too long is no, and it gives up well inside the time a start may take")
        let failed = await failing?() ?? true
        let unsure = await unclear?() ?? true
        let agreed = await yes?() ?? false
        try require(!failed && !unsure && agreed && NativeOnItsOwn.check(said: "  ", ask: { _ in "{\"on_its_own\": true}" }) == nil
                    && NativeOnItsOwn.check(said: "Write it", ask: nil) == nil,
                    "A check that fails or is unclear is no, and a turn with no typed message is never on its own")
    }

    static func earlierWorkUntouched() async throws {
        let rig = try Rig(origins: 2)
        try await rig.start()
        let earlier = try await rig.runningDocument(0)
        try turn(rig, 1)
        press(rig, 1)
        try await Task.sleep(for: .milliseconds(500))
        try require(try rig.saved(earlier)?.cancelRequested == false && (try rig.engineState(earlier)) == "running" && rig.card(0)?.status == .working,
                    "Work from an earlier reply is untouched by Stop on the current one")
        await rig.stop()
    }

    static func lateStartRefused() async throws {
        let rig = try Rig()
        try await rig.start()
        try turn(rig)
        press(rig)
        var refused = false
        do { _ = try await rig.document() } catch NativeTaskError.replyStopped { refused = true }
        try require(refused && (try rig.repository.taskReferences(conversationID: rig.conversationID)).isEmpty && (try rig.engineStates()).isEmpty,
                    "A start from the stopped reply that lands after the press is not saved and does not run")
        await rig.stop()
    }

    static func appInterruptStopsNothing() async throws {
        let rig = try Rig()
        try await rig.start()
        let reference = try await rig.runningDocument()
        let turn = try turn(rig)
        press(rig, by: .app)
        try await Task.sleep(for: .milliseconds(500))
        try require((try saved(rig, turn))?.state == .stopped && (try saved(rig, turn))?.stoppedByPerson != true
                    && (try rig.saved(reference))?.cancelRequested == false && (try rig.engineState(reference)) == "running" && rig.card()?.status == .working,
                    "A reply the app interrupts stops no work, and the work can be found")
        await rig.stop()
    }

    static func quitBeforeConfirmation() async throws {
        let file = try NativeWorkStopSelftest.savedFile()
        let first = try Rig(saved: file)
        try await first.start()
        let reference = try await first.runningDocument()
        try turn(first)
        first.gate[NativeWorkStopSelftest.down] = true
        press(first)
        try require(try first.saved(reference)?.cancelRequested == true, "The stop is saved before the app is quit")
        await first.stop()
        let reopened = try Rig(saved: file, reopening: first)
        try await reopened.start()
        let ended = try await reopened.harness.wait(seconds: 15) { try reopened.engineState(reference) == "canceled" && reopened.card()?.status == .stopped }
        try require(ended, "After reopening the work ends stopped with no further press: \(String(describing: reopened.card()?.status))")
        await reopened.stop()
    }

    static func retryStartsNothingNew() async throws {
        let rig = try Rig(origins: 2)
        try await rig.start()
        let reference = try await rig.runningDocument(0)
        let stopped = try turn(rig, 0)
        press(rig, 0)
        _ = try await rig.harness.wait(seconds: 10) { try rig.engineState(reference) == "canceled" }
        try rig.repository.retryTurn(stopped.id, profile: stopped.profile)
        let again = try await rig.document(0)
        try require(again.id == reference.id && again.cancelRequested && (try rig.engineStates()) == ["canceled"]
                    && (try saved(rig, stopped))?.stoppedByPerson == nil,
                    "After a stop that cancelled the work, trying again starts nothing new: \(try rig.engineStates())")
        let bare = try turn(rig, 1)
        press(rig, 1)
        try rig.repository.retryTurn(bare.id, profile: bare.profile)
        let made = try await rig.document(1)
        let same = try await rig.document(1)
        try require(made.id == same.id && (try rig.repository.taskReferences(conversationID: rig.conversationID)).count == 2,
                    "After a stop where nothing was cancelled, trying again does not make a second copy")
        await rig.stop()
    }
}
