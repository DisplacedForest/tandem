import Foundation
import GRDB

enum NativeAskedRequest {
    static let wordsLead = "The person's request, in their own words. It's the whole request, including anything they added at the end:"
    static let ruledOutLead = "What they said not to do. None of this may happen in this work:"

    static func words(_ typed: String?, beside description: String) -> String? {
        let text = typed?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty, text != description.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return wordsLead + "\n" + CompanionTalkTools.quoted(text)
    }

    static func ruledOut(_ refusals: NativeCarriedRefusals?) -> String? {
        guard let items = refusals?.items, !items.isEmpty else { return nil }
        return ruledOutLead + "\n" + items.map { "- " + CompanionTalkTools.quoted($0) }.joined(separator: "\n")
    }

    static func identity(_ base: NativeWorkerIdentity, payload: NativeResearchTaskPayload?, taskID: String, database: DatabaseQueue) -> NativeWorkerIdentity {
        guard let refusals = payload?.refusals else { return base }
        var identity = base
        identity.typed = typed(taskID: taskID, database: database)
        identity.ruledOut = ruledOut(refusals)
        return identity
    }

    static func typed(taskID: String, database: DatabaseQueue) -> String? {
        (try? database.read { db in
            guard let origin = try NativeInstructionUseStore.origin(db, taskID: taskID), try db.tableExists("native_conversation_turns") else { return nil }
            return try String.fetchOne(db, sql: """
                SELECT m.content FROM messages m JOIN native_conversation_turns t
                  ON t.conversation_id = m.conversation_id AND t.user_message_id = m.id
                WHERE m.conversation_id = ? AND m.id = ? AND m.role = 'user' AND json_extract(t.record_json, '$.preferenceEligible') = 1
                LIMIT 1
                """, arguments: [origin.conversationID, origin.userMessageID.uuidString])
        }) ?? nil
    }
}

extension NativeResearchTaskPayload {
    func reading(_ typed: String?) -> NativeResearchTaskPayload {
        guard refusals != nil, let words = NativeAskedRequest.words(typed, beside: query),
              NativeResourcePolicy.wireCost(words) <= NativeTaskStore.maximumCheckpointBytes - NativeTaskStore.maximumJSONBytes else { return self }
        var copy = self
        copy.deliverables.append(words)
        copy.words = words
        return copy
    }

    func crowds(instructions: String) -> Bool {
        guard let words, let contextTokens = nativeBinding?.contextTokens, contextTokens > 0 else { return false }
        let beside = NativeRulePrompt.requestBytes([NativeTaskGenerationMessage(role: "system", content: instructions), NativeTaskGenerationMessage(role: "user", content: query)])
        return NativeResourcePolicy.wireCost(words) > (NativeToolResultBudget.promptRoom(contextTokens, nativeBinding?.outputTokens) - beside) / 2
    }

    func key(_ attempt: String) -> String {
        words.map { piHash(Data((attempt + "\n" + $0).utf8)) } ?? attempt
    }
}

extension NativeCompanionRun {
    var askedSection: String {
        guard dot.readsMessage else { return "" }
        let ruledOut = NativeAskedRequest.ruledOut(dot.refusals).map { "\n\n" + $0 } ?? ""
        guard let words = NativeAskedRequest.words(typedRequest, beside: dot.assignment), let system = try? systemPrompt(finishing: false) else { return ruledOut }
        let binding = NativeTaskGenerationExchange.binding(of: task)
        let contextTokens = binding?.contextTokens ?? NativeDSHWorker.assumedContextTokens
        let room = NativeToolResultBudget.promptRoom(contextTokens, binding?.outputTokens ?? NativeDSHWorker.defaultOutputTokens(contextTokens: contextTokens))
        let beside = NativeRulePrompt.requestBytes([
            NativeTaskGenerationMessage(role: "system", content: system),
            NativeTaskGenerationMessage(role: "user", content: dot.assignment + ruledOut + NativeCompanionWorker.carriedSection(dot.carried)),
        ]) + ((try? JSONEncoder().encode(offered).count) ?? room)
        guard NativeResourcePolicy.wireCost(words) <= (room - beside) / 2 else { return ruledOut }
        return "\n\n" + words + ruledOut
    }

    func assignmentText(_ checkpoint: NativeCompanionCheckpoint) -> String {
        "Assignment:\n" + dot.assignment + askedSection + NativeCompanionWorker.carriedSection(dot.carried) + NativeCompanionPromise.note(checkpoint)
    }
}
