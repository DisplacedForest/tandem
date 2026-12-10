import AppKit
import UniformTypeIdentifiers

enum DocumentDownloadFormat: String, CaseIterable, Sendable {
    case word
    case pdf
    case markdown

    var title: String {
        switch self {
        case .markdown: return "Markdown"
        case .pdf: return "PDF"
        case .word: return "Word"
        }
    }

    var fileExtension: String {
        switch self {
        case .markdown: return "md"
        case .pdf: return "pdf"
        case .word: return "docx"
        }
    }
}

enum DocumentDownloadError: Error, Equatable, Sendable {
    case conversion
    case write(ArtifactExportProblem)

    var problem: ArtifactExportProblem {
        switch self {
        case .conversion: return .notMade
        case .write(let problem): return problem
        }
    }
}

struct DocumentDownloadContent: Equatable, Sendable {
    let title: String
    let text: String
    let sources: [PulseSource]
}

enum DocumentDownload {
    static let letter = CGSize(width: 612, height: 792)

    static func fileName(title: String, format: DocumentDownloadFormat) -> String {
        ArtifactExporter.fileName(title: title, fallback: ArtifactKind.document.label, extension: format.fileExtension)
    }

    static func markdownText(_ content: DocumentDownloadContent) -> String {
        let exported = CitationResolver.exportText(content.text, sources: content.sources)
        guard exported == content.text, !content.sources.isEmpty,
              !CitationResolver.hasWrittenList(content.text.components(separatedBy: "\n")),
              let listed = CitationResolver.withSourcesList(content.text, sources: content.sources) else { return exported }
        return listed
    }

    static func markdown(_ content: DocumentDownloadContent) -> Data {
        Data(markdownText(content).utf8)
    }

    static func literalTitle(_ title: String) -> String {
        let collapsed = title.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        var escaped = ""
        for character in collapsed {
            if character.isASCII, character.isPunctuation || character.isSymbol { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }

    static func shown(_ content: DocumentDownloadContent) -> String {
        let sources = content.sources.map { PulseSource(n: $0.n, title: literalTitle($0.title), url: $0.url) }
        return MarkdownRepair.apply(markdownText(DocumentDownloadContent(title: content.title, text: content.text, sources: sources)))
    }

    static func styled(_ content: DocumentDownloadContent) -> NSAttributedString {
        DocumentStyledText.make(shown(content))
    }

    static func pdf(_ content: DocumentDownloadContent, paper: CGSize = letter) throws(DocumentDownloadError) -> Data {
        guard let data = DocumentPDFRenderer.render(styled(content), title: content.title, paper: paper),
              !data.isEmpty else { throw .conversion }
        return data
    }

    static func word(_ content: DocumentDownloadContent, paper: CGSize = letter) throws(DocumentDownloadError) -> Data {
        guard let data = DocumentWordWriter.data(styled(content), title: content.title, paper: paper,
                                                 margin: DocumentPDFRenderer.margin) else { throw .conversion }
        return data
    }

    static func data(_ format: DocumentDownloadFormat, _ content: DocumentDownloadContent,
                     paper: CGSize = letter) throws(DocumentDownloadError) -> Data {
        switch format {
        case .markdown: return markdown(content)
        case .pdf: return try pdf(content, paper: paper)
        case .word: return try word(content, paper: paper)
        }
    }

    @MainActor
    static func paper() -> CGSize {
        paper(from: NSPrintInfo.shared.paperSize)
    }

    static func paper(from size: CGSize) -> CGSize {
        let edges = DocumentPDFRenderer.margin * 2
        guard size.width > edges, size.height > edges else { return letter }
        return size
    }

    static func save(_ data: Data, to destination: URL,
                     write: (Data, URL) throws -> Void = { try $0.write(to: $1) }) throws(DocumentDownloadError) {
        let manager = FileManager.default
        let folder = destination.deletingLastPathComponent()
        let staged = folder.appendingPathComponent(".\(UUID().uuidString).download")
        do {
            do {
                try write(data, staged)
                if manager.fileExists(atPath: destination.path) {
                    _ = try manager.replaceItemAt(destination, withItemAt: staged)
                } else {
                    try manager.moveItem(at: staged, to: destination)
                }
            } catch {
                try? manager.removeItem(at: staged)
                throw error
            }
        } catch {
            throw .write(ArtifactExporter.problem(for: error))
        }
    }
}

enum DocumentDownloadOutcome: Equatable, Sendable {
    case saved(fileName: String)
    case failed(DocumentDownloadError)
}

struct DocumentDownloadPanel: Equatable {
    let fileName: String
    let directory: URL?
    let types: [UTType]

    static func type(_ format: DocumentDownloadFormat) -> UTType {
        switch format {
        case .markdown: return UTType("net.daringfireball.markdown") ?? .plainText
        case .pdf: return .pdf
        case .word: return UTType("org.openxmlformats.wordprocessingml.document") ?? .data
        }
    }

    static func make(_ format: DocumentDownloadFormat, fileName: String, directory: URL?) -> DocumentDownloadPanel {
        DocumentDownloadPanel(fileName: fileName, directory: directory, types: [type(format)])
    }
}

struct DocumentDownloadFlow {
    var choose: @MainActor (DocumentDownloadPanel) -> URL?
    var write: @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1) }
    var convert: @Sendable (DocumentDownloadFormat, DocumentDownloadContent, CGSize) throws(DocumentDownloadError) -> Data = {
        try DocumentDownload.data($0, $1, paper: $2)
    }

    @MainActor
    static func chooseDestination(_ settings: DocumentDownloadPanel) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = settings.fileName
        panel.allowedContentTypes = settings.types
        panel.canCreateDirectories = true
        if let directory = settings.directory { panel.directoryURL = directory }
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    @MainActor
    func begin(_ format: DocumentDownloadFormat, _ content: DocumentDownloadContent,
               fileName: String? = nil, directory: URL? = nil) async -> ArtifactExportNotice? {
        let name = fileName ?? DocumentDownload.fileName(title: content.title, format: format)
        guard let destination = choose(DocumentDownloadPanel.make(format, fileName: name, directory: directory)) else { return nil }
        let outcome = await run(format, content, to: destination, paper: DocumentDownload.paper())
        return Self.notice(outcome, title: content.title, format: format, destination: destination)
    }

    @MainActor
    func chooseAnother(_ attempt: ArtifactExportAttempt, _ content: DocumentDownloadContent) async -> ArtifactExportNotice? {
        guard case .document(let format) = attempt.source else { return nil }
        let folder = attempt.destination.deletingLastPathComponent()
        let directory = ArtifactExportFlow.folderExists(folder) ? folder : nil
        return await begin(format, content, fileName: attempt.destination.lastPathComponent, directory: directory)
    }

    static func notice(_ outcome: DocumentDownloadOutcome, title: String, format: DocumentDownloadFormat,
                       destination: URL) -> ArtifactExportNotice {
        switch outcome {
        case .saved(let fileName):
            return .saved(id: UUID(), title: title, fileName: fileName)
        case .failed(let error):
            return .failed(ArtifactExportAttempt(id: UUID(), title: title, source: .document(format), destination: destination), error.problem)
        }
    }

    func run(_ format: DocumentDownloadFormat, _ content: DocumentDownloadContent, to destination: URL,
             paper: CGSize) async -> DocumentDownloadOutcome {
        let write = write
        let convert = convert
        let result: Result<Void, DocumentDownloadError> = await Task.detached(priority: .userInitiated) {
            do throws(DocumentDownloadError) {
                let data = try convert(format, content, paper)
                try DocumentDownload.save(data, to: destination, write: write)
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success: return .saved(fileName: destination.lastPathComponent)
        case .failure(let problem): return .failed(problem)
        }
    }
}
