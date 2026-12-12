import CoreGraphics
import Foundation

enum NativeToolEvalDocumentPages {
    static let flag = "--document-pages"
    static var counts: Bool { CommandLine.arguments.contains(flag) }

    static func pages(_ data: Data) -> Int? {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider) else { return nil }
        return document.numberOfPages
    }

    static func made(_ repository: LocalChatRepository, conversationID: String) -> [(reference: NativeTaskReference, artifact: NativeResearchArtifact)] {
        ((try? repository.taskReferences(conversationID: conversationID)) ?? []).compactMap { reference in
            let snapshot = (try? repository.taskProjection(id: reference.id))?.snapshot ?? reference.snapshot
            guard let artifact = (try? NativeTaskProjection.display(reference: reference, snapshot: snapshot))?.artifact,
                  artifact.isDocument else { return nil }
            return (reference: reference, artifact: artifact)
        }
    }

    static func tightening(_ repository: LocalChatRepository, _ reference: NativeTaskReference) -> String {
        guard let remote = reference.remoteTaskID, let record = try? NativeTaskStore(database: repository.database).get(remote),
              let checkpoint = try? JSONDecoder().decode(NativeDocumentCheckpoint.self, from: record.checkpoint),
              checkpoint.tightened == true else { return "not tightened" }
        let words = checkpoint.tightenWords.map { "\($0) words" }
        let measured = [checkpoint.tightenPages.map { "\($0) \($0 == 1 ? "page" : "pages")" }, words].compactMap { $0 }.joined(separator: " and ")
        guard checkpoint.tightenUsed == true else {
            return measured.isEmpty ? "not tightened" : "not tightened (it measured \(measured), the tightened reply was not used)"
        }
        return measured.isEmpty ? "tightened" : "tightened from \(measured)"
    }

    @MainActor
    static func record(_ repository: LocalChatRepository, conversationID: String, caseID: String, run: Int) {
        guard counts else { return }
        let documents = made(repository, conversationID: conversationID)
        if documents.isEmpty { print("tool-eval: \(caseID) run \(run) made no document to count pages for") }
        for (index, entry) in documents.enumerated() {
            let artifact = entry.artifact
            let content = DocumentDownloadContent(title: artifact.title, text: artifact.report, sources: artifact.sources)
            guard let data = try? DocumentDownload.pdf(content), let count = pages(data) else {
                print("tool-eval: the document in \(caseID) run \(run) could not be made into a PDF")
                continue
            }
            var kept = ""
            if let folder = NativeToolEvalKeptStore.folder, !NativeToolEvalKeptStore.refuses(folder) {
                let name = NativeToolEvalKeptStore.fileName(case: caseID, run: run) + (index == 0 ? "" : "-\(index + 1)") + ".pdf"
                let target = folder.appendingPathComponent(name)
                if (try? data.write(to: target)) != nil { kept = ", kept at \(target.path)" }
            }
            let words = artifact.report.split(whereSeparator: \.isWhitespace).count
            let tightened = tightening(repository, entry.reference)
            print("tool-eval: the document in \(caseID) run \(run) is \(count) pages as a PDF and \(words) words, titled \"\(artifact.title)\", \(tightened)\(kept)")
        }
    }
}
