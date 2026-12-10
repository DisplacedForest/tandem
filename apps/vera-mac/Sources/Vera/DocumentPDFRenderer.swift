import AppKit
import CoreGraphics

enum DocumentPDFRenderer {
    static let margin: CGFloat = 54

    struct Page: Equatable {
        let top: CGFloat
        let bottom: CGFloat
    }

    static func contentWidth(_ paper: CGSize) -> CGFloat { paper.width - margin * 2 }

    struct Laid {
        let storage: NSTextStorage
        let layout: NSLayoutManager
        let container: NSTextContainer
        let pages: [Page]
        let blockTops: [(top: CGFloat, line: CGFloat)]
    }

    static func drawable(_ text: NSAttributedString) -> NSAttributedString {
        let copy = NSMutableAttributedString(attributedString: text)
        let whole = NSRange(location: 0, length: copy.length)
        text.enumerateAttribute(.link, in: whole) { value, range, _ in
            guard let value else { return }
            copy.removeAttribute(.link, range: range)
            copy.addAttribute(.documentLink, value: value, range: range)
        }
        return copy
    }

    static func lay(_ text: NSAttributedString, paper: CGSize) -> Laid? {
        let width = contentWidth(paper)
        let height = paper.height - margin * 2
        guard width > 0, height > 0 else { return nil }
        let storage = NSTextStorage(attributedString: drawable(text))
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = false
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        var total = layout.usedRect(for: container).maxY
        let string = storage.string as NSString
        if string.length > 0 {
            let last = string.paragraphRange(for: NSRange(location: string.length - 1, length: 0))
            let glyphs = layout.glyphRange(forCharacterRange: last, actualCharacterRange: nil)
            if glyphs.length > 0, let style = storage.attribute(.paragraphStyle, at: last.location, effectiveRange: nil) as? NSParagraphStyle {
                for block in style.textBlocks {
                    let bounds = layout.boundsRect(for: block, glyphRange: glyphs)
                    total = max(total, bounds.maxY + block.width(for: .margin, edge: .maxY))
                }
            }
        }
        let tops = blockTops(storage: storage, layout: layout)
        let pages = paginate(layout: layout, storage: storage, container: container, total: total, height: height, tops: tops)
        return Laid(storage: storage, layout: layout, container: container, pages: pages, blockTops: tops)
    }

    static func blockTops(storage: NSTextStorage, layout: NSLayoutManager) -> [(top: CGFloat, line: CGFloat)] {
        var seen = Set<ObjectIdentifier>()
        var found: [(top: CGFloat, line: CGFloat)] = []
        let string = storage.string as NSString
        var location = 0
        while location < string.length {
            let range = string.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(range)
            guard let style = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
                  !style.textBlocks.isEmpty else { continue }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { continue }
            let line = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY
            var top = line
            for block in style.textBlocks where seen.insert(ObjectIdentifier(block)).inserted {
                let bounds = layout.boundsRect(for: block, glyphRange: glyphs)
                top = min(top, bounds.minY - block.width(for: .margin, edge: .minY))
            }
            if top < line { found.append((top, line)) }
        }
        return found
    }

    static func render(_ text: NSAttributedString, title: String, paper: CGSize) -> Data? {
        guard let laid = lay(text, paper: paper) else { return nil }
        let width = contentWidth(paper)
        let storage = laid.storage
        let layout = laid.layout
        let container = laid.container
        let pages = laid.pages

        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output as CFMutableData) else { return nil }
        var box = CGRect(origin: .zero, size: paper)
        let info: [CFString: Any] = [kCGPDFContextTitle: title]
        guard let context = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary) else { return nil }
        let links = linkRanges(storage, layout: layout)
        let previous = NSGraphicsContext.current
        defer { NSGraphicsContext.current = previous }
        for page in pages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(box)
            context.saveGState()
            context.translateBy(x: 0, y: paper.height)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            let pageHeight = page.bottom - page.top
            context.clip(to: CGRect(x: margin - 2, y: margin, width: width + 4, height: pageHeight))
            let origin = CGPoint(x: margin, y: margin - page.top)
            let glyphs = layout.glyphRange(forBoundingRect: CGRect(x: 0, y: page.top, width: width, height: pageHeight), in: container)
            layout.drawBackground(forGlyphRange: glyphs, at: origin)
            layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
            NSGraphicsContext.current = previous
            context.restoreGState()
            for (range, url) in links {
                let shared = NSIntersectionRange(range, glyphs)
                guard shared.length > 0 else { continue }
                layout.enumerateEnclosingRects(
                    forGlyphRange: shared, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container
                ) { rect, _ in
                    guard rect.maxY > page.top, rect.minY < page.bottom else { return }
                    let top = margin + rect.minY - page.top
                    let area = CGRect(x: margin + rect.minX, y: paper.height - top - rect.height, width: rect.width, height: rect.height)
                    context.setURL(url as CFURL, for: area)
                }
            }
            context.endPDFPage()
        }
        context.closePDF()
        return output as Data
    }

    static func linkRanges(_ storage: NSTextStorage, layout: NSLayoutManager) -> [(NSRange, URL)] {
        var found: [(NSRange, URL)] = []
        storage.enumerateAttribute(.documentLink, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let url = value as? URL else { return }
            found.append((layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), url))
        }
        return found
    }

    static func paginate(layout: NSLayoutManager, storage: NSTextStorage, container: NSTextContainer,
                         total: CGFloat, height: CGFloat, tops: [(top: CGFloat, line: CGFloat)]) -> [Page] {
        var spans: [(CGFloat, CGFloat)] = []
        var ends: [(end: CGFloat, heading: CGFloat?)] = []
        var headingTops: [Int: CGFloat] = [:]
        let string = storage.string as NSString
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { rect, _, _, glyphs, _ in
            spans.append((rect.minY, rect.maxY))
            let character = layout.characterIndexForGlyph(at: glyphs.location)
            var heading: CGFloat?
            if character < storage.length,
               let style = storage.attribute(.paragraphStyle, at: character, effectiveRange: nil) as? NSParagraphStyle, style.headerLevel > 0 {
                let start = string.paragraphRange(for: NSRange(location: character, length: 0)).location
                if let known = headingTops[start] {
                    heading = known
                } else {
                    let first = layout.glyphIndexForCharacter(at: start)
                    let found = layout.lineFragmentRect(forGlyphAt: first, effectiveRange: nil).minY
                    headingTops[start] = found
                    heading = found
                }
            }
            ends.append((rect.maxY, heading))
        }
        ends.sort { $0.end < $1.end }
        spans.sort { $0.0 < $1.0 }
        var breaks: [CGFloat] = []
        var reach: CGFloat = 0
        var index = 0
        var lifted: [Int: CGFloat] = [:]
        for item in tops {
            let key = Int((item.line * 4).rounded())
            lifted[key] = min(lifted[key] ?? item.top, item.top)
        }
        while index < spans.count {
            let top = spans[index].0
            if top > 0, reach <= top + 0.5 {
                let raised = max(reach, lifted[Int((top * 4).rounded())] ?? top)
                if raised > 0, raised > (breaks.last ?? 0) { breaks.append(raised) }
            }
            while index < spans.count, spans[index].0 == top {
                reach = max(reach, spans[index].1)
                index += 1
            }
        }
        var keeps: [(CGFloat, CGFloat)] = []
        storage.enumerateAttribute(.documentKeepTogether, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value != nil else { return }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            keeps.append((rect.minY, rect.maxY))
        }
        func lastBreak(after top: CGFloat, atMost limit: CGFloat) -> CGFloat? {
            var low = 0
            var high = breaks.count
            while low < high {
                let mid = (low + high) / 2
                if breaks[mid] <= limit { low = mid + 1 } else { high = mid }
            }
            guard low > 0, breaks[low - 1] > top else { return nil }
            return breaks[low - 1]
        }
        func lastLine(atMost limit: CGFloat) -> (end: CGFloat, heading: CGFloat?)? {
            var low = 0
            var high = ends.count
            while low < high {
                let mid = (low + high) / 2
                if ends[mid].end <= limit + 0.5 { low = mid + 1 } else { high = mid }
            }
            return low > 0 ? ends[low - 1] : nil
        }
        var pages: [Page] = []
        var top: CGFloat = 0
        while top < total - 0.5 {
            let limit = top + height
            guard limit < total else {
                pages.append(Page(top: top, bottom: total))
                break
            }
            var cut = lastBreak(after: top, atMost: limit) ?? limit
            for keep in keeps where keep.0 > top && keep.0 < cut && keep.1 > cut && keep.1 - keep.0 <= height {
                if let earlier = lastBreak(after: top, atMost: keep.0 + 0.5) { cut = min(cut, earlier) }
            }
            while let line = lastLine(atMost: cut), let heading = line.heading, heading > top + 0.5,
                  let earlier = lastBreak(after: top, atMost: heading + 0.5), earlier < cut {
                cut = earlier
            }
            pages.append(Page(top: top, bottom: cut))
            top = cut
        }
        if pages.isEmpty { pages.append(Page(top: 0, bottom: height)) }
        return pages
    }
}
