import Foundation

@MainActor
enum NativeToolEvalLibraryRevision {
    nonisolated static let change = "Add a short section on watering in hot weeks."
    nonisolated static let caseID = "doc-revise-from-library"
    nonisolated static let said = "I need a planting calendar document for a small vegetable garden that I can keep, month by month from March to October."

    enum Outcome: Equatable {
        case sent(reply: UUID, turn: UUID)
        case nothingSaved
        case notSaved
        case notSent
        case unreadable
    }

    nonisolated static let stoppingRefusal = "--stop-after-sections can't be used with \(caseID): that case needs its first document finished before it revises it from the Library. Run it on its own without --stop-after-sections."
    nonisolated static let stoppingLeftOut = "left out \(caseID): it can't be stopped partway, because it needs its first document finished before it revises it from the Library."

    nonisolated static func stopping(_ cases: [NativeToolEvalCase], picked: [String], stopping: Int?)
        -> (cases: [NativeToolEvalCase], line: String?, refusal: String?) {
        let revising = cases.filter { $0.followUps.contains(where: \.revisesLibrary) }
        guard stopping != nil, !revising.isEmpty else { return (cases, nil, nil) }
        if revising.contains(where: { picked.contains($0.id) }) { return ([], nil, stoppingRefusal) }
        return (cases.filter { !$0.followUps.contains(where: \.revisesLibrary) }, stoppingLeftOut, nil)
    }

    nonisolated static func evalCase() -> NativeToolEvalCase {
        var revise = NativeToolEvalCases.documentCase(caseID, said, heldOut: true)
        revise.followUps = [NativeToolEvalFollowUp(said: change, revisesLibrary: true)]
        return revise
    }

    static func saved(_ store: ChatStore, references: [NativeTaskReference]) -> ArtifactRecord? {
        references.lazy.compactMap(\.remoteTaskID)
            .compactMap { store.taskPieceIDs[ChatStore.taskArtifactSourceKey($0)] }
            .compactMap { id in store.artifactRecords.first { $0.id == id } }
            .first
    }

    static func revise(_ store: ChatStore, repository: LocalChatRepository, conversationID: String, change: String = change,
                       deadline: Duration) async -> Outcome {
        let end = ContinuousClock.now.advanced(by: deadline)
        var last = false
        while true {
            store.reloadNativeTaskReferences()
            let documents = ((try? repository.taskReferences(conversationID: conversationID)) ?? [])
                .filter { $0.createRequest.workerType == "document" }
            guard !documents.isEmpty else { return .nothingSaved }
            let ended = documents.allSatisfy { NativeToolEvalRunner.state($0, repository)?.isTerminal == true }
            store.deliverNativeTasks(conversationID: conversationID)
            store.reloadArtifacts()
            if let record = saved(store, references: documents) {
                let text = store.artifactVersions(record.id).last.flatMap(store.artifactText) ?? ""
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .unreadable }
                let before = store.conversations.first { $0.id == conversationID }?.messages.last?.id
                store.reviseArtifact(record, change: change)
                guard let reply = store.conversations.first(where: { $0.id == conversationID })?.messages.last,
                      reply.role == .assistant, reply.id != before,
                      let turn = store.conversationTurns.first(where: { $0.assistantMessageID == reply.id }) else { return .notSent }
                return .sent(reply: reply.id, turn: turn.id)
            }
            if ended {
                let finished = documents.contains { NativeToolEvalRunner.state($0, repository) == .completed }
                return finished ? .notSaved : .nothingSaved
            }
            if last { return .notSaved }
            if ContinuousClock.now >= end {
                last = true
                continue
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }
}
