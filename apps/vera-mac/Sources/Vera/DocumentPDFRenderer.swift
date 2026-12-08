import AppKit
import CoreGraphics

enum DocumentPDFRenderer {
    static let margin: CGFloat = 54

    struct Page: Equatable {
        let top: CGFloat
        let bottom: CGFloat
    }

    static func contentWidth(_ paper: CGSize) -> CGFloat { paper.width - margin * 2 }

    static func render(_ text: NSAttributedString, title: String, paper: CGSize) -> Data? {
        let width = contentWidth(paper)
        let height = paper.height - margin * 2
        guard width > 0, height > 0 else { return nil }
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = false
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let total = layout.usedRect(for: container).maxY
        let pages = paginate(layout: layout, storage: storage, container: container, total: total, height: height)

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
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let url = value as? URL else { return }
            found.append((layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), url))
        }
        return found
    }

    static func paginate(layout: NSLayoutManager, storage: NSTextStorage, container: NSTextContainer,
                         total: CGFloat, height: CGFloat) -> [Page] {
        var spans: [(CGFloat, CGFloat)] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { rect, _, _, _, _ in
            spans.append((rect.minY, rect.maxY))
        }
        spans.sort { $0.0 < $1.0 }
        var breaks: [CGFloat] = []
        var reach: CGFloat = 0
        var index = 0
        while index < spans.count {
            let top = spans[index].0
            if top > 0, reach <= top + 0.5 { breaks.append(top) }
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
            pages.append(Page(top: top, bottom: cut))
            top = cut
        }
        if pages.isEmpty { pages.append(Page(top: 0, bottom: height)) }
        return pages
    }
}
