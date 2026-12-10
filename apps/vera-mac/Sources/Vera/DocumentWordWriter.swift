import AppKit

struct DocumentWordWriter {
    static let bodyFont = "Helvetica Neue"
    static let monoFont = "Menlo"
    static let mainNamespace = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    static let relationNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    private struct Abstract {
        let bullet: String?
        let close: String
        let start: Int
    }

    private struct Numbering {
        let abstract: Int
        let level: Int
        let start: Int?
    }

    let text: NSAttributedString
    let title: String
    let paper: CGSize
    let margin: CGFloat
    private var relations: [(id: String, type: String, target: String, external: Bool)] = []
    private var links: [String: String] = [:]
    private var abstracts: [Abstract] = []
    private var nums: [Numbering] = []
    private var listAbstract: [ObjectIdentifier: Int] = [:]
    private var listNum: [ObjectIdentifier: Int] = [:]
    private var listNext: [ObjectIdentifier: Int] = [:]

    init(text: NSAttributedString, title: String, paper: CGSize, margin: CGFloat) {
        self.text = text
        self.title = title
        self.paper = paper
        self.margin = margin
    }

    static func data(_ text: NSAttributedString, title: String, paper: CGSize, margin: CGFloat) -> Data? {
        var writer = DocumentWordWriter(text: text, title: title, paper: paper, margin: margin)
        return writer.archive()
    }

    static func escape(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.utf8.count)
        for scalar in value.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t", "\n", "\r": out.unicodeScalars.append(scalar)
            default:
                if scalar.value < 0x20 || (0xFFFE...0xFFFF).contains(scalar.value) || (0xD800...0xDFFF).contains(scalar.value) { continue }
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    static func twips(_ points: CGFloat) -> Int { Int((points * 20).rounded()) }

    static func hex(_ color: NSColor?) -> String? {
        guard let color = color?.usingColorSpace(.sRGB) else { return nil }
        func part(_ value: CGFloat) -> String { String(format: "%02X", Int((max(0, min(1, value)) * 255).rounded())) }
        return part(color.redComponent) + part(color.greenComponent) + part(color.blueComponent)
    }

    private mutating func relation(_ type: String, _ target: String, external: Bool = false) -> String {
        let id = "rId\(relations.count + 1)"
        relations.append((id, type, target, external))
        return id
    }

    private mutating func archive() -> Data? {
        _ = relation("http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles", "styles.xml")
        let body = documentBody()
        let hasNumbering = !nums.isEmpty
        if hasNumbering {
            _ = relation("http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering", "numbering.xml")
        }
        let document = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="\(Self.mainNamespace)" xmlns:r="\(Self.relationNamespace)"><w:body>\(body)\
        <w:sectPr><w:pgSz w:w="\(Self.twips(paper.width))" w:h="\(Self.twips(paper.height))"/>\
        <w:pgMar w:top="\(Self.twips(margin))" w:right="\(Self.twips(margin))" w:bottom="\(Self.twips(margin))" \
        w:left="\(Self.twips(margin))" w:header="0" w:footer="0" w:gutter="0"/></w:sectPr></w:body></w:document>
        """
        let rels = relations.map { item in
            "<Relationship Id=\"\(item.id)\" Type=\"\(item.type)\" Target=\"\(Self.escape(item.target))\"\(item.external ? " TargetMode=\"External\"" : "")/>"
        }.joined()
        var entries: [(name: String, data: Data)] = [
            ("[Content_Types].xml", Data(contentTypes(numbering: hasNumbering).utf8)),
            ("_rels/.rels", Data(rootRelations.utf8)),
            ("docProps/core.xml", Data(core.utf8)),
            ("word/document.xml", Data(document.utf8)),
            ("word/styles.xml", Data(styles.utf8)),
            ("word/_rels/document.xml.rels", Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(rels)</Relationships>
            """.utf8)),
        ]
        if hasNumbering { entries.append(("word/numbering.xml", Data(numbering().utf8))) }
        return DocumentZip.make(entries)
    }

    private func contentTypes(numbering: Bool) -> String {
        let main = "application/vnd.openxmlformats-officedocument.wordprocessingml"
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
        <Default Extension="xml" ContentType="application/xml"/>\
        <Override PartName="/word/document.xml" ContentType="\(main).document.main+xml"/>\
        <Override PartName="/word/styles.xml" ContentType="\(main).styles+xml"/>\
        \(numbering ? "<Override PartName=\"/word/numbering.xml\" ContentType=\"\(main).numbering+xml\"/>" : "")\
        <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>\
        </Types>
        """
    }

    private var rootRelations: String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>\
        <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>\
        </Relationships>
        """
    }

    private var core: String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" \
        xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>\(Self.escape(title))</dc:title></cp:coreProperties>
        """
    }

    private var styles: String {
        let headings = DocumentStyledText.headingSizes.enumerated().map { index, size in
            """
            <w:style w:type="paragraph" w:styleId="Heading\(index + 1)"><w:name w:val="heading \(index + 1)"/>\
            <w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:outlineLvl w:val="\(index)"/></w:pPr>\
            <w:rPr><w:b/><w:sz w:val="\(Int((size * 2).rounded()))"/></w:rPr></w:style>
            """
        }.joined()
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="\(Self.mainNamespace)"><w:docDefaults><w:rPrDefault><w:rPr>\
        <w:rFonts w:ascii="\(Self.bodyFont)" w:hAnsi="\(Self.bodyFont)" w:eastAsia="\(Self.bodyFont)" w:cs="\(Self.bodyFont)"/>\
        <w:color w:val="000000"/><w:sz w:val="\(Int(DocumentStyledText.bodySize * 2))"/></w:rPr></w:rPrDefault>\
        <w:pPrDefault><w:pPr><w:spacing w:after="0" w:line="264" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>\
        <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>\
        \(headings)\
        <w:style w:type="table" w:default="1" w:styleId="TableNormal"><w:name w:val="Normal Table"/>\
        <w:tblPr><w:tblCellMar><w:top w:w="0" w:type="dxa"/><w:left w:w="108" w:type="dxa"/>\
        <w:bottom w:w="0" w:type="dxa"/><w:right w:w="108" w:type="dxa"/></w:tblCellMar></w:tblPr></w:style>\
        </w:styles>
        """
    }

    private func numbering() -> String {
        var abstractXML = ""
        for (index, abstract) in abstracts.enumerated() {
            var lvls = ""
            for level in 0..<9 {
                let format = abstract.bullet == nil ? "decimal" : "bullet"
                let label = abstract.bullet.map(Self.escape) ?? "%\(level + 1)\(abstract.close)"
                let indent = Self.twips(CGFloat(level + 1) * DocumentStyledText.listStep)
                lvls += """
                <w:lvl w:ilvl="\(level)"><w:start w:val="\(abstract.start)"/><w:numFmt w:val="\(format)"/>\
                <w:lvlText w:val="\(label)"/><w:lvlJc w:val="left"/>\
                <w:pPr><w:ind w:left="\(indent)" w:hanging="\(Self.twips(DocumentStyledText.listStep - 4))"/></w:pPr></w:lvl>
                """
            }
            abstractXML += "<w:abstractNum w:abstractNumId=\"\(index)\"><w:multiLevelType w:val=\"multilevel\"/>\(lvls)</w:abstractNum>"
        }
        var numXML = ""
        for (index, num) in nums.enumerated() {
            numXML += "<w:num w:numId=\"\(index + 1)\"><w:abstractNumId w:val=\"\(num.abstract)\"/>"
            if let start = num.start {
                numXML += "<w:lvlOverride w:ilvl=\"\(num.level)\"><w:startOverride w:val=\"\(start)\"/></w:lvlOverride>"
            }
            numXML += "</w:num>"
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:numbering xmlns:w="\(Self.mainNamespace)">\(abstractXML)\(numXML)</w:numbering>
        """
    }

    private mutating func numberID(for list: NSTextList, level: Int, number: Int?) -> Int {
        let key = ObjectIdentifier(list)
        let abstract: Int
        if let known = listAbstract[key] {
            abstract = known
        } else {
            let bullet: String? = DocumentStyledText.isNumbered(list.markerFormat)
                ? nil : (list.markerFormat == .circle ? "\u{25E6}" : "\u{2022}")
            let close = list.markerFormat == DocumentStyledText.numberedParen ? ")" : "."
            abstracts.append(Abstract(bullet: bullet, close: close, start: list.startingItemNumber))
            abstract = abstracts.count - 1
            listAbstract[key] = abstract
        }
        let id: Int
        if let current = listNum[key], number == nil || number == listNext[key] {
            id = current
        } else {
            let override = listNum[key] != nil || (number != nil && number != list.startingItemNumber) ? number : nil
            nums.append(Numbering(abstract: abstract, level: level, start: override))
            id = nums.count
            listNum[key] = id
        }
        if let number { listNext[key] = number + 1 }
        return id
    }

    private mutating func documentBody() -> String {
        let string = text.string as NSString
        var paragraphs: [(range: NSRange, style: NSParagraphStyle)] = []
        var location = 0
        while location < string.length {
            let range = string.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(range)
            var content = range
            while content.length > 0, let last = UnicodeScalar(string.character(at: NSMaxRange(content) - 1)),
                  CharacterSet.newlines.contains(last), last != "\u{2028}" {
                content.length -= 1
            }
            let style = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle ?? .default
            paragraphs.append((content, style))
        }
        var body = ""
        var index = 0
        while index < paragraphs.count {
            if let table = Self.cell(paragraphs[index].style)?.table {
                var cells: [(NSRange, NSParagraphStyle, NSTextTableBlock)] = []
                while index < paragraphs.count, let block = Self.cell(paragraphs[index].style), block.table === table {
                    cells.append((paragraphs[index].range, paragraphs[index].style, block))
                    index += 1
                }
                body += self.table(table, cells)
            } else {
                body += paragraph(paragraphs[index].range, paragraphs[index].style)
                index += 1
            }
        }
        return body
    }

    static func cell(_ style: NSParagraphStyle) -> NSTextTableBlock? {
        style.textBlocks.compactMap { $0 as? NSTextTableBlock }.last
    }

    private mutating func table(_ table: NSTextTable, _ cells: [(NSRange, NSParagraphStyle, NSTextTableBlock)]) -> String {
        let columns = max(1, table.numberOfColumns)
        var inset = table.width(for: .margin, edge: .minX)
        if let first = cells.first {
            for block in first.1.textBlocks where !(block is NSTextTableBlock) {
                inset += block.width(for: .margin, edge: .minX)
                if block.width(for: .border, edge: .minX) > 0 { inset += 12 }
            }
        }
        let width = Self.twips(max(72, paper.width - margin * 2 - inset))
        let border = Self.hex(DocumentStyledText.rule) ?? "999999"
        let edges = ["top", "left", "bottom", "right", "insideH", "insideV"]
            .map { "<w:\($0) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"\(border)\"/>" }.joined()
        var out = "<w:tbl><w:tblPr><w:tblW w:w=\"\(width)\" w:type=\"dxa\"/>"
        if inset > 0 { out += "<w:tblInd w:w=\"\(Self.twips(inset))\" w:type=\"dxa\"/>" }
        out += "<w:tblBorders>\(edges)</w:tblBorders>"
        out += "<w:tblLayout w:type=\"autofit\"/><w:tblCellMar><w:top w:w=\"60\" w:type=\"dxa\"/><w:left w:w=\"80\" w:type=\"dxa\"/>"
        out += "<w:bottom w:w=\"60\" w:type=\"dxa\"/><w:right w:w=\"80\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr><w:tblGrid>"
        out += String(repeating: "<w:gridCol w:w=\"\(width / columns)\"/>", count: columns) + "</w:tblGrid>"
        let rows = Dictionary(grouping: cells, by: { $0.2.startingRow })
        for row in rows.keys.sorted() {
            let entries = rows[row] ?? []
            let header = row == 0 && entries.contains { $0.2.backgroundColor != nil }
            out += "<w:tr>" + (header ? "<w:trPr><w:tblHeader/></w:trPr>" : "")
            for column in 0..<columns {
                let inCell = entries.filter { $0.2.startingColumn == column }
                let shade = inCell.first.flatMap { Self.hex($0.2.backgroundColor) }
                out += "<w:tc><w:tcPr><w:tcW w:w=\"\(width / columns)\" w:type=\"dxa\"/>"
                if let shade { out += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(shade)\"/>" }
                out += "</w:tcPr>"
                if inCell.isEmpty {
                    out += "<w:p/>"
                } else {
                    for entry in inCell { out += paragraph(entry.0, entry.1) }
                }
                out += "</w:tc>"
            }
            out += "</w:tr>"
        }
        return out + "</w:tbl><w:p><w:pPr><w:spacing w:after=\"0\"/></w:pPr></w:p>"
    }

    private mutating func paragraph(_ range: NSRange, _ style: NSParagraphStyle) -> String {
        let string = text.string as NSString
        var content = range
        var lead = ""
        var numbering = ""
        var listed = false
        var hanging: CGFloat = 0
        if !style.textLists.isEmpty, content.length > 0, string.character(at: content.location) == 9 {
            let rest = NSRange(location: content.location + 1, length: content.length - 1)
            let tab = string.range(of: "\t", options: [], range: rest)
            if tab.location != NSNotFound {
                let marker = string.substring(with: NSRange(location: rest.location, length: tab.location - rest.location))
                content = NSRange(location: NSMaxRange(tab), length: NSMaxRange(content) - NSMaxRange(tab))
                let level = min(8, style.textLists.count - 1)
                if marker == DocumentStyledText.checked || marker == DocumentStyledText.unchecked {
                    lead = marker + "\t"
                    hanging = DocumentStyledText.listStep
                } else {
                    let written = text.attribute(.documentListNumber, at: rest.location, effectiveRange: nil) as? Int
                    let id = numberID(for: style.textLists[style.textLists.count - 1], level: level, number: written)
                    numbering = "<w:numPr><w:ilvl w:val=\"\(level)\"/><w:numId w:val=\"\(id)\"/></w:numPr>"
                    listed = true
                }
            }
        }
        var leftBorder = false
        var bottomBorder = false
        var shade: String?
        var blockIndent: CGFloat = 0
        let inCell = Self.cell(style) != nil
        for block in style.textBlocks where !(block is NSTextTableBlock) && !inCell {
            blockIndent += block.width(for: .margin, edge: .minX)
            if block.width(for: .border, edge: .minX) > 0 {
                leftBorder = true
                blockIndent += 12
            }
            if block.width(for: .border, edge: .maxY) > 0 {
                bottomBorder = true
            }
            if let fill = Self.hex(block.backgroundColor) {
                shade = fill
                blockIndent += 4
            }
        }
        var properties = ""
        if style.headerLevel > 0 { properties += "<w:pStyle w:val=\"Heading\(min(6, style.headerLevel))\"/><w:keepNext/>" }
        if shade != nil { properties += "<w:keepLines/>" }
        properties += numbering
        let rule = Self.hex(DocumentStyledText.rule) ?? "999999"
        var borders = ""
        if leftBorder { borders += "<w:left w:val=\"single\" w:sz=\"16\" w:space=\"8\" w:color=\"\(rule)\"/>" }
        if bottomBorder { borders += "<w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"\(rule)\"/>" }
        if !borders.isEmpty { properties += "<w:pBdr>\(borders)</w:pBdr>" }
        if let shade { properties += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(shade)\"/>" }
        properties += "<w:spacing w:before=\"\(Self.twips(style.paragraphSpacingBefore))\" w:after=\"\(Self.twips(style.paragraphSpacing))\"/>"
        if hanging > 0 {
            properties += "<w:ind w:left=\"\(Self.twips(style.headIndent + blockIndent))\" w:hanging=\"\(Self.twips(hanging))\"/>"
        } else if !listed, style.headIndent + blockIndent > 0 {
            properties += "<w:ind w:left=\"\(Self.twips(style.headIndent + blockIndent))\"/>"
        } else if listed, blockIndent > 0 {
            properties += "<w:ind w:left=\"\(Self.twips(CGFloat(style.textLists.count) * DocumentStyledText.listStep + blockIndent))\"/>"
        }
        switch style.alignment {
        case .center: properties += "<w:jc w:val=\"center\"/>"
        case .right: properties += "<w:jc w:val=\"right\"/>"
        default: break
        }
        var runs = ""
        if !lead.isEmpty { runs += run(lead, [.font: DocumentStyledText.font(DocumentStyledText.Inline())]) }
        if content.length > 0 {
            text.enumerateAttributes(in: content) { attributes, piece, _ in
                runs += run(string.substring(with: piece), attributes)
            }
        }
        return "<w:p><w:pPr>\(properties)</w:pPr>\(runs)</w:p>"
    }

    private mutating func run(_ value: String, _ attributes: [NSAttributedString.Key: Any]) -> String {
        var properties = ""
        if let font = attributes[.font] as? NSFont {
            let traits = font.fontDescriptor.symbolicTraits
            let family = traits.contains(.monoSpace) ? Self.monoFont : Self.bodyFont
            properties += "<w:rFonts w:ascii=\"\(family)\" w:hAnsi=\"\(family)\" w:cs=\"\(family)\"/>"
            if traits.contains(.bold) { properties += "<w:b/>" }
            if traits.contains(.italic) { properties += "<w:i/>" }
        }
        if (attributes[.strikethroughStyle] as? Int ?? 0) != 0 { properties += "<w:strike/>" }
        properties += "<w:color w:val=\"000000\"/>"
        if let font = attributes[.font] as? NSFont { properties += "<w:sz w:val=\"\(Int((font.pointSize * 2).rounded()))\"/>" }
        if (attributes[.underlineStyle] as? Int ?? 0) != 0 { properties += "<w:u w:val=\"single\"/>" }
        var pieces = ""
        var buffer = ""
        func flush() {
            guard !buffer.isEmpty else { return }
            pieces += "<w:t xml:space=\"preserve\">\(Self.escape(buffer))</w:t>"
            buffer = ""
        }
        for character in value.unicodeScalars {
            switch character {
            case "\t": flush(); pieces += "<w:tab/>"
            case "\u{2028}", "\n", "\r": flush(); pieces += "<w:br/>"
            case "\u{FFFC}": continue
            default: buffer.unicodeScalars.append(character)
            }
        }
        flush()
        guard !pieces.isEmpty else { return "" }
        let element = "<w:r><w:rPr>\(properties)</w:rPr>\(pieces)</w:r>"
        guard let url = attributes[.link] as? URL else { return element }
        let target = url.absoluteString
        let id: String
        if let known = links[target] {
            id = known
        } else {
            id = relation("http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink", target, external: true)
            links[target] = id
        }
        return "<w:hyperlink r:id=\"\(id)\">\(element)</w:hyperlink>"
    }
}
