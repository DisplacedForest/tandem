import AppKit
import cmark_gfm
import cmark_gfm_extensions

extension NSAttributedString.Key {
    static let documentKeepTogether = NSAttributedString.Key("documentKeepTogether")
    static let documentListNumber = NSAttributedString.Key("documentListNumber")
    static let documentLink = NSAttributedString.Key("documentLink")
}

struct DocumentStyledText {
    typealias Node = UnsafeMutablePointer<cmark_node>

    static let bodySize: CGFloat = 11
    static let codeSize: CGFloat = 9.5
    static let headingSizes: [CGFloat] = [22, 18, 15, 13, 12, 11]
    static let listStep: CGFloat = 24
    static let ink = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    static let rule = NSColor(srgbRed: 0.6, green: 0.6, blue: 0.6, alpha: 1)
    static let codeShade = NSColor(srgbRed: 0.95, green: 0.95, blue: 0.95, alpha: 1)
    static let numbered = NSTextList.MarkerFormat(rawValue: "{decimal}.")
    static let numberedParen = NSTextList.MarkerFormat(rawValue: "{decimal})")

    static func isNumbered(_ format: NSTextList.MarkerFormat) -> Bool {
        format == numbered || format == numberedParen
    }
    static let checked = "\u{2611}"
    static let unchecked = "\u{2610}"
    static let extensions = ["autolink", "strikethrough", "tagfilter", "tasklist", "table"]

    struct Inline {
        var size: CGFloat = DocumentStyledText.bodySize
        var bold = false
        var italic = false
        var mono = false
        var strike = false
        var link: URL?
    }

    private struct ListLevel {
        let list: NSTextList
        let tight: Bool
        var next: Int
    }

    private let lines: [[UInt8]]
    private var out = NSMutableAttributedString()
    private var lists: [ListLevel] = []
    private var quotes: [NSTextBlock] = []
    private var pendingMarker: String?
    private var pendingNumber: Int?
    private var keepID = 0

    init(source: String) {
        var found: [[UInt8]] = []
        var current: [UInt8] = []
        var previous: UInt8 = 0
        for byte in source.utf8 {
            if byte == 10 {
                if previous != 13 { found.append(current) }
                current = []
            } else if byte == 13 {
                found.append(current)
                current = []
            } else {
                current.append(byte)
            }
            previous = byte
        }
        found.append(current)
        lines = found
    }

    static func make(_ markdown: String) -> NSAttributedString {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT | CMARK_OPT_SOURCEPOS) else { return NSAttributedString(string: markdown) }
        defer { cmark_parser_free(parser) }
        for name in extensions {
            if let syntax = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, syntax) }
        }
        cmark_parser_feed(parser, markdown, markdown.utf8.count)
        guard let root = cmark_parser_finish(parser) else { return NSAttributedString(string: markdown) }
        defer { cmark_node_free(root) }
        var builder = DocumentStyledText(source: markdown)
        builder.blocks(of: root)
        if builder.out.length > 0, builder.out.string.hasSuffix("\n") {
            let style = builder.out.attribute(.paragraphStyle, at: builder.out.length - 1, effectiveRange: nil) as? NSParagraphStyle
            let structural = style.map { !$0.textLists.isEmpty || $0.textBlocks.contains { $0 is NSTextTableBlock } } ?? false
            if !structural { builder.out.deleteCharacters(in: NSRange(location: builder.out.length - 1, length: 1)) }
        }
        return builder.out
    }

    static func type(_ node: Node?) -> String {
        guard let node, let raw = cmark_node_get_type_string(node) else { return "" }
        return String(cString: raw)
    }

    static func literal(_ node: Node?) -> String {
        guard let node, let raw = cmark_node_get_literal(node) else { return "" }
        return String(cString: raw)
    }

    static func children(_ node: Node?) -> [Node] {
        var found: [Node] = []
        var child = cmark_node_first_child(node)
        while let current = child {
            found.append(current)
            child = cmark_node_next(current)
        }
        return found
    }

    static func font(_ inline: Inline) -> NSFont {
        let weight: NSFont.Weight = inline.bold ? .bold : .regular
        let base = inline.mono
            ? NSFont.monospacedSystemFont(ofSize: inline.size, weight: weight)
            : NSFont.systemFont(ofSize: inline.size, weight: weight)
        guard inline.italic else { return base }
        let descriptor = base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(.italic))
        return NSFont(descriptor: descriptor, size: inline.size) ?? base
    }

    static func attributes(_ inline: Inline) -> [NSAttributedString.Key: Any] {
        var found: [NSAttributedString.Key: Any] = [.font: font(inline), .foregroundColor: ink]
        if inline.strike { found[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let link = inline.link {
            found[.link] = link
            found[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        return found
    }

    private mutating func blocks(of node: Node?) {
        for child in Self.children(node) { block(child) }
    }

    private mutating func block(_ node: Node) {
        switch Self.type(node) {
        case "paragraph":
            paragraph(inlines(node, Inline()), spacing: lists.last?.tight == true ? 2 : 6)
        case "heading":
            let level = max(1, min(6, Int(cmark_node_get_heading_level(node))))
            var style = Inline()
            style.size = Self.headingSizes[level - 1]
            style.bold = true
            paragraph(inlines(node, style), spacing: 6, before: level <= 2 ? 14 : 10, heading: level)
        case "block_quote":
            let quote = NSTextBlock()
            quote.setContentWidth(100, type: .percentageValueType)
            quote.setWidth(2, type: .absoluteValueType, for: .border, edge: .minX)
            quote.setBorderColor(Self.rule, for: .minX)
            quote.setWidth(10, type: .absoluteValueType, for: .padding, edge: .minX)
            quote.setWidth(listIndent, type: .absoluteValueType, for: .margin, edge: .minX)
            quote.setWidth(4, type: .absoluteValueType, for: .margin, edge: .maxY)
            quotes.append(quote)
            let saved = lists
            lists = []
            blocks(of: node)
            lists = saved
            quotes.removeLast()
        case "list":
            let ordered = cmark_node_get_list_type(node) == CMARK_ORDERED_LIST
            let paren = cmark_node_get_list_delim(node) == CMARK_PAREN_DELIM
            let format: NSTextList.MarkerFormat = ordered ? (paren ? Self.numberedParen : Self.numbered) : (lists.count % 2 == 0 ? .disc : .circle)
            let list = NSTextList(markerFormat: format, options: 0)
            let start = ordered ? Int(cmark_node_get_list_start(node)) : 1
            list.startingItemNumber = start
            lists.append(ListLevel(list: list, tight: cmark_node_get_list_tight(node) != 0, next: start))
            blocks(of: node)
            lists.removeLast()
            if lists.isEmpty, quotes.isEmpty { spaceAfterLastParagraph(6) }
        case "item", "tasklist":
            guard var level = lists.popLast() else { blocks(of: node); return }
            let ordered = Self.isNumbered(level.list.markerFormat)
            let written = writtenNumber(node) ?? level.next
            let number = ordered && written > level.next ? written : level.next
            var marker = level.list.marker(forItemNumber: number)
            if Self.type(node) == "tasklist" {
                marker = cmark_gfm_extensions_get_tasklist_item_checked(node) ? Self.checked : Self.unchecked
            }
            level.next = number + 1
            lists.append(level)
            pendingMarker = marker
            pendingNumber = ordered ? number : nil
            let first = Self.children(node).first.map(Self.type)
            if first != "paragraph", first != "heading" { paragraph(NSAttributedString(), spacing: 2) }
            blocks(of: node)
            pendingMarker = nil
            pendingNumber = nil
        case "code_block":
            codeBlock(Self.literal(node))
        case "html_block":
            var style = Inline()
            style.mono = true
            style.size = Self.codeSize
            let text = Self.literal(node).trimmingCharacters(in: .newlines)
            paragraph(NSAttributedString(string: text, attributes: Self.attributes(style)), spacing: 6)
        case "thematic_break":
            horizontalRule()
        case "table":
            table(node)
        default:
            blocks(of: node)
        }
    }

    private var listIndent: CGFloat { CGFloat(lists.count) * Self.listStep }

    private mutating func paragraph(_ content: NSAttributedString, spacing: CGFloat, before: CGFloat = 0, heading: Int = 0,
                                    blocks extra: [NSTextBlock] = [], alignment: NSTextAlignment = .natural, quoted: Bool = true) {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = spacing
        style.paragraphSpacingBefore = before
        style.alignment = alignment
        style.headerLevel = heading
        style.textBlocks = (quoted ? quotes : []) + extra
        let line = NSMutableAttributedString()
        if let marker = pendingMarker, !lists.isEmpty {
            let base = CGFloat(lists.count - 1) * Self.listStep
            style.firstLineHeadIndent = base
            style.headIndent = base + Self.listStep
            style.tabStops = [NSTextTab(textAlignment: .natural, location: base + 4), NSTextTab(textAlignment: .natural, location: base + Self.listStep)]
            style.textLists = lists.map(\.list)
            var markerAttributes = Self.attributes(Inline())
            if let number = pendingNumber { markerAttributes[.documentListNumber] = number }
            line.append(NSAttributedString(string: "\t\(marker)\t", attributes: markerAttributes))
            pendingMarker = nil
            pendingNumber = nil
        } else if !lists.isEmpty, extra.isEmpty {
            style.firstLineHeadIndent = listIndent
            style.headIndent = listIndent
        }
        line.append(content)
        line.append(NSAttributedString(string: "\n", attributes: Self.attributes(Inline())))
        line.addAttribute(.paragraphStyle, value: style.copy(), range: NSRange(location: 0, length: line.length))
        out.append(line)
    }

    private mutating func spaceAfterLastParagraph(_ spacing: CGFloat) {
        guard out.length > 0 else { return }
        let last = out.length - 1
        guard let current = out.attribute(.paragraphStyle, at: last, effectiveRange: nil) as? NSParagraphStyle else { return }
        let range = (out.string as NSString).paragraphRange(for: NSRange(location: last, length: 0))
        let style = current.mutableCopy() as! NSMutableParagraphStyle
        style.paragraphSpacing = max(style.paragraphSpacing, spacing)
        out.addAttribute(.paragraphStyle, value: style.copy(), range: range)
    }

    private mutating func codeBlock(_ code: String) {
        var trimmed = code
        while trimmed.hasSuffix("\n") { trimmed.removeLast() }
        var style = Inline()
        style.mono = true
        style.size = Self.codeSize
        let block = NSTextBlock()
        block.setContentWidth(100, type: .percentageValueType)
        block.backgroundColor = Self.codeShade
        block.setWidth(6, type: .absoluteValueType, for: .padding)
        block.setWidth(listIndent, type: .absoluteValueType, for: .margin, edge: .minX)
        block.setWidth(6, type: .absoluteValueType, for: .margin, edge: .maxY)
        keepID += 1
        let text = NSMutableAttributedString(
            string: trimmed.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\u{2028}"),
            attributes: Self.attributes(style))
        let start = out.length
        paragraph(text, spacing: 0, blocks: [block])
        out.addAttribute(.documentKeepTogether, value: keepID, range: NSRange(location: start, length: out.length - start))
    }

    private mutating func horizontalRule() {
        let block = NSTextBlock()
        block.setContentWidth(100, type: .percentageValueType)
        block.setWidth(0.75, type: .absoluteValueType, for: .border, edge: .maxY)
        block.setBorderColor(Self.rule, for: .maxY)
        block.setWidth(6, type: .absoluteValueType, for: .margin, edge: .maxY)
        block.setWidth(listIndent, type: .absoluteValueType, for: .margin, edge: .minX)
        var style = Inline()
        style.size = 4
        paragraph(NSAttributedString(string: "\u{00A0}", attributes: Self.attributes(style)), spacing: 6, blocks: [block])
    }

    private mutating func table(_ node: Node) {
        let columns = max(1, Int(cmark_gfm_extensions_get_table_columns(node)))
        var alignments: [NSTextAlignment] = []
        if let raw = cmark_gfm_extensions_get_table_alignments(node) {
            for index in 0..<columns {
                switch UInt8(raw[index]) {
                case UInt8(ascii: "c"): alignments.append(.center)
                case UInt8(ascii: "r"): alignments.append(.right)
                default: alignments.append(.natural)
                }
            }
        }
        let table = NSTextTable()
        table.numberOfColumns = columns
        table.layoutAlgorithm = .automaticLayoutAlgorithm
        table.collapsesBorders = true
        table.setContentWidth(100, type: .percentageValueType)
        let quoteIndent = quotes.reduce(CGFloat(0)) { total, quote in
            total + quote.width(for: .margin, edge: .minX) + quote.width(for: .border, edge: .minX) + quote.width(for: .padding, edge: .minX)
        }
        table.setWidth(listIndent + quoteIndent, type: .absoluteValueType, for: .margin, edge: .minX)
        table.setWidth(8, type: .absoluteValueType, for: .margin, edge: .maxY)
        for (rowIndex, row) in Self.children(node).enumerated() {
            let header = Self.type(row) == "table_header"
            let cells = Self.children(row)
            for column in 0..<columns {
                let cell = NSTextTableBlock(table: table, startingRow: rowIndex, rowSpan: 1, startingColumn: column, columnSpan: 1)
                cell.setWidth(0.5, type: .absoluteValueType, for: .border)
                cell.setBorderColor(Self.rule)
                cell.setWidth(4, type: .absoluteValueType, for: .padding)
                if header { cell.backgroundColor = Self.codeShade }
                var style = Inline()
                style.bold = header
                let content = column < cells.count ? inlines(cells[column], style) : NSAttributedString()
                paragraph(content, spacing: 0, blocks: [cell], alignment: column < alignments.count ? alignments[column] : .natural,
                          quoted: false)
            }
        }
    }

    private func inlines(_ node: Node, _ style: Inline) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for child in Self.children(node) { inline(child, style, into: result) }
        while result.string.hasSuffix("\u{2028}") { result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1)) }
        return result
    }

    private func plain(_ node: Node) -> String {
        var text = ""
        for child in Self.children(node) {
            switch Self.type(child) {
            case "text", "code", "html_inline": text += Self.literal(child)
            case "softbreak", "linebreak": text += " "
            default: text += plain(child)
            }
        }
        return text
    }

    private func inline(_ node: Node, _ style: Inline, into result: NSMutableAttributedString) {
        switch Self.type(node) {
        case "text":
            var text = Self.literal(node)
            if result.string.hasSuffix("\u{2028}") { text = String(text.drop { $0 == " " || $0 == "\t" }) }
            result.append(NSAttributedString(string: text, attributes: Self.attributes(style)))
        case "html_inline":
            let html = Self.literal(node)
            if Self.isLineBreakTag(html) {
                result.append(NSAttributedString(string: "\u{2028}", attributes: Self.attributes(style)))
            } else {
                result.append(NSAttributedString(string: html, attributes: Self.attributes(style)))
            }
        case "softbreak":
            result.append(NSAttributedString(string: " ", attributes: Self.attributes(style)))
        case "linebreak":
            result.append(NSAttributedString(string: "\u{2028}", attributes: Self.attributes(style)))
        case "code":
            var code = style
            code.mono = true
            code.size = style.size * 0.92
            result.append(NSAttributedString(string: Self.literal(node), attributes: Self.attributes(code)))
        case "emph":
            var next = style
            next.italic = true
            for child in Self.children(node) { inline(child, next, into: result) }
        case "strong":
            var next = style
            next.bold = true
            for child in Self.children(node) { inline(child, next, into: result) }
        case "strikethrough":
            var next = style
            next.strike = true
            for child in Self.children(node) { inline(child, next, into: result) }
        case "link":
            var next = style
            next.link = Self.linkURL(node)
            for child in Self.children(node) { inline(child, next, into: result) }
        case "image":
            result.append(NSAttributedString(string: plain(node), attributes: Self.attributes(style)))
        default:
            for child in Self.children(node) { inline(child, style, into: result) }
        }
    }

    static func isLineBreakTag(_ html: String) -> Bool {
        html.range(of: #"^<\s*br\s*/?\s*>$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func linkURL(_ node: Node) -> URL? {
        guard let raw = cmark_node_get_url(node) else { return nil }
        return NativeResearchReportSafety.destination(String(cString: raw))
    }

    private func writtenNumber(_ node: Node) -> Int? {
        let row = Int(cmark_node_get_start_line(node)) - 1
        let column = Int(cmark_node_get_start_column(node)) - 1
        guard row >= 0, row < lines.count, column >= 0, column < lines[row].count else { return nil }
        var value = 0
        var digits = 0
        for byte in lines[row][column...] {
            guard byte >= 48, byte <= 57, digits < 9 else { break }
            value = value * 10 + Int(byte - 48)
            digits += 1
        }
        return digits > 0 ? value : nil
    }
}
