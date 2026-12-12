import SwiftUI
import AppKit
import MarkdownUI

/// The article itself (hero + title + cited paragraphs + inline photos + sources), reusable as the
/// detail body AND as a rich first message when a Pulse is continued in chat. `includeHero` is off
/// in the detail view (which draws its own full-bleed hero above).
struct PulseArticleView: View {
    let card: PulseCard
    var apiBase: String? = nil
    var includeHero: Bool = true
    var heroHeight: CGFloat = 200
    var titleSize: CGFloat = 24

    private var blocks: [PulseBlock] {
        pulseBlocks(PulseMarkers.stripSourcesSection(card.body), images: card.inlineImages)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if includeHero, let img = card.imageURL, !img.isEmpty {
                AuthedAsyncImage(url: img, apiBase: apiBase)
                    .frame(height: heroHeight).frame(maxWidth: .infinity).clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            Text(card.title).font(.system(size: titleSize, weight: .bold)).foregroundStyle(Theme.textPrimary)
            ForEach(blocks) { block in
                switch block {
                case .paragraph(_, let text, let refs):
                    PulseParagraph(text: text, refs: refs, sources: card.sourceList)
                case .image(let im):
                    PulseInlineImageView(image: im, apiBase: apiBase)
                case .chart(_, let spec):
                    ChartBlockView(spec: spec)
                case .stats(_, let cards):
                    StatCardsView(cards: cards)
                }
            }
            if !card.sourceList.isEmpty { SourcesRow(sources: card.sourceList) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Body block model

/// A rendered unit of a Pulse body: a paragraph (with trailing citation refs), an inline image, or a
/// native presentation block (chart / stat cards) Vera emitted in the briefing.
enum PulseBlock: Identifiable {
    case paragraph(id: Int, text: String, refs: [Int])
    case image(PulseInlineImage)
    case chart(id: Int, spec: ChartSpec)
    case stats(id: Int, cards: [StatCard])
    var id: String {
        switch self {
        case .paragraph(let i, _, _): return "p\(i)"
        case .image(let im): return "img\(im.n)"
        case .chart(let i, _): return "c\(i)"
        case .stats(let i, _): return "s\(i)"
        }
    }
}

/// Split a marker-stripped body into ordered blocks: native chart/stat-card blocks (vera:chart /
/// vera:stats fences) first, then within each prose run, `[[img:n]]` image slots and paragraphs
/// (each paragraph's `[n,m]` citation refs pulled out of the prose).
func pulseBlocks(_ body: String, images: [PulseInlineImage]) -> [PulseBlock] {
    let imgByN = Dictionary(images.map { ($0.n, $0) }, uniquingKeysWith: { a, _ in a })
    var blocks: [PulseBlock] = []
    var seq = 0
    func emitProse(_ s: String) {
        let ns = s as NSString
        func addParas(_ str: String) {
            for para in str.components(separatedBy: "\n\n") {
                let t = para.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty { continue }
                let (clean, refs) = extractRefs(t)
                if clean.isEmpty && refs.isEmpty { continue }
                blocks.append(.paragraph(id: seq, text: clean, refs: refs)); seq += 1
            }
        }
        guard let re = try? NSRegularExpression(pattern: "\\[\\[img:(\\d+)\\]\\]") else { addParas(s); return }
        var cursor = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > cursor {
                addParas(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            }
            if let n = Int(ns.substring(with: m.range(at: 1))), let im = imgByN[n] { blocks.append(.image(im)) }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length { addParas(ns.substring(from: cursor)) }
    }
    for seg in VeraBlocks.segments(body) {
        switch seg {
        case .prose(_, let text): emitProse(text)
        case .chart(_, let spec): blocks.append(.chart(id: seq, spec: spec)); seq += 1
        case .stats(_, let cards): blocks.append(.stats(id: seq, cards: cards)); seq += 1
        }
    }
    return blocks
}

// MARK: - Block views

/// One body paragraph + its citation chips.
struct PulseParagraph: View {
    let text: String
    let refs: [Int]
    let sources: [PulseSource]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Markdown(MarkdownRepair.apply(SourceFormatter.apply(text)))
                .markdownTextStyle { ForegroundColor(Theme.textPrimary); FontSize(15) }
                .markdownTextStyle(\.code) { FontFamilyVariant(.monospaced); BackgroundColor(Theme.surface) }
                .textSelection(.enabled)
            let chips = refs.compactMap { n in sources.first { $0.n == n } }
            if !chips.isEmpty {
                HStack(spacing: 6) { ForEach(chips) { CitationChip(source: $0) } }
            }
        }
    }
}

/// Open a URL string in the default browser.
func openExternal(_ s: String) {
    guard let u = URL(string: s) else { return }
    NSWorkspace.shared.open(u)
}

extension View {
    /// Show the pointing-hand cursor while hovering (affordance for tappable rows/chips).
    func pointerCursor() -> some View {
        onHover { inside in
            if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
    }
}

/// A real photo woven into the article body, with caption.
struct PulseInlineImageView: View {
    let image: PulseInlineImage
    var apiBase: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Natural aspect ratio, width-driven, capped height — shows the whole photo (no face/edge crop).
            AuthedAsyncImage(url: image.url, apiBase: apiBase, natural: true, placeholderHeight: 200)
                .frame(maxWidth: .infinity)
                .frame(maxHeight: 360)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
            if !image.caption.isEmpty {
                Text(image.caption).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
        }
    }
}
