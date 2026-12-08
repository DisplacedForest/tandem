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
        guard let checkpoint else { return 0 }
        return checkpoint.drafts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
    }

    static func written(_ reference: NativeTaskReference, _ repository: LocalChatRepository) -> Int {
        let projections = repository as any NativeTaskProjectionRepository
        let snapshot = (try? projections.taskProjection(id: reference.id))?.snapshot ?? reference.snapshot
        return written(snapshot?.checkpoint)
    }

    @discardableResult
    static func stop(_ store: ChatStore, repository: LocalChatRepository, conversationID: String, deadline: Duration,
                     after count: Int? = sections) async -> Bool {
        guard let count else { return false }
        let end = ContinuousClock.now.advanced(by: deadline)
        while ContinuousClock.now < end {
            store.reloadNativeTaskReferences()
            let documents = ((try? repository.taskReferences(conversationID: conversationID)) ?? [])
                .filter { $0.createRequest.workerType == "document" }
            if let ready = documents.first(where: { written($0, repository) >= count }) {
                store.cancelNativeTask(ready.id.uuidString)
                print("tool-eval: stopped a document after \(written(ready, repository)) written sections")
                return true
            }
            if !documents.isEmpty, documents.allSatisfy({ NativeToolEvalRunner.state($0, repository)?.isTerminal == true }) { return false }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }
}
