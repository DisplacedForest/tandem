import AppKit
import PDFKit
import SwiftUI

@MainActor
enum DocumentDownloadSelftest {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    static let nonLatin = "東京の朝は静か Ελληνικά"

    static let sample = """
    # Greenhouse heating plan

    Winter nights drop below freezing, so the beds need **steady heat** and *gentle airflow* [1]. \
    The old ~~paraffin heater~~ is gone. Run `heat --low` overnight.

    ## Options

    - Electric fan heater
      - Thermostat on the north bench
    - Heat mat under seedlings

    1. Measure the night low
    2. Pick a heater
    3. Check the vents

    - [x] Seal the door gap
    - [ ] Order bubble wrap

    > Keep the vents open a crack on sunny days.

    | Heater | Watts | Cost |
    | :--- | ---: | :---: |
    | Fan heater | 2000 | Medium |
    | Heat mat | 45 | Low |

    ```
    schedule night 18:00..07:00
    target 7C
    ```

    ---

    \(nonLatin) sits beside the plan, and ![Night chart](/nonexistent/folder/night-chart.png) stays as words.

    Read the [frost guide](https://example.org/frost-guide) before December.
    """

    static let sources = [PulseSource(n: 1, title: "Frost outlook", url: "https://example.com/frost")]

    static func long() -> String {
        var parts = ["# Long field notes", ""]
        for section in 1...120 {
            parts.append("## Section \(section)")
            parts.append("")
            for paragraph in 1...4 {
                let words = (1...60).map { "word\(($0 + paragraph + section) % 97)" }.joined(separator: " ")
                parts.append("Paragraph \(paragraph) of section \(section): \(words).")
                parts.append("")
            }
            parts.append("- First point in section \(section)")
            parts.append("- Second point in section \(section)")
            parts.append("")
            if section % 10 == 0 {
                parts.append("| Row | Value |")
                parts.append("| --- | --- |")
                parts.append("| Section \(section) | \(section * 3) |")
                parts.append("")
                parts.append("```")
                parts.append((1...12).map { "line \($0) of block \(section)" }.joined(separator: "\n"))
                parts.append("```")
                parts.append("")
            }
        }
        parts.append("Closing paragraph lastword.")
        return parts.joined(separator: "\n") + "\n"
    }

    static func unzip(_ data: Data, in root: URL) throws -> URL {
        let manager = FileManager.default
        let folder = root.appendingPathComponent("unzip-\(UUID().uuidString.lowercased())", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let archive = folder.appendingPathComponent("document.docx")
        try data.write(to: archive)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-q", "-o", archive.path, "-d", folder.appendingPathComponent("out").path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try check(process.terminationStatus == 0, "The Word file unzips")
        return folder.appendingPathComponent("out", isDirectory: true)
    }

    static func xml(_ folder: URL, _ path: String) -> String {
        (try? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)) ?? ""
    }

    static func offMain(_ format: DocumentDownloadFormat, _ content: DocumentDownloadContent) async throws -> Data {
        let result: Result<Data, DocumentDownloadError> = await Task.detached {
            do throws(DocumentDownloadError) {
                return .success(try DocumentDownload.data(format, content))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let data): return data
        case .failure(let error): throw Failure(description: "\(format.title) export failed: \(error)")
        }
    }

    static func leftovers(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".download") }
    }

    static func menuLabels(_ element: Any) -> [String] {
        guard let object = element as? NSObject else { return [] }
        var found: [String] = []
        if MenuAccessSelftest.role(object) == NSAccessibility.Role.menuButton.rawValue {
            found.append((MenuAccessSelftest.send(object, "accessibilityHelp") as? String) ?? "")
        }
        return found + MenuAccessSelftest.children(object).flatMap(menuLabels)
    }

    static func paneMenus(_ pane: WorkDocumentPane, store: ChatStore, config: ConfigStore) -> [String] {
        let root = pane.environmentObject(store).environmentObject(config).frame(width: 640, height: 240)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 240)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 240), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        MenuAccessSelftest.settle()
        hosting.layoutSubtreeIfNeeded()
        let labels = menuLabels(window)
        window.orderOut(nil)
        window.contentView = nil
        return labels
    }

    static func pane(_ content: DocumentDownloadContent, out: URL, locked: URL) async throws {
        let manager = FileManager.default
        let stopped = WorkDocument(id: "d", title: content.title, text: content.text, sources: content.sources, finished: false,
                                   status: "Stopped after two sections. What was written is kept.")
        let pane = WorkDocumentPane(document: stopped, onClose: {})
        try check(pane.download == content, "The pane downloads its title, text and sources as it holds them")
        let saved = String(decoding: DocumentDownload.markdown(pane.download), as: UTF8.self)
        try check(!saved.contains("Stopped after two sections"), "The status line above a stopped document is not in the download")
        let pdfText = PDFDocument(data: try await offMain(.pdf, pane.download))?.string ?? ""
        try check(!pdfText.contains("Stopped after two sections"), "The status line is not in the PDF")

        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = NSApplication.shared.accessibilityAttributeValue(enhanced) ?? false
        NSApplication.shared.accessibilitySetValue(true, forAttribute: enhanced)
        defer { NSApplication.shared.accessibilitySetValue(previous, forAttribute: enhanced) }
        MenuAccessSelftest.settle()
        let store = ChatStore()
        let disk = EndpointEditorFixtureDisk()
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { disk.contents },
                                 nativeMCP: NativeMCPManager(servers: []), writeConfiguration: { disk.contents = $0 })
        let wideMenus = paneMenus(pane, store: store, config: config)
        try check(wideMenus == [WorkDocumentPane.downloadTitle], "The pane has one menu, its tooltip Download, beside Close, found \(wideMenus)")
        try check(paneMenus(WorkDocumentPane(document: stopped, fills: true, onClose: {}), store: store, config: config)
                  == [WorkDocumentPane.downloadTitle], "The narrow pane has the Download menu")
        let plain = WorkDocument(id: "p", title: "Planting plan", text: "# Planting plan\n\nText.", sources: [], finished: true, status: "")
        let paneButtons = MenuAccessSelftest.buttons(WorkDocumentPane(document: plain, onClose: {}), store: store, config: config)
        try check(paneButtons == 1, "Download is a menu, and Close stays the one button, found \(paneButtons)")
        let empty = WorkDocument(id: "e", title: content.title, text: "", sources: [], finished: false, status: "Writing the first section.")
        try check(paneMenus(WorkDocumentPane(document: empty, onClose: {}), store: store, config: config).isEmpty,
                  "A document with no saved text has no Download menu")

        let savedNotice = DocumentDownloadFlow.notice(.saved(fileName: "Greenhouse heating plan.pdf"), title: content.title,
                                                      format: .pdf, destination: out.appendingPathComponent("Greenhouse heating plan.pdf"))
        try check(savedNotice.message == "Saved \"Greenhouse heating plan.pdf\".", "Saving reads as the Library does, got \(savedNotice.message)")
        let renamed = DocumentDownloadFlow.notice(.saved(fileName: "Heat.docx"), title: content.title, format: .word,
                                                  destination: out.appendingPathComponent("Heat.docx"))
        try check(renamed.message == "Saved \"Greenhouse heating plan\" as \"Heat.docx\".", "A renamed save reads as the Library does")
        let refused = DocumentDownloadFlow.notice(.failed(.write(.notAllowed)), title: content.title, format: .word, destination: locked)
        try check(refused.message == "Couldn't save \"Greenhouse heating plan\". Tandem isn't allowed to save in that folder." && refused.canChooseLocation,
                  "A refused folder reads as the Library does and offers another place, got \(refused.message)")
        let unconverted = DocumentDownloadFlow.notice(.failed(.conversion), title: content.title, format: .pdf, destination: locked)
        try check(unconverted.message == "Couldn't save \"Greenhouse heating plan\". The file couldn't be written.",
                  "A conversion failure reads plainly")

        var offered: [(String, URL?)] = []
        let elsewhere = out.appendingPathComponent("Elsewhere.docx")
        let another = DocumentDownloadFlow(choose: { name, directory in offered.append((name, directory)); return elsewhere })
        guard let attempt = refused.attempt else { throw Failure(description: "A failed download keeps what was tried") }
        let retried = await another.chooseAnother(attempt, content)
        try check(retried?.isSaved == true && manager.fileExists(atPath: elsewhere.path), "Saving somewhere else writes the file there")
        try check(offered.first?.0 == "plan.docx" && offered.first?.1.map { $0.standardizedFileURL.path } == locked.deletingLastPathComponent().standardizedFileURL.path,
                  "Saving somewhere else starts from the name and folder that failed, got \(offered)")
        let unzipped = try unzip(try Data(contentsOf: elsewhere), in: out.deletingLastPathComponent())
        try check(xml(unzipped, "word/document.xml").contains("Fan heater"), "Saving somewhere else writes the same format")
    }

    static func run() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory
            .appendingPathComponent("tandem-document-download-\(UUID().uuidString.lowercased())", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let locked = root.appendingPathComponent("locked", isDirectory: true)
        defer {
            try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? manager.removeItem(at: root)
        }
        let content = DocumentDownloadContent(title: "Greenhouse heating plan", text: sample, sources: sources)

        try check(DocumentDownloadFormat.allCases.map(\.title) == ["Markdown", "PDF", "Word"], "The formats read Markdown, PDF, Word in that order")
        try check(DocumentDownload.fileName(title: "Greenhouse: plan/2026?", format: .pdf) == "Greenhouse plan 2026.pdf",
                  "A file name drops characters the file system can't take, got \(DocumentDownload.fileName(title: "Greenhouse: plan/2026?", format: .pdf))")
        try check(DocumentDownload.fileName(title: "  ", format: .word) == "Document.docx", "An empty title falls back to Document")
        try check(DocumentDownload.fileName(title: content.title, format: .markdown) == "Greenhouse heating plan.md", "The Markdown name comes from the title")

        let attachments = root.appendingPathComponent("attachments", isDirectory: true)
        try manager.createDirectory(at: attachments, withIntermediateDirectories: true)
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: attachments)
        let store = ChatStore(
            nativeConfig: nil, nativeTransport: nil, repository: repository,
            attachmentStore: NativeAttachmentStore(directory: attachments), artifactPersistenceEnabled: false)
        guard let saved = store.recordArtifact(ArtifactDraft(
            kind: .document, title: content.title, conversationID: nil, originTitle: nil, messageID: nil,
            sourceKey: "selftest:download", data: Data(sample.utf8), mime: "text/markdown", fileExtension: "md",
            details: ArtifactDetails(sources: sources))) else { throw Failure(description: "The store records the document") }
        let markdown = DocumentDownload.markdown(content)
        try check(store.librarySaveData(saved) == .success(markdown), "The Markdown download matches the Library's saved copy")
        try check(String(decoding: markdown, as: UTF8.self).hasSuffix("## Sources\n\n1. Frost outlook (https://example.com/frost)\n"),
                  "The Markdown download carries the Sources list")
        let libraryName = ArtifactExporter.fileName(title: content.title, fallback: ArtifactKind.document.label,
                                                    extension: URL(fileURLWithPath: saved.fileName).pathExtension)
        try check(libraryName == DocumentDownload.fileName(title: content.title, format: .markdown),
                  "The Markdown file name matches the Library's suggested name")

        let word = try await offMain(.word, content)
        try check(word.starts(with: [0x50, 0x4B, 0x03, 0x04]), "The Word file is a zip")
        let unzipped = try unzip(word, in: root)
        let body = xml(unzipped, "word/document.xml")
        let relations = xml(unzipped, "word/_rels/document.xml.rels")
        try check(!body.isEmpty, "The Word file holds word/document.xml")
        try check(body.contains("Greenhouse heating plan") && body.contains("Options"), "The Word file keeps the headings")
        try check(body.contains("Electric fan heater") && body.contains("Thermostat on the north bench") && body.contains("Pick a heater"),
                  "The Word file keeps the list items")
        try check(body.contains("<w:numPr>"), "The Word file keeps lists as lists")
        try check(body.contains("<w:tbl>") || body.contains("<w:tbl "), "The Word file keeps the table as a table")
        try check(body.contains("Fan heater") && body.contains("Medium"), "The Word file keeps table cell text")
        try check(body.contains("schedule night 18:00..07:00"), "The Word file keeps the code text")
        try check(body.contains("東京の朝は静か") && body.contains("Ελληνικά"), "The Word file keeps non-Latin text")
        try check((body + relations).contains("https://example.org/frost-guide"), "The Word file keeps the link target")
        try check(body.contains("Night chart") && !body.contains("night-chart.png"), "A missing image leaves its alt text in Word")

        let readBack = try NSAttributedString(data: word, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
                                              documentAttributes: nil)
        let readText = readBack.string
        try check(readText.contains("Greenhouse heating plan") && readText.contains("Options"), "AppKit reads the Word file back with its headings")
        try check(readText.contains("Electric fan heater") && readText.contains("Pick a heater"), "AppKit reads the Word file back with its list items")
        try check(readText.contains("frost guide"), "AppKit reads the Word file back with the link text")
        var readTable = false
        readBack.enumerateAttributes(in: NSRange(location: 0, length: readBack.length)) { attributes, _, _ in
            if let style = attributes[.paragraphStyle] as? NSParagraphStyle, style.textBlocks.contains(where: { $0 is NSTextTableBlock }) {
                readTable = true
            }
        }
        try check(readText.contains("Fan heater") && readText.contains("Medium") && readTable, "AppKit reads the Word file back with its table")
        let parsedBody = try XMLDocument(data: Data(body.utf8))
        let parsedRelations = try XMLDocument(data: Data(relations.utf8))
        let linkIDs = try parsedBody.nodes(forXPath: "//*[local-name()='hyperlink']/@*[local-name()='id']").compactMap(\.stringValue)
        let targets = try linkIDs.flatMap { id in
            try parsedRelations.nodes(forXPath: "//*[local-name()='Relationship'][@Id='\(id)']/@Target").compactMap(\.stringValue)
        }
        try check(targets.contains("https://example.org/frost-guide"), "The Word file's link resolves to the frost guide, found \(targets)")

        let pdfData = try await offMain(.pdf, content)
        guard let pdf = PDFDocument(data: pdfData) else { throw Failure(description: "The PDF opens") }
        try check(pdf.pageCount >= 1, "The PDF has a page")
        let pdfText = pdf.string ?? ""
        try check(pdfText.contains("Greenhouse heating plan"), "The PDF text holds the heading")
        try check(pdfText.contains("Electric fan heater") && pdfText.contains("Pick a heater"), "The PDF text holds the list items")
        try check(pdfText.contains("Fan heater") && pdfText.contains("Medium"), "The PDF text holds table cell text")
        try check(pdfText.contains("東京の朝は静か") && pdfText.contains("Ελληνικά"), "The PDF text holds non-Latin text")
        try check(pdfText.contains("schedule night"), "The PDF text holds the code text")
        let links = (0..<pdf.pageCount).flatMap { pdf.page(at: $0)?.annotations ?? [] }.compactMap(\.url)
        try check(links.contains(URL(string: "https://example.org/frost-guide")!), "The PDF has a working link to the frost guide, found \(links)")
        if let first = pdf.page(at: 0) {
            let bounds = first.bounds(for: .mediaBox)
            try check(bounds.width > 500 && bounds.height > 700, "The PDF page is a paper size")
        }

        let dot = root.appendingPathComponent("dot.png")
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        try bitmap?.representation(using: .png, properties: [:])?.write(to: dot)
        let pictured = DocumentDownloadContent(title: "Dot", text: "# Dot\n\n![A dot](\(dot.absoluteString))\n", sources: [])
        let picturedWord = try unzip(try await offMain(.word, pictured), in: root)
        try check(manager.fileExists(atPath: picturedWord.appendingPathComponent("word/media/image1.png").path)
                  && xml(picturedWord, "word/document.xml").contains("<w:drawing>"), "A local image the app holds is placed in Word")
        try check(PDFDocument(data: try await offMain(.pdf, pictured))?.pageCount == 1, "A local image the app holds is placed in the PDF")

        let longContent = DocumentDownloadContent(title: "Long field notes", text: long(), sources: [])
        let words = longContent.text.split(whereSeparator: { $0 == " " || $0 == "\n" }).count
        try check(words > 30_000, "The long document has tens of thousands of words, got \(words)")
        let longMarkdown = try await offMain(.markdown, longContent)
        try check(String(decoding: longMarkdown, as: UTF8.self) == longContent.text, "The long Markdown download is whole")
        let longPDF = try await offMain(.pdf, longContent)
        guard let longDocument = PDFDocument(data: longPDF) else { throw Failure(description: "The long PDF opens") }
        try check(longDocument.pageCount > pdf.pageCount && longDocument.pageCount >= 40,
                  "A long document makes many PDF pages, got \(longDocument.pageCount)")
        try check((longDocument.page(at: longDocument.pageCount - 1)?.string ?? "").contains("lastword"), "The long PDF ends with the last paragraph")
        let longWord = try await offMain(.word, longContent)
        let longBody = xml(try unzip(longWord, in: root), "word/document.xml")
        try check(longBody.contains("Section 120") && longBody.contains("lastword"), "The long Word file is whole")

        let out = root.appendingPathComponent("out", isDirectory: true)
        try manager.createDirectory(at: out, withIntermediateDirectories: true)
        let missing = root.appendingPathComponent("gone", isDirectory: true).appendingPathComponent("plan.pdf")
        do {
            try DocumentDownload.save(pdfData, to: missing)
            throw Failure(description: "A missing folder can't be written")
        } catch let error as DocumentDownloadError {
            try check(error == .write(.folderUnavailable), "A missing folder returns folderUnavailable, got \(error)")
        }
        try check(!manager.fileExists(atPath: missing.path), "A missing folder leaves no file")

        try manager.createDirectory(at: locked, withIntermediateDirectories: true)
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        let lockedDestination = locked.appendingPathComponent("plan.docx")
        do {
            try DocumentDownload.save(word, to: lockedDestination)
            throw Failure(description: "A read-only folder can't be written")
        } catch let error as DocumentDownloadError {
            try check(error == .write(.notAllowed), "A read-only folder returns notAllowed, got \(error)")
        }
        try check(!manager.fileExists(atPath: lockedDestination.path) && leftovers(locked).isEmpty, "A read-only folder leaves no file")

        let midway = out.appendingPathComponent("midway.pdf")
        let failingWrite: @Sendable (Data, URL) throws -> Void = { data, url in
            try data.prefix(data.count / 2).write(to: url)
            throw CocoaError(.fileWriteOutOfSpace)
        }
        do {
            try DocumentDownload.save(pdfData, to: midway, write: failingWrite)
            throw Failure(description: "A write that fails midway reports it")
        } catch let error as DocumentDownloadError {
            try check(error == .write(.noSpace), "A write that fails midway returns noSpace, got \(error)")
        }
        try check(!manager.fileExists(atPath: midway.path), "A write that fails midway leaves no file at the destination")
        try check(leftovers(out).isEmpty, "A write that fails midway leaves no temporary file")

        let replaced = out.appendingPathComponent("replaced.md")
        try Data("old".utf8).write(to: replaced)
        try DocumentDownload.save(markdown, to: replaced)
        try check((try? Data(contentsOf: replaced)) == markdown && leftovers(out).isEmpty, "Saving over a file replaces it whole")

        var offered: [String] = []
        let before = try manager.contentsOfDirectory(atPath: out.path).sorted()
        let cancelled = DocumentDownloadFlow(choose: { name, _ in offered.append(name); return nil })
        try check(await cancelled.begin(.pdf, content) == nil, "A cancelled dialog returns nothing")
        try check(offered == ["Greenhouse heating plan.pdf"], "The dialog is offered the suggested name, got \(offered)")
        try check(try manager.contentsOfDirectory(atPath: out.path).sorted() == before, "A cancelled dialog writes nothing")

        for format in DocumentDownloadFormat.allCases {
            let chosen = out.appendingPathComponent(DocumentDownload.fileName(title: content.title, format: format))
            let flow = DocumentDownloadFlow(choose: { _, _ in chosen })
            let outcome = await flow.begin(format, content)
            try check(outcome?.isSaved == true && outcome?.message == "Saved \"\(chosen.lastPathComponent)\".", "Choosing a place saves the \(format.title) file, got \(String(describing: outcome))")
            try check(manager.fileExists(atPath: chosen.path), "The \(format.title) file is where the dialog pointed")
        }
        let blocked = DocumentDownloadFlow(choose: { _, _ in lockedDestination })
        let blockedNotice = await blocked.begin(.word, content)
        guard case .failed(let blockedAttempt, let blockedProblem) = blockedNotice, blockedProblem == .notAllowed,
              blockedAttempt.source == .document(.word) else {
            throw Failure(description: "A blocked place returns the typed error, got \(String(describing: blockedNotice))")
        }
        let direct = await blocked.run(.word, content, to: lockedDestination, paper: DocumentDownload.letter)
        try check(direct == .failed(.write(.notAllowed)), "Writing to a blocked place returns the typed error")
        try check(!manager.fileExists(atPath: lockedDestination.path), "A blocked place leaves no file")
        try await pane(content, out: out, locked: lockedDestination)
        print("document downloads: Markdown, PDF \(pdf.pageCount)p, Word, long PDF \(longDocument.pageCount)p, \(words) words OK")
    }
}
