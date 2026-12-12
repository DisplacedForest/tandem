import CoreGraphics
import Foundation

enum NativeToolEvalDocumentPages {
    static let flag = "--document-pages"
    static var counts: Bool { CommandLine.arguments.contains(flag) }

    static func pages(_ data: Data) -> Int? {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider) else { return nil }
        return document.numberOfPages
    }

    static func made(_ repository: LocalChatRepository, conversationID: String) -> [NativeResearchArtifact] {
        ((try? repository.taskReferences(conversationID: conversationID)) ?? []).compactMap { reference in
            let snapshot = (try? repository.taskProjection(id: reference.id))?.snapshot ?? reference.snapshot
            guard let artifact = (try? NativeTaskProjection.display(reference: reference, snapshot: snapshot))?.artifact,
                  artifact.isDocument else { return nil }
            return artifact
        }
    }

    @MainActor
    static func record(_ repository: LocalChatRepository, conversationID: String, caseID: String, run: Int) {
        guard counts else { return }
        let documents = made(repository, conversationID: conversationID)
        if documents.isEmpty { print("tool-eval: \(caseID) run \(run) made no document to count pages for") }
        for (index, artifact) in documents.enumerated() {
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
            print("tool-eval: the document in \(caseID) run \(run) is \(count) pages as a PDF and \(words) words, titled \"\(artifact.title)\"\(kept)")
        }
    }
}
