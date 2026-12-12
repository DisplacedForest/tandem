import Foundation

@MainActor
enum NativeChatKeptStateSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Kept after a summary: " + message) }
    }

    static func effect(_ function: String, _ target: String?, _ state: NativeEffectState, at offset: TimeInterval, receipt: NativeJSONValue? = nil,
                       arguments: String = "{}", conversation: String = "garden") -> NativeEffectRecord {
        let stamp = Date(timeIntervalSince1970: 1_800_000_000 + offset)
        return NativeEffectRecord(proposal: proposal(function, target, arguments: arguments, conversation: conversation), digest: UUID().uuidString, state: state, decisionID: nil,
                                  decisionReply: nil, receipt: receipt, modelClaim: nil, createdAt: stamp, updatedAt: stamp)
    }

    static func proposal(_ function: String, _ target: String?, arguments: String = "{}", conversation: String) -> NativeEffectProposal {
        NativeEffectProposal(id: UUID().uuidString, taskID: "turn:" + UUID().uuidString, generation: 1, toolID: "folder-files", function: function,
                             argumentsJSON: arguments, target: target, action: .fileEdits, rulesRevision: 0, grantsRevision: 0,
                             conversationID: conversation, expiresAtMilliseconds: Int64((Date().timeIntervalSince1970 + 600) * 1000), idempotencyKey: UUID().uuidString)
    }

    static func run() throws {
        try block()
        try request()
    }

    static func block() throws {
        let effects = [effect("write_file", "notes/march.txt", .completed, at: 10), effect("write_file", "notes/may.txt", .uncertain, at: 20),
                       effect("move_to_trash", "notes/old.txt", .declined, at: 30), effect("write_file", "notes/march.txt", .completed, at: 40),
                       effect("write_file", "notes/never.txt", .uncertain, at: 50, receipt: .object(["observed": .string("absent")])),
                       effect("run_command", "make tidy", .completed, at: 60, receipt: .object(["exit_code": .number(1)]))]
        let kept = NativeChatKeptState.block(effects: effects) ?? ""
        try require(kept.hasPrefix(NativeChatKeptState.lead + "\n\n" + NativeChatKeptState.touchedLead), "the block says it comes from the app's own records")
        try require(kept.contains("- write_file: notes/may.txt" + NativeChatKeptState.unknownNote) && kept.contains("- run_command: make tidy" + NativeChatKeptState.unknownNote)
                    && kept.contains("- write_file: notes/march.txt\n") && kept.components(separatedBy: "notes/march.txt").count == 2,
                    "a change is listed once, and one whose outcome is unknown or that failed is never listed as done: \(kept)")
        try require(!kept.contains("old.txt") && !kept.contains("never.txt"), "an action that was declined, or is known not to have happened, is not listed")
        let reminders = [effect("apple_reminders_create", "Personal", .uncertain, at: 70, arguments: "{\"list\":\"Personal\",\"title\":\"Buy milk\"}"),
                         effect("apple_reminders_create", "Personal", .completed, at: 80, arguments: "{\"list\":\"Personal\",\"title\":\"Call dentist\"}")]
        let listed = NativeChatKeptState.block(effects: reminders) ?? ""
        try require(listed.components(separatedBy: "apple_reminders_create").count == 3 && listed.contains(NativeChatKeptState.unknownNote),
                    "two different things done with the same tool in the same place stay two entries, each with its own outcome: \(listed)")
        let moves = [effect("move_path", nil, .uncertain, at: 90, arguments: "{\"from\":\"notes/a.txt\",\"to\":\"archive/a.txt\"}"),
                     effect("move_path", nil, .completed, at: 95, arguments: "{\"from\":\"notes/b.txt\",\"to\":\"archive/b.txt\"}")]
        let moved = NativeChatKeptState.block(effects: moves) ?? ""
        try require(moved.contains("- move_path: from notes/a.txt, to archive/a.txt" + NativeChatKeptState.unknownNote) && moved.hasSuffix("- move_path: from notes/b.txt, to archive/b.txt"),
                    "an action with no single target is named by what it was given, so two moves stay two entries with their own outcomes: \(moved)")
        try require(NativeChatKeptState.block(effects: []) == nil && NativeChatKeptState.block(effects: [effect("write_file", "a", .declined, at: 1)]) == nil,
                    "with nothing to say there is no block")
        let many = (0..<30).map { effect("write_file", "notes/file-\($0).txt", .completed, at: Double($0)) }
        let capped = NativeChatKeptState.block(effects: many) ?? ""
        try require(capped.contains("(10 earlier ones are left out.)") && capped.contains("file-29.txt") && capped.contains("file-10.txt") && !capped.contains("file-9.txt")
                    && capped.utf8.count < NativeChatKeptState.entryLimit * 80 + 1_024,
                    "the block is capped, keeps the latest changes and counts what it leaves out: \(capped.utf8.count)")
        try require(NativeChatKeptState.joined(summary: "Earlier talk.", kept: nil) == "Earlier talk." && NativeChatKeptState.joined(summary: "Earlier talk.", kept: kept) == "Earlier talk.\n\n" + kept,
                    "the block comes after the summary, and without one the summary is as it was")
    }

    static func request() throws {
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository)
        store.ensureVeraThread()
        var messages: [Message] = []
        for (index, text) in ["Sort the seed notes by month.", "Done, I wrote march.txt.", "Now the tools list.", "Here it is.", "What's left?"].enumerated() {
            messages.append(Message(role: index % 2 == 0 ? .user : .assistant, text: text))
        }
        for id in ["garden", "kitchen"] { try repository.saveConversation(Conversation(id: id, title: id, messages: [], updatedAt: Date())) }
        for (index, message) in messages.enumerated() { try repository.saveMessage(message, conversationID: "garden", ordinal: index) }
        let first = UUID().uuidString
        let second = UUID().uuidString
        try repository.database.write { db in
            for (turn, user, assistant) in [(first, messages[0], messages[1]), (second, messages[2], messages[3])] {
                try db.execute(sql: """
                    INSERT INTO native_conversation_turns (id, conversation_id, user_message_id, assistant_message_id, mode, state, created_at, record_json)
                    VALUES (?, 'garden', ?, ?, 'chat', 'complete', 0, '{}')
                    """, arguments: [turn, user.id.uuidString, assistant.id.uuidString])
            }
        }
        store.conversations.append(Conversation(id: "garden", title: "Garden", messages: messages, updatedAt: Date()))
        try require(store.summarizedRequest(messages, conversationID: "garden").summary == nil, "a chat with no summary gets no block and its request is unchanged")
        store.chatCheckpoints["garden"] = NativeChatCheckpoint(conversationID: "garden", lastMessageID: messages[1].id, summary: "Earlier talk.", createdAt: Date())
        try require(store.summarizedRequest(messages, conversationID: "garden").summary == "Earlier talk.", "a summarized chat where nothing was changed sends the summary as it was")
        let ledger = NativeEffectLedgerStore(database: repository.database)
        func record(_ target: String, turn: String?, conversation: String = "garden") throws {
            var made = proposal("write_file", target, arguments: "{\"path\":\"" + target + "\"}", conversation: conversation)
            made.turnID = turn
            _ = try ledger.propose(made)
        }
        try record("notes/march.txt", turn: first)
        try record("notes/pending.txt", turn: first)
        try record("notes/recent.txt", turn: second)
        try record("notes/elsewhere.txt", turn: first, conversation: "kitchen")
        try record("notes/loose.txt", turn: nil)
        try repository.database.write { db in
            try db.execute(sql: "UPDATE native_effect_ledger SET state = 'completed' WHERE target != 'notes/pending.txt'")
        }
        let made = store.summarizedRequest(messages, conversationID: "garden")
        try require(made.messages.map(\.id) == messages.dropFirst(2).map(\.id) && made.summary?.hasPrefix("Earlier talk.\n\n" + NativeChatKeptState.lead) == true
                    && made.summary?.contains("- write_file: notes/march.txt") == true,
                    "after a summary the request carries the summary, then the changes the app has on record, then the recent messages: \(made.summary ?? "")")
        try require(made.summary?.contains("elsewhere.txt") == false && made.summary?.contains("pending.txt") == false && made.summary?.contains("loose.txt") == false,
                    "changes from another conversation, actions that never finished, and actions no reply here made are not listed")
        try require(made.summary?.contains("recent.txt") == false, "a change made in a reply the model can still see is not listed")
        try require(store.chatCheckpoints["garden"]?.summary == "Earlier talk.", "the saved summary, the one a person can open, is unchanged")
        let rebuilt = messages.map { old -> Message in
            var copy = Message(role: old.role, text: old.text)
            copy.id = old.id
            copy.createdAt = Date().addingTimeInterval(-50_000)
            return copy
        }
        try require(store.summarizedRequest(rebuilt, conversationID: "garden").summary == made.summary,
                    "which changes are listed depends on which reply made them, not on any message's time, so a queued follow-up or a rebuilt request changes nothing")
        store.chatCheckpoints["garden"] = NativeChatCheckpoint(conversationID: "garden", lastMessageID: messages[3].id, summary: "Later talk.", createdAt: Date())
        let wider = store.summarizedRequest(messages, conversationID: "garden").summary ?? ""
        try require(wider.contains("notes/march.txt") && wider.contains("notes/recent.txt"), "when the summary reaches further, the changes from those replies are listed too")
        if let thread = store.veraThreadID {
            try require(store.keptChatState(through: messages[1].id, conversationID: thread) == nil, "a conversation that does not hold those messages gets nothing from them")
        }
    }
}
