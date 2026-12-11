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

    static func paneControls(_ pane: WorkDocumentPane, store: ChatStore, config: ConfigStore) -> (buttons: [String], menus: Int) {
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
        let buttons = buttonElements(window).map { element -> String in
            let label = (MenuAccessSelftest.send(element, "accessibilityLabel") as? String) ?? ""
            let help = (MenuAccessSelftest.send(element, "accessibilityHelp") as? String) ?? ""
            return label.isEmpty ? help : label
        }
        let menus = MenuAccessSelftest.pressableMenus(window)
        window.orderOut(nil)
        window.contentView = nil
        return (buttons, menus)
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
        let plain = WorkDocument(id: "p", title: "Planting plan", text: "# Planting plan\n\nText.", sources: [], finished: true, status: "")
        let wide = paneControls(WorkDocumentPane(document: plain, onClose: {}), store: store, config: config)
        try check(wide.buttons == [WorkDocumentPane.downloadTitle, WorkDocument.closeTitle] && wide.menus == 0,
                  "The pane has a Download button beside Close and no menu, found \(wide)")
        let narrow = paneControls(WorkDocumentPane(document: plain, fills: true, onClose: {}), store: store, config: config)
        try check(narrow.buttons.contains(WorkDocumentPane.downloadTitle) && narrow.menus == 0, "The narrow pane has the Download button, found \(narrow)")
        let empty = WorkDocument(id: "e", title: content.title, text: "", sources: [], finished: false, status: "Writing the first section.")
        try check(!paneControls(WorkDocumentPane(document: empty, onClose: {}), store: store, config: config).buttons.contains(WorkDocumentPane.downloadTitle),
                  "A document with no saved text has no Download button")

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
        try check(unconverted.message == "Couldn't save \"Greenhouse heating plan\". The file couldn't be written." && !unconverted.canChooseLocation,
                  "A conversion failure reuses the Library's general line and offers no other place, got \(unconverted.message)")

        var offered: [(String, URL?)] = []
        let elsewhere = out.appendingPathComponent("Elsewhere.docx")
        let another = DocumentDownloadFlow(choose: { panel in offered.append((panel.fileName, panel.directory)); return elsewhere })
        guard let attempt = refused.attempt else { throw Failure(description: "A failed download keeps what was tried") }
        let retried = await another.chooseAnother(attempt, content)
        try check(retried?.isSaved == true && manager.fileExists(atPath: elsewhere.path), "Saving somewhere else writes the file there")
        try check(offered.first?.0 == "plan.docx" && offered.first?.1.map { $0.standardizedFileURL.path } == locked.deletingLastPathComponent().standardizedFileURL.path,
                  "Saving somewhere else starts from the name and folder that failed, got \(offered)")
        let unzipped = try unzip(try Data(contentsOf: elsewhere), in: out.deletingLastPathComponent())
        try check(xml(unzipped, "word/document.xml").contains("Fan heater"), "Saving somewhere else writes the same format")
    }

    struct WordItem {
        let text: String
        let marker: String?
        let level: Int?
    }

    static func wordItems(_ folder: URL) throws -> [WordItem] {
        let document = try XMLDocument(data: Data(xml(folder, "word/document.xml").utf8))
        let numberingText = xml(folder, "word/numbering.xml")
        let numbering = numberingText.isEmpty ? nil : try XMLDocument(data: Data(numberingText.utf8))
        func value(_ node: XMLNode, _ path: String) throws -> String? {
            try node.nodes(forXPath: path).first?.stringValue
        }
        var counters: [String: Int] = [:]
        var items: [WordItem] = []
        for paragraph in try document.nodes(forXPath: "//*[local-name()='p']") {
            let text = try paragraph.nodes(forXPath: ".//*[local-name()='t']").compactMap(\.stringValue).joined()
            guard let numID = try value(paragraph, ".//*[local-name()='numId']/@*[local-name()='val']"),
                  let levelText = try value(paragraph, ".//*[local-name()='ilvl']/@*[local-name()='val']"), let level = Int(levelText),
                  let numbering,
                  let num = try numbering.nodes(forXPath: "//*[local-name()='num'][@*[local-name()='numId']='\(numID)']").first,
                  let abstractID = try value(num, "./*[local-name()='abstractNumId']/@*[local-name()='val']"),
                  let lvl = try numbering.nodes(forXPath: "//*[local-name()='abstractNum'][@*[local-name()='abstractNumId']='\(abstractID)']/*[local-name()='lvl'][@*[local-name()='ilvl']='\(level)']").first else {
                items.append(WordItem(text: text, marker: nil, level: nil))
                continue
            }
            let format = try value(lvl, "./*[local-name()='numFmt']/@*[local-name()='val']") ?? ""
            let label = try value(lvl, "./*[local-name()='lvlText']/@*[local-name()='val']") ?? ""
            let override = try value(num, "./*[local-name()='lvlOverride'][@*[local-name()='ilvl']='\(level)']/*[local-name()='startOverride']/@*[local-name()='val']")
            let base = try value(lvl, "./*[local-name()='start']/@*[local-name()='val']") ?? "1"
            let start = Int(override ?? base) ?? 1
            for key in counters.keys where key.hasPrefix("\(numID)|") && (Int(key.split(separator: "|").last ?? "") ?? 0) > level {
                counters[key] = nil
            }
            let key = "\(numID)|\(level)"
            let number = counters[key].map { $0 + 1 } ?? start
            counters[key] = number
            items.append(WordItem(text: text, marker: format == "decimal" ? label.replacingOccurrences(of: "%\(level + 1)", with: "\(number)") : label,
                                  level: level))
        }
        return items
    }

    static func item(_ items: [WordItem], _ text: String) -> WordItem? {
        items.first { $0.text.contains(text) }
    }

    static func styledMarker(_ text: NSAttributedString, before needle: String) -> String? {
        let string = text.string as NSString
        let found = string.range(of: needle)
        guard found.location != NSNotFound else { return nil }
        let paragraph = string.paragraphRange(for: found)
        let line = string.substring(with: paragraph)
        guard line.hasPrefix("\t") else { return nil }
        return line.dropFirst().split(separator: "\t", maxSplits: 1).first.map(String.init)
    }

    static func blueInk(_ page: PDFPage) -> Int {
        let image = page.thumbnail(of: NSSize(width: 1224, height: 1584), for: .mediaBox)
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return -1 }
        var count = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 1) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 1) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.blueComponent > 0.45, color.blueComponent - color.redComponent > 0.25, color.blueComponent - color.greenComponent > 0.15 {
                    count += 1
                }
            }
        }
        return count
    }

    static func review(root: URL, out: URL, pdf: PDFDocument) async throws {
        let manager = FileManager.default

        let cited = DocumentDownloadContent(title: "Weather", text: "# Weather\n\nRain is likely [1] and wind picks up [3].\n", sources: [
            PulseSource(n: 1, title: "Rain outlook", url: "https://example.org/rain"),
            PulseSource(n: 3, title: "Wind outlook", url: "https://example.com/wind"),
        ])
        try check(DocumentDownload.markdownText(cited).hasSuffix("1. Rain outlook (https://example.org/rain)\n3. Wind outlook (https://example.com/wind)\n"),
                  "The Markdown keeps sources 1 and 3")
        let citedItems = try wordItems(try unzip(try await offMain(.word, cited), in: root))
        try check(item(citedItems, "Rain outlook")?.marker == "1." && item(citedItems, "Wind outlook")?.marker == "3.",
                  "In Word, sources 1 and 3 keep their own numbers, got \(String(describing: item(citedItems, "Wind outlook")?.marker))")
        let citedStyled = DocumentDownload.styled(cited)
        try check(styledMarker(citedStyled, before: "Wind outlook") == "3." && styledMarker(citedStyled, before: "Rain outlook") == "1.",
                  "In the PDF, sources 1 and 3 keep their own numbers")
        let citedPDF = PDFDocument(data: try await offMain(.pdf, cited))?.string ?? ""
        try check(citedPDF.contains("3.") && !citedPDF.contains("2."), "The PDF text shows source 3 and no source 2")

        let nested = """
        1. Alpha
           - xray
           - yankee
        2. Bravo
           1. papa
           2. quebec

        - Top

          5. fifth
          6. sixth
        """
        let nestedContent = DocumentDownloadContent(title: "Nested", text: nested, sources: [])
        let nestedItems = try wordItems(try unzip(try await offMain(.word, nestedContent), in: root))
        let markers = ["Alpha", "xray", "yankee", "Bravo", "papa", "quebec", "Top", "fifth", "sixth"].map { item(nestedItems, $0)?.marker ?? "none" }
        try check(markers[1] == "\u{25E6}" && markers[2] == "\u{25E6}", "In Word, bullets under a numbered item stay bullets, got \(markers)")
        try check(markers[0] == "1." && markers[3] == "2.", "In Word, the numbered list keeps counting past its bullets, got \(markers)")
        try check(markers[4] == "1." && markers[5] == "2.", "In Word, a numbered sublist under a numbered item is numbered from 1, got \(markers)")
        try check(markers[6] == "\u{2022}" && markers[7] == "5." && markers[8] == "6.", "In Word, a sublist starting at 5 shows 5 and 6, got \(markers)")
        let nestedStyled = DocumentDownload.styled(nestedContent)
        try check(styledMarker(nestedStyled, before: "fifth") == "5." && styledMarker(nestedStyled, before: "papa") == "1."
                  && styledMarker(nestedStyled, before: "xray") == "\u{25E6}", "In the PDF, nested lists keep their own markers")

        let leading = """
        1. > quoted
           > more

           after the quote
        2. next

        - - inner
        """
        let leadingContent = DocumentDownloadContent(title: "Leading", text: leading, sources: [])
        let leadingItems = try wordItems(try unzip(try await offMain(.word, leadingContent), in: root))
        let quotedIndex = leadingItems.firstIndex { $0.text.contains("quoted") } ?? 0
        try check(quotedIndex > 0 && leadingItems[quotedIndex - 1].marker == "1." && leadingItems[quotedIndex].marker == nil,
                  "In Word, an item that opens with a quote keeps its marker above the quote")
        try check(item(leadingItems, "after the quote")?.marker == nil && item(leadingItems, "next")?.marker == "2.",
                  "In Word, the item after a quoted item is numbered 2, got \(String(describing: item(leadingItems, "next")?.marker))")
        let innerIndex = leadingItems.firstIndex { $0.text.contains("inner") } ?? 0
        try check(innerIndex > 0 && leadingItems[innerIndex].marker == "\u{25E6}" && leadingItems[innerIndex].level == 1
                  && leadingItems[innerIndex - 1].marker == "\u{2022}" && leadingItems[innerIndex - 1].level == 0,
                  "In Word, an item that opens with a list keeps its own marker")
        let leadingStyled = DocumentDownload.styled(leadingContent)
        try check(styledMarker(leadingStyled, before: "next") == "2." && styledMarker(leadingStyled, before: "after the quote") == nil,
                  "In the PDF, an item that opens with a quote keeps its marker and count")

        let wide = String(repeating: "東京の朝は静かで晴れ", count: 9) + "東京の朝は"
        for format in DocumentDownloadFormat.allCases {
            let name = DocumentDownload.fileName(title: wide, format: format)
            try check(name.utf8.count <= 255 && name.hasSuffix(".\(format.fileExtension)"),
                      "A long title makes a \(format.title) name the file system takes, got \(name.utf8.count) bytes")
        }
        let wideName = DocumentDownload.fileName(title: wide, format: .word)
        let wideDestination = out.appendingPathComponent(wideName)
        let wideNotice = await DocumentDownloadFlow(choose: { _ in wideDestination }).begin(.word, DocumentDownloadContent(title: wide, text: "# Long\n", sources: []))
        try check(wideNotice?.isSaved == true && manager.fileExists(atPath: wideDestination.path),
                  "A long title saves, got \(String(describing: wideNotice?.message))")

        let typed = out.appendingPathComponent(String(repeating: "n", count: 240) + ".md")
        let typedNotice = await DocumentDownloadFlow(choose: { _ in typed }).begin(.markdown, cited)
        try check(typedNotice?.isSaved == true && manager.fileExists(atPath: typed.path) && leftovers(out).isEmpty,
                  "A long name typed in the save dialog saves, got \(String(describing: typedNotice?.message))")

        let drawn = DocumentPDFRenderer.drawable(DocumentDownload.styled(DocumentDownloadContent(title: "T", text: sample, sources: sources)))
        var drawnLinks = 0
        var keptLinks = 0
        drawn.enumerateAttributes(in: NSRange(location: 0, length: drawn.length)) { attributes, _, _ in
            if attributes[.link] != nil { drawnLinks += 1 }
            if attributes[.documentLink] != nil { keptLinks += 1 }
        }
        try check(drawnLinks == 0 && keptLinks > 0, "The PDF draws link text without the link attribute and keeps the address for the annotation")
        if let page = pdf.page(at: 0) {
            let blue = blueInk(page)
            try check(blue == 0, "The PDF draws no blue ink, found \(blue) blue pixels")
        }

        let longStyled = DocumentDownload.styled(DocumentDownloadContent(title: "Long", text: long(), sources: []))
        guard let laid = DocumentPDFRenderer.lay(longStyled, paper: DocumentDownload.letter) else { throw Failure(description: "The long document lays out") }
        var straddled = laid.pages.dropLast().filter { page in laid.blockTops.contains { $0.top + 0.5 < page.bottom && page.bottom < $0.line + 0.5 } }.count
        var landed = 0
        for filler in 40...70 {
            let lines = (1...filler).map { "Filler line \($0)." }.joined(separator: "\n\n")
            let text = lines + "\n\n```\nfirst code line\nsecond code line\n```\n\n> quoted line\n\n| A | B |\n| - | - |\n| one | two |\n\nTail.\n"
            guard let edge = DocumentPDFRenderer.lay(DocumentStyledText.make(text), paper: DocumentDownload.letter) else { continue }
            for page in edge.pages.dropLast() {
                if edge.blockTops.contains(where: { $0.top + 0.5 < page.bottom && page.bottom < $0.line + 0.5 }) { straddled += 1 }
                if edge.blockTops.contains(where: { abs($0.top - page.bottom) < 0.5 }) { landed += 1 }
            }
        }
        try check(straddled == 0 && landed > 0, "No page breaks between a block's top edge and its first line, found \(straddled), \(landed) breaks above a block")

        let taskItems = try wordItems(try unzip(try await offMain(.word, DocumentDownloadContent(title: "T", text: sample, sources: [])), in: root))
        let seal = item(taskItems, "Seal the door gap")
        try check(seal?.marker == nil && seal?.text.hasPrefix(DocumentStyledText.checked) == true, "A checklist item in Word shows its checkbox alone")

        let switching = out.appendingPathComponent("switching.md")
        let slow = DocumentDownloadFlow(choose: { _ in switching }, convert: { (format, content, paper) throws(DocumentDownloadError) -> Data in
            Thread.sleep(forTimeInterval: 0.4)
            return try DocumentDownload.data(format, content, paper: paper)
        })
        let notices = DocumentDownloadNotices()
        notices.show(document: "first")
        let pending = Task { await notices.begin(.markdown, cited, flow: slow, announce: false) }
        try await Task.sleep(for: .milliseconds(100))
        notices.show(document: "second")
        await pending.value
        try check(notices.notice == nil, "A download that finishes after the pane moves to another document shows nothing there")
        await notices.begin(.markdown, cited, flow: slow, announce: false)
        try check(notices.notice?.isSaved == true, "A download on the document still shown says it saved")
    }

    static func lastLines(_ laid: DocumentPDFRenderer.Laid) -> [(heading: Bool, top: Bool)] {
        var lines: [(top: CGFloat, end: CGFloat, heading: Bool, first: Bool)] = []
        let string = laid.storage.string as NSString
        laid.layout.enumerateLineFragments(forGlyphRange: laid.layout.glyphRange(for: laid.container)) { rect, _, _, glyphs, _ in
            let character = laid.layout.characterIndexForGlyph(at: glyphs.location)
            let style = laid.storage.attribute(.paragraphStyle, at: character, effectiveRange: nil) as? NSParagraphStyle
            let start = string.paragraphRange(for: NSRange(location: character, length: 0)).location
            lines.append((rect.minY, rect.maxY, (style?.headerLevel ?? 0) > 0, start == character))
        }
        return laid.pages.dropLast().map { page in
            let last = lines.filter { $0.end <= page.bottom + 0.5 }.max { $0.end < $1.end }
            let opens = lines.contains { $0.heading && $0.first && abs($0.top - page.bottom) < 0.5 }
            return (last?.heading ?? false, opens)
        }
    }

    static func secondReview(root: URL, out: URL) async throws {
        let manager = FileManager.default

        let repaired = DocumentDownloadContent(title: "Costs", text: """
        # Costs

        Heating costs ~$5/night (~$150/month).

        | Source | Seeds |
        |---|---|
        | [Seed chart | Garden Seeds](https://example.org/seeds) | Tomato |
        """, sources: [])
        let repairedStyled = DocumentDownload.styled(repaired)
        var struck = false
        repairedStyled.enumerateAttribute(.strikethroughStyle, in: NSRange(location: 0, length: repairedStyled.length)) { value, _, _ in
            if (value as? Int ?? 0) != 0 { struck = true }
        }
        try check(!struck && repairedStyled.string.contains("~$5/night (~$150/month)"), "Single tildes stay literal in the PDF and Word, as in the pane")
        let repairedString = repairedStyled.string as NSString
        let seedRange = repairedString.range(of: "Seed chart | Garden Seeds")
        let tomatoRange = repairedString.range(of: "Tomato")
        let seedCell = seedRange.location == NSNotFound ? nil
            : (repairedStyled.attribute(.paragraphStyle, at: seedRange.location, effectiveRange: nil) as? NSParagraphStyle).flatMap(DocumentWordWriter.cell)
        let tomatoCell = tomatoRange.location == NSNotFound ? nil
            : (repairedStyled.attribute(.paragraphStyle, at: tomatoRange.location, effectiveRange: nil) as? NSParagraphStyle).flatMap(DocumentWordWriter.cell)
        let seedLink = seedRange.location == NSNotFound ? nil : repairedStyled.attribute(.link, at: seedRange.location, effectiveRange: nil) as? URL
        try check(seedCell?.startingColumn == 0 && tomatoCell?.startingColumn == 1 && seedLink?.absoluteString == "https://example.org/seeds"
                  && !repairedStyled.string.contains("]("), "A table row with a piped link keeps its cells and link, as in the pane")
        let repairedBody = xml(try unzip(try await offMain(.word, repaired), in: root), "word/document.xml")
        try check(!repairedBody.contains("<w:strike/>") && repairedBody.contains("Seed chart | Garden Seeds") && !repairedBody.contains("]("),
                  "The Word file matches the pane's repaired text")
        try check(String(decoding: DocumentDownload.markdown(repaired), as: UTF8.self) == repaired.text, "The Markdown keeps the Library's bytes")

        let linked = DocumentDownloadContent(title: "Links", text: """
        # Links

        See [trusted site](https://trusted.example@evil.example/path), [write to us](mailto:team@example.org), \
        [nowhere](https:///no-host) and [the guide](https://example.org/guide).
        """, sources: [])
        let linkedFolder = try unzip(try await offMain(.word, linked), in: root)
        let linkedBody = xml(linkedFolder, "word/document.xml")
        let linkedRelations = xml(linkedFolder, "word/_rels/document.xml.rels")
        let hyperlinks = linkedBody.components(separatedBy: "<w:hyperlink").count - 1
        try check(hyperlinks == 1 && linkedRelations.contains("https://example.org/guide") && !linkedRelations.contains("evil.example")
                  && !linkedRelations.contains("mailto") && !linkedRelations.contains("no-host"),
                  "In Word only the link the pane would open is a link, found \(hyperlinks)")
        try check(["trusted site", "write to us", "nowhere", "the guide"].allSatisfy(linkedBody.contains), "In Word refused links stay as their text")
        guard let linkedPDF = PDFDocument(data: try await offMain(.pdf, linked)) else { throw Failure(description: "The links PDF opens") }
        let annotations = (0..<linkedPDF.pageCount).flatMap { linkedPDF.page(at: $0)?.annotations ?? [] }.compactMap(\.url)
        try check(annotations.map(\.absoluteString) == ["https://example.org/guide"], "In the PDF only the link the pane would open is a link, found \(annotations)")
        try check(["trusted site", "write to us", "nowhere"].allSatisfy((linkedPDF.string ?? "").contains), "In the PDF refused links stay as their text")

        let repeated = DocumentDownloadContent(title: "Steps", text: "# Steps\n\n1. Measure\n1. Choose\n1. Fit\n", sources: [])
        let repeatedItems = try wordItems(try unzip(try await offMain(.word, repeated), in: root))
        let repeatedMarkers = ["Measure", "Choose", "Fit"].map { item(repeatedItems, $0)?.marker ?? "none" }
        try check(repeatedMarkers == ["1.", "2.", "3."], "In Word a list written 1. 1. 1. counts 1, 2, 3, got \(repeatedMarkers)")
        let repeatedStyled = DocumentDownload.styled(repeated)
        let repeatedPDF = ["Measure", "Choose", "Fit"].map { styledMarker(repeatedStyled, before: $0) ?? "none" }
        try check(repeatedPDF == ["1.", "2.", "3."], "In the PDF a list written 1. 1. 1. counts 1, 2, 3, got \(repeatedPDF)")

        var stranded = 0
        var carried = 0
        for filler in 40...70 {
            let lines = (1...filler).map { "Filler line \($0)." }.joined(separator: "\n\n")
            let text = lines + "\n\n## Stranded heading\n\n### Second heading\n\nBody after the headings.\n\nTail.\n"
            guard let laid = DocumentPDFRenderer.lay(DocumentStyledText.make(text), paper: DocumentDownload.letter) else { continue }
            for page in lastLines(laid) {
                if page.heading { stranded += 1 }
                if page.top { carried += 1 }
            }
        }
        try check(stranded == 0 && carried > 0, "No PDF page ends with a heading, found \(stranded), \(carried) headings carried over")

        let pdfPanel = DocumentDownloadPanel.make(.pdf, fileName: "Plan.pdf", directory: nil)
        let wordPanel = DocumentDownloadPanel.make(.word, fileName: "Plan.docx", directory: nil)
        let markdownPanel = DocumentDownloadPanel.make(.markdown, fileName: "Plan.md", directory: nil)
        try check(pdfPanel.types == [.pdf] && wordPanel.types.map(\.identifier) == ["org.openxmlformats.wordprocessingml.document"]
                  && markdownPanel.types.count == 1 && markdownPanel.types[0].conforms(to: .plainText)
                  && markdownPanel.types[0].preferredFilenameExtension == "md",
                  "The save dialog allows only the chosen format's type, got \(markdownPanel.types)")
        try check(wordPanel.types[0].preferredFilenameExtension == "docx", "The Word type keeps the docx extension")
        let picked = out.appendingPathComponent("Picked plan")
        var seen: DocumentDownloadPanel?
        let pickedNotice = await DocumentDownloadFlow(choose: { panel in seen = panel; return picked }).begin(.pdf, repaired)
        try check(seen?.types == [.pdf] && pickedNotice?.isSaved == true && manager.fileExists(atPath: picked.path)
                  && !manager.fileExists(atPath: out.appendingPathComponent("Picked plan.pdf").path),
                  "The file is written to exactly the place the save dialog returned")
    }

    static func cellParagraphs(_ text: NSAttributedString) -> [NSTextTableBlock] {
        var found: [NSTextTableBlock] = []
        let string = text.string as NSString
        var location = 0
        while location < string.length {
            let range = string.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(range)
            if let style = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
               let cell = DocumentWordWriter.cell(style) {
                found.append(cell)
            }
        }
        return found
    }

    static func thirdReview(root: URL, out: URL, locked: URL) async throws {
        let emptyCell = DocumentDownloadContent(title: "Beds", text: "# Beds\n\n| Bed | Crop |\n| --- | --- |\n| North | |\n", sources: [])
        let emptyStyled = DocumentDownload.styled(emptyCell)
        let styledCells = cellParagraphs(emptyStyled)
        try check(styledCells.count == 4 && styledCells.last?.startingRow == 1 && styledCells.last?.startingColumn == 1,
                  "A table ending in an empty cell keeps that cell, found \(styledCells.count)")
        guard let emptyLaid = DocumentPDFRenderer.lay(emptyStyled, paper: DocumentDownload.letter) else { throw Failure(description: "The table lays out") }
        try check(cellParagraphs(emptyLaid.storage).count == 4, "The PDF keeps the empty last cell")
        let emptyBody = xml(try unzip(try await offMain(.word, emptyCell), in: root), "word/document.xml")
        try check(emptyBody.components(separatedBy: "<w:tc>").count - 1 == 4, "The Word file keeps the empty last cell")

        let crlf = DocumentDownloadContent(title: "Weather", text: "# Weather\r\n\r\nRain [1], wind [3] and frost [7].\r\n", sources: [
            PulseSource(n: 1, title: "Rain outlook", url: "https://example.org/rain"),
            PulseSource(n: 3, title: "Wind outlook", url: "https://example.com/wind"),
            PulseSource(n: 7, title: "Frost outlook", url: "https://example.net/frost"),
        ])
        let crlfItems = try wordItems(try unzip(try await offMain(.word, crlf), in: root))
        let crlfWord = ["Rain outlook", "Wind outlook", "Frost outlook"].map { item(crlfItems, $0)?.marker ?? "none" }
        try check(crlfWord == ["1.", "3.", "7."], "In Word, CRLF text keeps sources 1, 3 and 7, got \(crlfWord)")
        let crlfStyled = DocumentDownload.styled(crlf)
        let crlfPDF = ["Rain outlook", "Wind outlook", "Frost outlook"].map { styledMarker(crlfStyled, before: $0) ?? "none" }
        try check(crlfPDF == ["1.", "3.", "7."], "In the PDF, CRLF text keeps sources 1, 3 and 7, got \(crlfPDF)")

        let paren = DocumentDownloadContent(title: "Steps", text: "# Steps\n\n1) Measure\n2) Choose\n", sources: [])
        let parenItems = try wordItems(try unzip(try await offMain(.word, paren), in: root))
        let parenWord = ["Measure", "Choose"].map { item(parenItems, $0)?.marker ?? "none" }
        let parenStyled = DocumentDownload.styled(paren)
        let parenPDF = ["Measure", "Choose"].map { styledMarker(parenStyled, before: $0) ?? "none" }
        try check(parenWord == ["1)", "2)"] && parenPDF == ["1)", "2)"], "A list written with parentheses keeps them, got \(parenWord) and \(parenPDF)")

        var deep = ""
        for level in 0..<10 { deep += String(repeating: "  ", count: level) + "- level \(level)\n" }
        deep += "\n" + String(repeating: "  ", count: 10) + "3. deepest\n"
        let deepItems = try wordItems(try unzip(try await offMain(.word, DocumentDownloadContent(title: "Deep", text: deep, sources: [])), in: root))
        try check(item(deepItems, "deepest")?.marker == "3." && item(deepItems, "deepest")?.level == 8,
                  "In Word, a list nested past nine levels keeps its own numbering, got \(String(describing: item(deepItems, "deepest")?.marker))")

        let quoted = DocumentDownloadContent(title: "Quote", text: "> Before the table.\n>\n> | A | B |\n> | --- | --- |\n> | shallowcell | y |\n", sources: [])
        let quotedBody = xml(try unzip(try await offMain(.word, quoted), in: root), "word/document.xml")
        let tableXML = quotedBody.range(of: "<w:tbl>").flatMap { start in
            quotedBody.range(of: "</w:tbl>").map { String(quotedBody[start.lowerBound..<$0.upperBound]) }
        } ?? ""
        try check(!tableXML.isEmpty && !tableXML.contains("pBdr") && !tableXML.contains("<w:ind ") && tableXML.contains("<w:tblInd"),
                  "In Word, a table in a quote has plain cells and sits indented with the quote")
        let deepQuoted = DocumentDownloadContent(title: "Quote", text: "> Outer.\n>\n> > | A | B |\n> > | --- | --- |\n> > | deepcell | z |\n", sources: [])
        for item in [quoted, deepQuoted] {
            let quotedPDF = PDFDocument(data: try await offMain(.pdf, item))?.string ?? ""
            try check(quotedPDF.contains("shallowcell") || quotedPDF.contains("deepcell"),
                      "A PDF with a table inside a quote is drawn with its cells")
            let cells = cellParagraphs(DocumentDownload.styled(item))
            let styled = DocumentDownload.styled(item)
            var quoteInCell = false
            styled.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: styled.length)) { value, _, _ in
                if let style = value as? NSParagraphStyle, style.textBlocks.contains(where: { $0 is NSTextTableBlock }),
                   style.textBlocks.contains(where: { !($0 is NSTextTableBlock) }) { quoteInCell = true }
            }
            try check(!cells.isEmpty && !quoteInCell && (cells.first?.table.width(for: .margin, edge: .minX) ?? 0) > 0,
                      "A table cell inside a quote carries only its own block and the table keeps the quote's indent")
        }

        let nestedQuote = DocumentDownloadContent(title: "Quotes", text: "> Outer line.\n>\n> > Inner line.\n> >\n> > ---\n> >\n> > After the rule.\n", sources: [])
        let nestedBody = xml(try unzip(try await offMain(.word, nestedQuote), in: root), "word/document.xml")
        let borderBlocks = nestedBody.components(separatedBy: "<w:pBdr>").dropFirst().map { $0.components(separatedBy: "</w:pBdr>").first ?? "" }
        let innerIndents = ["Inner line", "After the rule"].map { needle -> String? in
            guard let found = nestedBody.range(of: needle) else { return nil }
            let before = nestedBody[..<found.lowerBound]
            guard let start = before.range(of: "<w:p>", options: .backwards) else { return nil }
            return String(nestedBody[start.lowerBound..<found.lowerBound])
        }
        try check(!borderBlocks.isEmpty && borderBlocks.allSatisfy { $0.components(separatedBy: "<w:left ").count <= 2 && $0.components(separatedBy: "<w:bottom ").count <= 2 }
                  && borderBlocks.contains { $0.contains("<w:bottom ") && $0.contains("<w:left ") },
                  "In Word, each paragraph border has one left and one bottom edge, even in a nested quote")
        let outerIndent = nestedBody.range(of: "Outer line").flatMap { found in
            nestedBody[..<found.lowerBound].range(of: "<w:p>", options: .backwards).map { String(nestedBody[$0.lowerBound..<found.lowerBound]) }
        }
        func left(_ text: String?) -> Int { Int(text?.components(separatedBy: "<w:ind w:left=\"").dropFirst().first?.prefix { $0.isNumber } ?? "") ?? 0 }
        try check(innerIndents.allSatisfy { left($0) > left(outerIndent) } && left(outerIndent) > 0,
                  "In Word, a nested quote is indented further than its outer quote")

        let uncited = DocumentDownloadContent(title: "Frost", text: "# Frost\n\nCover the beds on cold nights.\n", sources: [
            PulseSource(n: 1, title: "Frost outlook", url: "https://example.com/frost"),
            PulseSource(n: 2, title: "Saved note", url: "file:///notes/note.txt"),
        ])
        let uncitedMarkdown = DocumentDownload.markdownText(uncited)
        try check(uncitedMarkdown == "# Frost\n\nCover the beds on cold nights.\n\n## Sources\n\n1. Frost outlook (https://example.com/frost)\n",
                  "Sources without markers are listed in the Markdown, and an unsafe one is left out, got \(uncitedMarkdown.debugDescription)")
        try check(CitationResolver.exportText(uncited.text, sources: uncited.sources) == uncited.text, "The Library's export of the same text is unchanged")
        let uncitedBody = xml(try unzip(try await offMain(.word, uncited), in: root), "word/document.xml")
        let uncitedPDF = PDFDocument(data: try await offMain(.pdf, uncited))?.string ?? ""
        try check(uncitedBody.contains("Frost outlook") && uncitedPDF.contains("Frost outlook") && !uncitedBody.contains("Saved note")
                  && !uncitedPDF.contains("Saved note"), "Sources without markers are listed in the PDF and Word too")
        let written = DocumentDownloadContent(title: "Frost", text: "# Frost\n\nCover the beds.\n\n## Sources\n\n1. Frost outlook (https://example.com/frost)\n",
                                              sources: [PulseSource(n: 1, title: "Frost outlook", url: "https://example.com/frost")])
        try check(DocumentDownload.markdownText(written) == written.text, "A document with its own written list is not given a second one")
        let marked = DocumentDownloadContent(title: "Frost", text: "# Frost\n\nCover the beds [1].\n",
                                             sources: [PulseSource(n: 1, title: "Frost outlook", url: "https://example.com/frost")])
        try check(DocumentDownload.markdownText(marked) == CitationResolver.exportText(marked.text, sources: marked.sources),
                  "With markers the download still equals the Library's export")

        let margin = DocumentPDFRenderer.margin
        try check(DocumentDownload.paper(from: CGSize(width: 595, height: 842)) == CGSize(width: 595, height: 842)
                  && DocumentDownload.paper(from: CGSize(width: margin * 2, height: 842)) == DocumentDownload.letter
                  && DocumentDownload.paper(from: CGSize(width: margin * 2 + 1, height: margin * 2 + 1)) == CGSize(width: margin * 2 + 1, height: margin * 2 + 1)
                  && DocumentDownload.paper(from: .zero) == DocumentDownload.letter,
                  "The print paper is used whenever it leaves room for text inside the margins")

        let opened = OpenWorkDocument(referenceID: UUID(), artifact: nil, conversationID: "c")
        let writing = WorkDocument(id: opened.referenceID?.uuidString ?? "", title: "Plan", text: "# Plan\n", sources: [], finished: false, status: "")
        let finished = WorkDocument(id: "artifact-plan", title: "Plan", text: "# Plan\n\nDone.\n", sources: [], finished: true, status: "")
        let writingKey = WorkDocumentPane(document: writing, opened: opened, onClose: {}).downloadKey
        let finishedKey = WorkDocumentPane(document: finished, opened: opened, onClose: {}).downloadKey
        let otherKey = WorkDocumentPane(document: finished, opened: OpenWorkDocument(referenceID: UUID(), artifact: nil, conversationID: "c"),
                                        onClose: {}).downloadKey
        try check(writingKey == finishedKey && writingKey != otherKey, "The open document keeps one key from writing to finished")
        let slow = DocumentDownloadFlow(choose: { _ in locked }, convert: { (format, content, paper) throws(DocumentDownloadError) -> Data in
            Thread.sleep(forTimeInterval: 0.4)
            return try DocumentDownload.data(format, content, paper: paper)
        })
        let notices = DocumentDownloadNotices()
        notices.show(document: writingKey)
        let pending = Task { await notices.begin(.word, DocumentDownloadContent(title: "Plan", text: writing.text, sources: []), flow: slow, announce: false) }
        try await Task.sleep(for: .milliseconds(100))
        notices.show(document: finishedKey)
        await pending.value
        try check(notices.notice?.isSaved == false && notices.notice?.canChooseLocation == true,
                  "A save started while the document was written still shows its result after it finishes")

        let shared = DocumentDownloadNotices()
        let wide = WorkDocumentPane(document: writing, opened: opened, onClose: {}, notices: shared)
        let filled = WorkDocumentPane(document: writing, fills: true, opened: opened, onClose: {}, notices: shared)
        try check(wide.notices === shared && filled.notices === shared && wide.downloadKey == filled.downloadKey,
                  "Both places the pane is drawn share one set of save notices and one key")
        shared.show(document: wide.downloadKey)
        let crossing = Task { await shared.begin(.word, DocumentDownloadContent(title: "Plan", text: writing.text, sources: []), flow: slow, announce: false) }
        try await Task.sleep(for: .milliseconds(100))
        shared.show(document: filled.downloadKey)
        await crossing.value
        try check(shared.notice?.isSaved == false, "A save started in the side pane shows its result after the pane fills the window")
    }

    static func buttonElements(_ element: Any) -> [NSObject] {
        guard let object = element as? NSObject else { return [] }
        var found: [NSObject] = []
        if MenuAccessSelftest.role(object) == NSAccessibility.Role.button.rawValue,
           object.responds(to: NSSelectorFromString("accessibilityPerformPress")) {
            found.append(object)
        }
        return found + MenuAccessSelftest.children(object).flatMap(buttonElements)
    }

    static func labelledTexts(_ element: Any) -> [String] {
        guard let object = element as? NSObject else { return [] }
        var found: [String] = []
        let role = MenuAccessSelftest.role(object)
        if role != NSAccessibility.Role.button.rawValue, role != NSAccessibility.Role.window.rawValue, !role.isEmpty {
            let value = (MenuAccessSelftest.send(object, "accessibilityValue") as? String) ?? ""
            let label = (MenuAccessSelftest.send(object, "accessibilityLabel") as? String) ?? ""
            found.append(value.isEmpty ? label : value)
        }
        return found + MenuAccessSelftest.children(object).flatMap(labelledTexts)
    }

    static func listRows() throws {
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = NSApplication.shared.accessibilityAttributeValue(enhanced) ?? false
        NSApplication.shared.accessibilitySetValue(true, forAttribute: enhanced)
        defer { NSApplication.shared.accessibilitySetValue(previous, forAttribute: enhanced) }
        var chosen: [DocumentDownloadFormat] = []
        let hosting = NSHostingView(rootView: DocumentDownloadList { chosen.append($0) })
        let fitted = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: fitted)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: fitted.width, height: fitted.height), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        MenuAccessSelftest.settle()
        hosting.layoutSubtreeIfNeeded()
        let rows = buttonElements(window)
        let labels = rows.map { (MenuAccessSelftest.send($0, "accessibilityLabel") as? String) ?? "" }
        let texts = labelledTexts(window)
        if let first = rows.first { _ = first.perform(NSSelectorFromString("accessibilityPerformPress")) }
        MenuAccessSelftest.settle()
        window.orderOut(nil)
        window.contentView = nil
        try check(labels == ["Word", "PDF", "Markdown"], "The download list is three buttons, Word, PDF, Markdown, found \(labels)")
        try check(chosen == [.word], "Pressing the first row chooses Word, got \(chosen)")
        typealias Metrics = DocumentDownloadListMetrics
        let rowsOnly = 3 * Metrics.rowHeight + 2 * Metrics.panelPadding
        let labelLine = NSFont.systemFont(ofSize: Metrics.label)
        let labelBlock = labelLine.ascender - labelLine.descender + labelLine.leading + Metrics.labelBaseline + labelLine.descender
        try check(abs(fitted.width - Metrics.panelWidth) < 1 && abs(fitted.height - rowsOnly - labelBlock) < 2,
                  "The list is the label and three rows at the reference's proportions, got \(fitted), expected \(rowsOnly + labelBlock)")
        try check(texts.contains(DocumentDownloadList.heading), "The list carries the Download as label, found \(texts)")
        try check(abs(Metrics.rowHeight / Metrics.title - 80.0 / 24) < 0.001 && abs(Metrics.rowWidth / Metrics.title - 883.0 / 24) < 0.001
                  && abs(Metrics.tile / Metrics.title - 57.0 / 24) < 0.001 && abs(Metrics.titleGap / Metrics.title - 16.0 / 24) < 0.001
                  && abs(Metrics.glyphInset / Metrics.title - 20.0 / 24) < 0.001,
                  "The list's sizes keep the reference's ratios to the title")
        let markBounds = MarkdownMarkShape().path(in: CGRect(x: 0, y: 0, width: 37, height: 24)).boundingRect
        try check(abs(markBounds.width - 37) < 0.01 && abs(markBounds.height - 24) < 0.01
                  && abs(Metrics.markdownWidth / Metrics.tile - 37.0 / 57) < 0.001 && abs(Metrics.pdfSide / Metrics.tile - 30.0 / 57) < 0.001,
                  "The Markdown and PDF marks keep the reference's size within the tile, got \(markBounds)")
        let pdfMark = NSHostingView(rootView: PDFMark()).fittingSize
        try check(abs(pdfMark.width - Metrics.pdfSide) <= 1 && abs(pdfMark.height - Metrics.pdfSide) <= 1 && pdfMark.width == pdfMark.height,
                  "The PDF mark keeps its measured square, got \(pdfMark)")
        let glyphBounds = DownloadGlyphShape().path(in: CGRect(x: 0, y: 0, width: 24, height: 23)).boundingRect
        try check(abs(glyphBounds.width - 24) < 0.01 && abs(glyphBounds.height - 23) < 0.01
                  && abs(Metrics.glyphStroke / Metrics.glyphWidth - 2.5 / 24) < 0.001,
                  "The download glyph fills its box and keeps the reference's stroke ratio, got \(glyphBounds)")
    }

    static func pageBitmap(_ page: PDFPage) -> NSBitmapImageRep? {
        let bounds = page.bounds(for: .mediaBox)
        let image = page.thumbnail(of: NSSize(width: bounds.width * 2, height: bounds.height * 2), for: .mediaBox)
        return image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))
    }

    static func lastRow(_ bitmap: NSBitmapImageRep, minimum: Int = 1, _ matches: (NSColor) -> Bool) -> Int? {
        var found: Int?
        for y in 0..<bitmap.pixelsHigh {
            var count = 0
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 1) {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), matches(color) { count += 1 }
            }
            if count >= minimum { found = y }
        }
        return found
    }

    static func fourthReview(root: URL) async throws {
        let listed = DocumentDownloadContent(title: "Inside", text: "- Item with a table\n\n  | A | B |\n  | --- | --- |\n  | listcell | two |\n", sources: [])
        let quotedCode = DocumentDownloadContent(title: "Inside", text: "> Intro.\n>\n> ```\n> quotedcode line\n> ```\n", sources: [])
        try check((PDFDocument(data: try await offMain(.pdf, listed))?.string ?? "").contains("listcell"), "A PDF with a table inside a list item is drawn with its cells")
        try check((PDFDocument(data: try await offMain(.pdf, quotedCode))?.string ?? "").contains("quotedcode"), "A PDF with a code block inside a quote is drawn")

        let titled = DocumentDownloadContent(title: "Titles", text: "# Titles\n\nSee [1] and [2].\n", sources: [
            PulseSource(n: 1, title: "Using __init__ and *args | Python docs", url: "https://example.org/python"),
            PulseSource(n: 2, title: "Line one\nLine two", url: "https://example.org/lines"),
        ])
        try check(DocumentDownload.markdownText(titled) == CitationResolver.exportText(titled.text, sources: titled.sources),
                  "The Markdown file keeps the Library's bytes for source titles")
        let titledStyled = DocumentDownload.styled(titled)
        let titledString = titledStyled.string as NSString
        let literal = titledString.range(of: "Using __init__ and *args | Python docs")
        var plainTitle = literal.location != NSNotFound
        if plainTitle {
            titledStyled.enumerateAttribute(.font, in: titledString.paragraphRange(for: literal)) { value, _, _ in
                if let font = value as? NSFont, font.fontDescriptor.symbolicTraits.contains(.bold) || font.fontDescriptor.symbolicTraits.contains(.italic) {
                    plainTitle = false
                }
            }
        }
        try check(plainTitle, "In the PDF and Word a source title is its literal text, not bold or italic")
        let joined = titledString.range(of: "Line one Line two")
        try check(joined.location != NSNotFound && styledMarker(titledStyled, before: "Line one Line two") == "2.",
                  "A source title with a line break stays one entry")
        let titledBody = xml(try unzip(try await offMain(.word, titled), in: root), "word/document.xml")
        try check(titledBody.contains("Using __init__ and *args | Python docs") && titledBody.contains("Line one Line two"),
                  "The Word file shows source titles as written")

        let codeEnd = DocumentDownloadContent(title: "End", text: "# End\n\nIntro line.\n\n```\nlast code line\n```\n", sources: [])
        guard let codePDF = PDFDocument(data: try await offMain(.pdf, codeEnd)), let codePage = codePDF.page(at: codePDF.pageCount - 1),
              let codeBitmap = pageBitmap(codePage) else { throw Failure(description: "The code-ending PDF draws") }
        let shadeBottom = lastRow(codeBitmap, minimum: 40) { abs($0.redComponent - 0.95) < 0.015 && abs($0.blueComponent - 0.95) < 0.015 }
        let inkBottom = lastRow(codeBitmap) { $0.redComponent < 0.4 }
        try check(shadeBottom != nil && inkBottom != nil && (shadeBottom ?? 0) - (inkBottom ?? 0) >= 20,
                  "A document ending in a code block keeps the block's bottom padding on the last page, shade \(String(describing: shadeBottom)) ink \(String(describing: inkBottom))")
        let ruleEnd = DocumentDownloadContent(title: "End", text: "# End\n\nIntro line.\n\n---\n", sources: [])
        guard let rulePDF = PDFDocument(data: try await offMain(.pdf, ruleEnd)), let rulePage = rulePDF.page(at: rulePDF.pageCount - 1),
              let ruleBitmap = pageBitmap(rulePage) else { throw Failure(description: "The rule-ending PDF draws") }
        let ruleRow = lastRow(ruleBitmap, minimum: ruleBitmap.pixelsWide / 2) { $0.redComponent < 0.85 && $0.redComponent > 0.4 }
        try check(ruleRow != nil, "A document ending in a rule keeps the rule on the last page")

        for ending in ["```\nlast code line\n```\n", "---\n", "> last quoted line\n", "| A | B |\n| --- | --- |\n| one | two |\n"] {
            for filler in 40...70 {
                let text = (1...filler).map { "Filler line \($0)." }.joined(separator: "\n\n") + "\n\n" + ending
                guard let laid = DocumentPDFRenderer.lay(DocumentStyledText.make(text), paper: DocumentDownload.letter),
                      let lastPage = laid.pages.last else { throw Failure(description: "The document lays out") }
                let used = laid.layout.usedRect(for: laid.container).maxY
                try check(abs(lastPage.bottom - used) < 0.5 && lastPage.top < used - 0.5,
                          "The last page ends with the text and no page is added for space under the last block, \(filler) lines, bottom \(lastPage.bottom), used \(used)")
            }
        }

        let trailing = DocumentDownloadContent(title: "Heaters", text: "| Heater | Notes |\n| --- | --- |\n| Fan | 2 kW<br>fan assisted<br> |\n\nLast words<br>\n", sources: [])
        let trailingStyled = DocumentDownload.styled(trailing)
        try check(trailingStyled.string.contains("2 kW\u{2028}fan assisted\n") && trailingStyled.string.contains("Last words") && !trailingStyled.string.contains("Last words\u{2028}"),
                  "A line break tag at the end of a cell or paragraph adds no empty line")
        let trailingBody = xml(try unzip(try await offMain(.word, trailing), in: root), "word/document.xml")
        try check(!trailingBody.contains("fan assisted</w:t><w:br/>") && !trailingBody.contains("Last words</w:t><w:br/>"),
                  "In Word a line break tag at the end adds no empty line")

        let broken = DocumentDownloadContent(title: "Heaters", text: "| Heater | Notes |\n| --- | --- |\n| Fan | 2 kW<br>fan assisted |\n\nOne<br/> two<BR>three\n", sources: [])
        let brokenStyled = DocumentDownload.styled(broken)
        try check(brokenStyled.string.contains("2 kW\u{2028}fan assisted") && brokenStyled.string.contains("One\u{2028}two\u{2028}three")
                  && !brokenStyled.string.contains("<br"), "A line break tag breaks the line, as in the pane")
        let brokenBody = xml(try unzip(try await offMain(.word, broken), in: root), "word/document.xml")
        try check(brokenBody.contains("2 kW</w:t><w:br/>") && !brokenBody.contains("&lt;br"), "In Word a line break tag is a line break")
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

        try check(DocumentDownloadFormat.allCases.map(\.title) == ["Word", "PDF", "Markdown"], "The formats read Word, PDF, Markdown in that order")
        try listRows()
        try check(WorkDocumentPane.drawsDownloads(asked: true, renderSafe: true, text: "# Plan")
                  && !WorkDocumentPane.drawsDownloads(asked: true, renderSafe: false, text: "# Plan")
                  && !WorkDocumentPane.drawsDownloads(asked: false, renderSafe: true, text: "# Plan")
                  && !WorkDocumentPane.drawsDownloads(asked: true, renderSafe: true, text: ""),
                  "The open download list is drawn in the pane only for a picture, never in the app")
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
        bitmap?.size = NSSize(width: 8, height: 8)
        for x in 0..<8 { for y in 0..<8 { bitmap?.setColor(NSColor(srgbRed: 0.8, green: 0.2, blue: 0.1, alpha: 1), atX: x, y: y) } }
        try bitmap?.representation(using: .png, properties: [:])?.write(to: dot)
        try check(manager.fileExists(atPath: dot.path), "The test picture is on disk")
        for address in [dot.absoluteString, dot.path] {
            let pictured = DocumentDownloadContent(title: "Dot", text: "# Dot\n\nBefore ![A red dot](\(address)) after.\n", sources: [])
            let picturedWord = try unzip(try await offMain(.word, pictured), in: root)
            let media = (try? manager.contentsOfDirectory(atPath: picturedWord.appendingPathComponent("word").path)) ?? []
            let picturedBody = xml(picturedWord, "word/document.xml")
            try check(!media.contains("media") && !picturedBody.contains("drawing") && picturedBody.contains("A red dot"),
                      "A local picture is not placed in Word, only its alt text")
            let picturedPDF = try await offMain(.pdf, pictured)
            let raw = String(decoding: picturedPDF, as: UTF8.self)
            try check(!raw.contains("/Subtype /Image") && (PDFDocument(data: picturedPDF)?.string ?? "").contains("A red dot"),
                      "A local picture is not placed in the PDF, only its alt text")
        }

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
        let cancelled = DocumentDownloadFlow(choose: { panel in offered.append(panel.fileName); return nil })
        try check(await cancelled.begin(.pdf, content) == nil, "A cancelled dialog returns nothing")
        try check(offered == ["Greenhouse heating plan.pdf"], "The dialog is offered the suggested name, got \(offered)")
        try check(try manager.contentsOfDirectory(atPath: out.path).sorted() == before, "A cancelled dialog writes nothing")

        for format in DocumentDownloadFormat.allCases {
            let chosen = out.appendingPathComponent(DocumentDownload.fileName(title: content.title, format: format))
            let flow = DocumentDownloadFlow(choose: { _ in chosen })
            let outcome = await flow.begin(format, content)
            try check(outcome?.isSaved == true && outcome?.message == "Saved \"\(chosen.lastPathComponent)\".", "Choosing a place saves the \(format.title) file, got \(String(describing: outcome))")
            try check(manager.fileExists(atPath: chosen.path), "The \(format.title) file is where the dialog pointed")
        }
        let blocked = DocumentDownloadFlow(choose: { _ in lockedDestination })
        let blockedNotice = await blocked.begin(.word, content)
        guard case .failed(let blockedAttempt, let blockedProblem) = blockedNotice, blockedProblem == .notAllowed,
              blockedAttempt.source == .document(.word) else {
            throw Failure(description: "A blocked place returns the typed error, got \(String(describing: blockedNotice))")
        }
        let direct = await blocked.run(.word, content, to: lockedDestination, paper: DocumentDownload.letter)
        try check(direct == .failed(.write(.notAllowed)), "Writing to a blocked place returns the typed error")
        try check(!manager.fileExists(atPath: lockedDestination.path), "A blocked place leaves no file")
        try await pane(content, out: out, locked: lockedDestination)
        try await review(root: root, out: out, pdf: pdf)
        try await secondReview(root: root, out: out)
        try await thirdReview(root: root, out: out, locked: lockedDestination)
        try await fourthReview(root: root)
        print("document downloads: Markdown, PDF \(pdf.pageCount)p, Word, long PDF \(longDocument.pageCount)p, \(words) words OK")
    }
}
