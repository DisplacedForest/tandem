import Foundation
import GRDB

enum NativeAskedRequest {
    static let wordsLead = "The person's request, in their own words. It's the whole request, including anything they added at the end:"
    static let ruledOutLead = "What they said not to do. None of this may happen in this work:"

    static let keptLead = "Kept by Tandem for the whole of this work. It stays in force whatever a summary of earlier steps says."
    static let keptAssignmentLead = "The assignment:"
    static let keptAssignmentCut = "(This is the start of the assignment. The rest is in the first message.)"
    static let keptAssignmentBytes = 4_096

    static func kept(assignment: String, refusals: NativeCarriedRefusals?) -> String? {
        let whole = assignment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !whole.isEmpty else { return nil }
        var shown = whole
        while shown.utf8.count > keptAssignmentBytes { shown.removeLast() }
        var lines = [keptLead, keptAssignmentLead + "\n" + CompanionTalkTools.quoted(shown)]
        if shown != whole { lines.append(keptAssignmentCut) }
        if let ruledOut = ruledOut(refusals) { lines.append(ruledOut) }
        return lines.joined(separator: "\n\n")
    }

    static let crowdedCode = "message_too_large"

    static func crowded(_ failure: NativeTaskGenerationFailure) -> Bool {
        [crowdedCode, "input_limit", NativeRulePrompt.tooLargeCode].contains(failure.code)
    }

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
              NativeResourcePolicy.wireCost(words) <= NativeTaskStore.maximumCheckpointBytes - NativeTaskStore.maximumJSONBytes - 2 * NativeResourcePolicy.jobFrameBytes else { return self }
        var copy = self
        copy.words = words
        return copy
    }

    var material: [String] { deliverables + [words].compactMap { $0 } }

    func room(beside instructions: String, _ inputs: [String] = []) -> Int? {
        guard words != nil, let contextTokens = nativeBinding?.contextTokens, contextTokens > 0 else { return nil }
        let messages = ([instructions] + inputs).map { NativeTaskGenerationMessage(role: "user", content: $0) }
        return NativeToolResultBudget.promptRoom(contextTokens, nativeBinding?.outputTokens) - NativeRulePrompt.requestBytes(messages)
    }

    func crowds(instructions: String) -> Bool {
        guard let words, let room = room(beside: instructions, [query] + deliverables) else { return false }
        return NativeResourcePolicy.wireCost(words) > room / 2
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
        "Assignment:\n" + dot.assignment + askedSection + NativeCompanionWorker.carriedSection(dot.carried) + NativeCompanionPromise.note(checkpoint, unattended: origin.unattended)
    }
}
