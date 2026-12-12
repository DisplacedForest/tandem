import Foundation

@MainActor
enum NativeInterruptedHistorySelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Interrupted reply kept: " + message) }
    }

    static func step(_ id: String, request: String = "{\"shelf\":\"north\"}", result: String?, state: NativeToolActivityState,
                     unconfirmed: Bool? = nil, round: Int = 1) -> NativeToolActivity {
        var made = NativeToolActivity(id: id, toolID: "shelf", name: "shelf_lookup", title: "Look up a shelf", round: round, request: request,
                                      result: result, state: state, confirmationRequired: false)
        made.unconfirmed = unconfirmed
        return made
    }

    static func stopped(_ text: String, _ steps: [NativeToolActivity]) -> Message {
        var reply = Message(role: .assistant, text: text, toolActivities: steps)
        reply.state = .interrupted
        reply.failure = ReplyStatus.stopped
        return reply
    }

    static func request(_ messages: [Message], current: Message, kept: Set<UUID>, keeps: NativeKeptExchange = .text) -> [NativeChatMessage] {
        let history = NativeTurnHistoryMessage.snapshot(messages, current: current, kept: kept, keeps: keeps)
        return NativeChatHistoryBuilder.build(messages: history.map(\.message), systemPrompt: "Rules.")
    }

    static func paired(_ messages: [NativeChatMessage]) -> Bool {
        var open: [String] = []
        for message in messages {
            if message.role == "assistant", !message.toolCalls.isEmpty {
                guard open.isEmpty else { return false }
                open = message.toolCalls.map(\.id)
            } else if message.role == "tool" {
                guard let id = message.toolCallID, open.first == id else { return false }
                open.removeFirst()
            } else if !open.isEmpty {
                return false
            }
        }
        return open.isEmpty
    }

    static func run() throws {
        try kept()
        try left()
        try shapes()
        try noted()
        try work()
        try marker()
    }

    static func kept() throws {
        let asked = Message(role: .user, text: "How many trays are on the north shelf?")
        let found = step("call-1", result: "{\"trays\":41}", state: .succeeded)
        let reply = stopped("The north shelf has", [found])
        let next = Message(role: .user, text: "What did that lookup return?")
        let sent = request([asked, reply], current: next, kept: [reply.id])
        try require(sent.map(\.role) == ["system", "user", "assistant", "tool", "assistant", "user"],
                    "the next request keeps his message, the call with its result, and the text so far: \(sent.map(\.role))")
        try require(sent[1].content == asked.text && sent[2].toolCalls.map(\.id) == ["call-1"] && sent[3].content == "{\"trays\":41}"
                    && sent[3].toolCallID == "call-1" && sent[4].content == "The north shelf has" && sent[5].content == next.text,
                    "a finished lookup is sent with its real result, and the request ends on his new message")
        try require(paired(sent), "every call sent has exactly one result")
        let today = request([asked, reply], current: next, kept: [])
        try require(today.map(\.role) == ["system", "user"] && today[1].content == next.text, "a reply whose turn isn't marked is left out with its message, as before")
        let companion = request([asked, reply], current: next, kept: [reply.id], keeps: .calls)
        try require(companion.map(\.role) == ["system", "user", "assistant", "tool", "user"] && !companion.contains { $0.content.contains("The north shelf has") },
                    "in the companion conversation the kept exchange has its call and result and no reply text")
        let long = stopped(String(repeating: "Trays and shelves. ", count: 400), [found])
        for ceiling in [600, 2_000, 9_000] {
            let history = NativeTurnHistoryMessage.snapshot([asked, long], current: next, kept: [long.id])
            let trimmed = NativeChatHistoryBuilder.build(messages: history.map(\.message), systemPrompt: "Rules.", contextCeiling: ceiling)
            try require(paired(trimmed) && trimmed.last?.content == next.text, "after trimming to \(ceiling), calls are still paired and the request ends on his message")
        }
    }

    static func left() throws {
        let asked = Message(role: .user, text: "Log the delivery and check the shelf.")
        let next = Message(role: .user, text: "Did that go through?")
        let handed = step("call-2", request: "{\"item\":\"trays\"}", result: "{\"error\":\"Stopped before a result was confirmed\"}", state: .failed, unconfirmed: true)
        let notHanded = step("call-3", result: "{\"error\":\"Stopped before a result was confirmed\"}", state: .failed)
        let half = step("call-4", request: "{\"shelf\":\"nor", result: "{\"error\":\"Stopped before a result was confirmed\"}", state: .failed)
        let unfinished = step("call-5", result: nil, state: .pending)
        let reply = stopped("", [handed, notHanded, half, unfinished])
        let sent = request([asked, reply], current: next, kept: [reply.id])
        let results = sent.filter { $0.role == "tool" }
        try require(sent.first { !$0.toolCalls.isEmpty }?.toolCalls.map(\.id) == ["call-2", "call-3"] && results.map(\.toolCallID) == ["call-2", "call-3"],
                    "a step whose arguments didn't arrive whole and a step with no saved result are not in the request")
        try require(results[0].content.contains("\"" + NativeInterruptedHistory.mark + "\":true") && results[0].content.contains("Stopped before a result was confirmed")
                    && !results[1].content.contains(NativeInterruptedHistory.mark),
                    "a change that was handed over keeps its mark, and one that wasn't is sent as stopped without it")
        try require(results.allSatisfy { !$0.content.lowercased().contains("succeeded") && !$0.content.lowercased().contains("did not run") },
                    "neither is sent as having run or as not having run")
        try require(paired(sent) && sent.last?.content == next.text, "calls stay paired with nothing of the assistant's after them")
        let nothing = stopped("", [])
        let withdrawn = request([asked, nothing], current: next, kept: [nothing.id])
        try require(withdrawn.map(\.role) == ["system", "user"] && withdrawn[1].content == next.text,
                    "a reply saved interrupted with no text and no steps adds nothing to the request")
        let onlyHalf = stopped("", [half, unfinished])
        try require(request([asked, onlyHalf], current: next, kept: [onlyHalf.id]).map(\.role) == ["system", "user"],
                    "and so does one whose only steps can't be sent")
    }

    static func shapes() throws {
        let block = stopped("Here is the first part.\n\n" + NativeToolLoop.unfinishedLead + " I ran out of steps.", [])
        try require(NativeInterruptedHistory.shaped(block, keeps: .text)?.text == "Here is the first part.", "text the app wrote into a reply is not passed on as the assistant's words")
        try require(NativeInterruptedHistory.shaped(block, keeps: .calls) == nil, "with calls only and no steps there is nothing to keep")
        let complete = Message(role: .assistant, text: "Done.")
        try require(NativeInterruptedHistory.shaped(complete, keeps: .text) == nil && NativeInterruptedHistory.shaped(Message(role: .user, text: "hi"), keeps: .text) == nil,
                    "only an interrupted reply is reshaped")
        try require(NativeInterruptedHistory.whole("{}") && NativeInterruptedHistory.whole("{\"a\":[1,2]}") && !NativeInterruptedHistory.whole("{\"a\":")
                    && !NativeInterruptedHistory.whole("[1]") && !NativeInterruptedHistory.whole(""), "arguments count as whole only when they read as one object")
        let plain = step("call-6", result: "It may have been logged.", state: .failed, unconfirmed: true)
        try require(NativeInterruptedHistory.result(plain) == "{\"" + NativeInterruptedHistory.mark + "\":true}", "a saved result that isn't an object still carries the mark")
        let saidNothing = step("call-7", result: "{\"started\":false}", state: .succeeded)
        try require(NativeInterruptedHistory.result(saidNothing) == "{\"started\":false}", "a saved result is passed on exactly as saved, with no claim added")
    }

    static func noted() throws {
        let asked = Message(role: .user, text: "Write the guide.")
        let reply = stopped("Here is the guide. First,", [])
        let next = Message(role: .user, text: "What did I just ask you?")
        let history = NativeTurnHistoryMessage.snapshot([asked, reply], current: next, kept: [reply.id])
        try require(NativeInterruptedHistory.note(history, current: next.id) == NativeInterruptedHistory.stoppedNote + NativeInterruptedHistory.noteTail,
                    "the request after a stopped reply is told the previous reply was stopped before it finished")
        var broke = reply
        broke.failure = "The connection was lost."
        let failed = NativeTurnHistoryMessage.snapshot([asked, broke], current: next, kept: [broke.id])
        try require(NativeInterruptedHistory.note(failed, current: next.id) == NativeInterruptedHistory.failedNote + NativeInterruptedHistory.noteTail, "and after a failed one, that it failed")
        let answered = Message(role: .assistant, text: "You asked for the guide.")
        let later = Message(role: .user, text: "Thanks.")
        let moved = NativeTurnHistoryMessage.snapshot([asked, reply, next, answered], current: later, kept: [reply.id])
        try require(NativeInterruptedHistory.note(moved, current: later.id) == nil && moved.contains { $0.interrupted == .stopped },
                    "once a complete reply follows, the note is gone, while the kept exchange stays in history")
        try require(NativeInterruptedHistory.note(history, current: next.id, directlyAfter: .some(UUID())) == nil
                    && NativeInterruptedHistory.note(history, current: next.id, directlyAfter: .some(nil)) == nil
                    && NativeInterruptedHistory.note(history, current: next.id, directlyAfter: .some(reply.id)) != nil,
                    "when a later exchange was left out of history, the note is not repeated on the request after it")
        var first = step("call-12", result: NativeInterruptedHistory.stoppedWork, state: .succeeded)
        var second = step("call-13", result: NativeInterruptedHistory.askedWork, state: .succeeded)
        first = NativeToolActivity(id: first.id, toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: "Start work", round: 1,
                                   request: first.request, result: first.result, state: .succeeded, confirmationRequired: false)
        second = NativeToolActivity(id: second.id, toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: "Start work", round: 1,
                                    request: second.request, result: second.result, state: .succeeded, confirmationRequired: false)
        let mixed = stopped("", [first, second])
        let split = NativeTurnHistoryMessage.snapshot([asked, mixed], current: next, kept: [mixed.id])
        try require(NativeInterruptedHistory.note(split, current: next.id, messages: split.map(\.message))
                    == NativeInterruptedHistory.stoppedNote + NativeInterruptedHistory.askedNote + NativeInterruptedHistory.noteTail,
                    "when some of the reply's work has not confirmed it stopped, the note makes only the weaker statement")
        var acted = reply
        acted.failure = ReplyStatus.stoppedAfterAction
        try require(NativeInterruptedHistory.end(acted) == .stopped, "a reply the person stopped after an action is told as stopped, not failed")
        try require(NativeInterruptedHistory.note(NativeTurnHistoryMessage.snapshot([asked, reply], current: next, kept: []), current: next.id) == nil
                    && NativeInterruptedHistory.note(NativeTurnHistoryMessage.snapshot([asked, answered], current: later), current: later.id) == nil,
                    "an unmarked or finished reply gets no note")
        let sent = NativeChatHistoryBuilder.build(messages: history.map(\.message), systemPrompt: "Rules.")
        try require(!sent.contains { $0.role != "system" && ($0.content.contains(NativeInterruptedHistory.stoppedNote) || $0.content.contains("stopped before")) },
                    "the note is never part of the assistant's words or the conversation")
        let note = NativeInterruptedHistory.stoppedNote + NativeInterruptedHistory.noteTail
        let carried = NativeInterruptedHistory.beside(sent, note: note)
        try require(carried.last?.role == "user" && carried.last?.content == "What did I just ask you?\n\n" + note
                    && carried.dropLast().elementsEqual(sent.dropLast(), by: { $0.role == $1.role && $0.content == $1.content })
                    && !carried.contains { $0.role == "system" && $0.content.contains("stopped before") },
                    "the note rides beside the latest message of that request, once, and nowhere else")
        try require(NativeInterruptedHistory.beside(sent, note: nil).last?.content == "What did I just ask you?", "with no note the request is unchanged")
        let bare = NativeInterruptedHistory.without(carried, note: note)
        try require(bare.elementsEqual(sent, by: { $0.role == $1.role && $0.content == $1.content })
                    && NativeInterruptedHistory.without(sent, note: note).last?.content == sent.last?.content,
                    "the note comes off exactly, so the summary step sees the message as typed, and a request without it is left alone")
        let both = NativePreferenceBeside.attached(carried, preferences: ["Answer in metric units."])
        try require(NativePreferenceBeside.detached(both, preferences: ["Answer in metric units."]).last?.content == carried.last?.content,
                    "saved preferences still attach and detach cleanly around the note")
        var start = step("call-11", result: NativeInterruptedHistory.stoppedWork, state: .succeeded)
        start = NativeToolActivity(id: start.id, toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: "Start work", round: 1,
                                   request: start.request, result: start.result, state: .succeeded, confirmationRequired: false)
        let worked = stopped("", [start])
        let after = NativeTurnHistoryMessage.snapshot([asked, worked], current: next, kept: [worked.id])
        try require(NativeInterruptedHistory.note(after, current: next.id, messages: after.map(\.message))
                    == NativeInterruptedHistory.stoppedNote + NativeInterruptedHistory.workNote + NativeInterruptedHistory.noteTail,
                    "when the stopped reply had started work that was stopped, the note says so")
        for text in [NativeInterruptedHistory.stoppedNote, NativeInterruptedHistory.failedNote, NativeInterruptedHistory.workNote, NativeInterruptedHistory.noteTail] {
            try require(!text.contains("\u{2014}") && !text.contains(" I ") && !text.hasPrefix("I ") && !text.localizedCaseInsensitiveContains("vera"), "the note is plain and not in the first person")
        }
        let old = try JSONDecoder().decode(NativeTurnHistoryMessage.self, from: JSONSerialization.data(withJSONObject: [
            "id": UUID().uuidString, "role": "assistant", "text": "Earlier.", "attachments": [Any](), "activities": [Any]()]))
        try require(old.interrupted == nil, "history saved before this reads back with no mark")
    }

    static func work() throws {
        let asked = Message(role: .user, text: "Write the guide as a document.")
        var start = step("call-9", request: "{\"title\":\"Tomato guide\"}", result: "{\"message\":\"Saved.\"}", state: .succeeded)
        start = NativeToolActivity(id: start.id, toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: "Start work", round: 1,
                                   request: start.request, result: start.result, state: .succeeded, confirmationRequired: false)
        let lookup = step("call-10", result: "{\"trays\":41}", state: .succeeded)
        let reply = stopped("On it.", [start, lookup])
        let next = Message(role: .user, text: "Is it on its way?")
        let history = NativeTurnHistoryMessage.snapshot([asked, reply], current: next, kept: [reply.id])
        func results(_ started: [String?]?) -> [String] {
            NativeInterruptedHistory.settled(history.map(\.message), history: history) { _ in started }
                .first { $0.id == reply.id }?.toolActivities.map { $0.result ?? "" } ?? []
        }
        try require(results([NativeInterruptedHistory.stoppedWork]) == [NativeInterruptedHistory.stoppedWork, "{\"trays\":41}"],
                    "work that was started and then stopped with the reply is sent as started and stopped, and other steps keep their saved results")
        try require(results([nil]) == ["{\"message\":\"Saved.\"}", "{\"trays\":41}"], "work still running or finished keeps its saved result")
        try require(results(nil) == ["{\"message\":\"Saved.\"}", "{\"trays\":41}"] && results([NativeInterruptedHistory.stoppedWork, NativeInterruptedHistory.stoppedWork]) == results(nil),
                    "when the work's record can't be found, or doesn't line up with the steps, the saved result stands")
        let made = try OngoingWorkFixture.reference(conversationID: "c", title: "Tomato guide", state: "canceled")
        func placed(_ source: NativeTaskReference, cancel: Bool) -> NativeTaskReference {
            NativeTaskReference(id: source.id, origin: NativeTaskOrigin(conversationID: "c", userMessageID: asked.id, assistantMessageID: reply.id),
                                engine: source.engine, request: source.request, createRequest: source.createRequest, body: source.body, profile: nil,
                                remoteTaskID: source.remoteTaskID, deliveryState: .accepted, cancelRequested: cancel, cancelDelivered: false,
                                lastDeliveryError: nil, snapshot: source.snapshot)
        }
        let running = try OngoingWorkFixture.reference(conversationID: "c", title: "Tomato guide", state: "running")
        let finished = try OngoingWorkFixture.reference(conversationID: "c", title: "Tomato guide", state: "completed")
        try require(NativeInterruptedHistory.started(by: reply.id, in: [placed(made, cancel: false)]) == [NativeInterruptedHistory.stoppedWork]
                    && NativeInterruptedHistory.started(by: reply.id, in: [placed(running, cancel: true)]) == [NativeInterruptedHistory.askedWork]
                    && NativeInterruptedHistory.started(by: reply.id, in: [placed(running, cancel: false)]) == [nil]
                    && NativeInterruptedHistory.started(by: reply.id, in: [placed(finished, cancel: false)]) == [nil]
                    && NativeInterruptedHistory.started(by: reply.id, in: [placed(finished, cancel: true)]) == [nil]
                    && NativeInterruptedHistory.started(by: reply.id, in: [made]) == nil,
                    "canceled work is stopped, work told to stop that hasn't confirmed says only that, finished work keeps its result, and work from another reply is never used")
        try require(!NativeInterruptedHistory.stoppedWork.contains(" I ") && !NativeInterruptedHistory.stoppedWork.contains("\u{2014}"), "the result is a plain fact, not a sentence in anyone's voice")
    }

    static func marker() throws {
        let turn = NativeConversationTurn(id: UUID(), conversationID: "c", userMessageID: UUID(), assistantMessageID: UUID(), mode: .chat, profile: "default",
                                          enabledToolIDs: [], persona: "", userScope: "", instructions: "", projectName: nil, grounding: [],
                                          memorySettings: .fresh, createdAt: Date(), history: [])
        try require(turn.keptExchange == .text, "a turn created now is marked")
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(turn)) as? [String: Any] ?? [:]
        object.removeValue(forKey: "keptExchange")
        let old = try JSONDecoder().decode(NativeConversationTurn.self, from: JSONSerialization.data(withJSONObject: object))
        try require(old.keptExchange == nil && NativeInterruptedHistory.marked([old, turn]) == [turn.assistantMessageID],
                    "a turn saved before this has no marker, so its reply stays out")
    }
}
