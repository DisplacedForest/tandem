import Foundation

@MainActor
enum NativeToolEvalStopPartway {
    static let flag = "--stop-after-sections"
    private(set) static var sections: Int?

    @discardableResult
    static func choose(_ arguments: [String]) -> String? {
        guard arguments.contains(flag) else {
            sections = nil
            return nil
        }
        guard let raw = NativeToolEval.value(flag, in: arguments), let count = Int(raw), count >= 1 else {
            sections = nil
            return "\(flag) takes how many written sections to wait for before stopping a document, 1 or more."
        }
        sections = count
        return nil
    }

    static func written(_ checkpoint: NativeTaskCheckpoint?) -> Int {
        checkpoint.map(WorkDocument.writtenSections) ?? 0
    }

    static func written(_ reference: NativeTaskReference, _ repository: LocalChatRepository) -> Int {
        let projections = repository as any NativeTaskProjectionRepository
        let snapshot = (try? projections.taskProjection(id: reference.id))?.snapshot ?? reference.snapshot
        return written(snapshot?.checkpoint)
    }

    static func stop(_ store: ChatStore, repository: LocalChatRepository, conversationID: String, until end: ContinuousClock.Instant,
                     after count: Int? = sections) async -> UUID? {
        guard let count else { return nil }
        while ContinuousClock.now < end {
            store.reloadNativeTaskReferences()
            let references = (try? repository.taskReferences(conversationID: conversationID)) ?? []
            let writing = references.filter {
                $0.createRequest.workerType == "document" && NativeToolEvalRunner.state($0, repository)?.isTerminal != true
            }
            if let ready = writing.first(where: { written($0, repository) >= count }) {
                store.cancelNativeTask(ready.id.uuidString)
                print("tool-eval: asked a document to stop after \(written(ready, repository)) written sections")
                return ready.id
            }
            if !references.isEmpty, writing.isEmpty { return nil }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return nil
    }

    static func ended(_ store: ChatStore, repository: LocalChatRepository, conversationID: String, until end: ContinuousClock.Instant) async -> Bool {
        while true {
            store.reloadNativeTaskReferences()
            let references = (try? repository.taskReferences(conversationID: conversationID)) ?? []
            if !references.isEmpty, references.allSatisfy({ NativeToolEvalRunner.state($0, repository)?.isTerminal == true }) { return true }
            guard ContinuousClock.now < end else { return false }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    static func delivery(_ store: ChatStore, repository: LocalChatRepository, conversationID: String,
                         deadline: Duration) async -> (settled: Bool, stopped: Bool) {
        let end = ContinuousClock.now.advanced(by: deadline)
        if let asked = await stop(store, repository: repository, conversationID: conversationID, until: end) {
            let settled = await ended(store, repository: repository, conversationID: conversationID, until: end)
            let references = (try? repository.taskReferences(conversationID: conversationID)) ?? []
            if references.first(where: { $0.id == asked }).map({ NativeToolEvalRunner.state($0, repository) == .canceled }) == true {
                return (settled, true)
            }
            print("tool-eval: the document was not stopped, so the run waits for it as usual")
        }
        let left = max(Duration.zero, ContinuousClock.now.duration(to: end))
        return (await NativeToolEvalRunner.awaitDelivery(store, repository: repository, conversationID: conversationID, deadline: left), false)
    }
}
