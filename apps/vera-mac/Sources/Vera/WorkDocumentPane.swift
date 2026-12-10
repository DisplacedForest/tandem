import SwiftUI
import AppKit

struct OpenWorkDocument: Equatable, Sendable {
    var referenceID: UUID?
    var artifact: NativeResearchArtifact?
    let conversationID: String
    var pane: UUID? = nil

    func belongs(to window: UUID?) -> Bool { pane == nil || window == nil || pane == window }
}

struct WorkDocumentCache {
    let open: OpenWorkDocument
    let reference: NativeTaskReference?
    let saved: ArtifactRecord?
    let document: WorkDocument?
}

struct WorkDocument: Equatable, Identifiable {
    let id: String
    let title: String
    let text: String
    let sources: [PulseSource]
    let finished: Bool
    let status: String

    static let closeTitle = "Close document"
    static let backTitle = "Back to chat"
    static let openTitle = "Open document"

    static func body(_ index: Int, in checkpoint: NativeTaskCheckpoint) -> String? {
        let revised = index < checkpoint.revisions.count ? checkpoint.revisions[index] : ""
        let drafted = index < checkpoint.drafts.count ? checkpoint.drafts[index] : ""
        let body = revised.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? drafted : revised
        return body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : body
    }

    static func writtenSections(_ checkpoint: NativeTaskCheckpoint) -> Int {
        checkpoint.outline.indices.filter { body($0, in: checkpoint) != nil }.count
    }

    static func written(title: String, checkpoint: NativeTaskCheckpoint) -> String {
        let sections = checkpoint.outline.enumerated().compactMap { index, section -> String? in
            guard let body = body(index, in: checkpoint) else { return nil }
            if checkpoint.outline.count == 1, section.heading == title { return body }
            return "## \(section.heading)\n\n\(body)"
        }
        guard !sections.isEmpty else { return "" }
        return "# \(title)\n\n" + sections.joined(separator: "\n\n") + "\n"
    }

    static func started(known: Set<UUID>, references: [NativeTaskReference], conversationID: String) -> NativeTaskReference? {
        references.last { reference in
            !known.contains(reference.id) && reference.createRequest.workerType == "document"
                && reference.origin.conversationID == conversationID && reference.request.scheduleID == nil
                && !(reference.snapshot?.state.isTerminal ?? false) && !reference.cancelRequested
                && reference.deliveryState != .rejected && reference.replacedBy == nil
        }
    }

    static func reference(_ open: OpenWorkDocument, in references: [NativeTaskReference]) -> NativeTaskReference? {
        references.first { reference in
            if let id = open.referenceID { return reference.id == id }
            return reference.remoteTaskID != nil && reference.remoteTaskID == open.artifact?.id
        }
    }

    struct Saved: Equatable {
        let title: String
        let text: String
        let sources: [PulseSource]
        let own: Bool
    }

    static func make(_ open: OpenWorkDocument, references: [NativeTaskReference], saved: Saved? = nil) -> WorkDocument? {
        make(open, reference: reference(open, in: references), saved: saved)
    }

    static func make(_ open: OpenWorkDocument, reference: NativeTaskReference?, saved: Saved? = nil) -> WorkDocument? {
        let shown = reference.flatMap { try? NativeTaskProjection.display(reference: $0, snapshot: $0.snapshot) }
        if let artifact = shown?.artifact ?? open.artifact {
            return WorkDocument(id: artifact.id, title: saved?.title ?? artifact.title, text: saved?.text ?? artifact.report,
                                sources: saved?.sources ?? artifact.sources, finished: true, status: "")
        }
        guard let reference, let shown else { return nil }
        let text = saved?.text ?? reference.snapshot.map { written(title: shown.card.title, checkpoint: $0.checkpoint) } ?? ""
        let ended = [.stopped, .failed].contains(shown.card.status)
        let revised = saved.map { !$0.own } ?? false
        return WorkDocument(id: reference.remoteTaskID ?? reference.id.uuidString, title: saved?.title ?? shown.card.title, text: text,
                            sources: saved?.sources ?? [], finished: false,
                            status: !revised && (text.isEmpty || ended) ? shown.card.milestone : "")
    }
}

enum WorkDocumentMetrics {
    static let width: CGFloat = 560
    static let minimumWidth: CGFloat = 380
    static let minimumConversation: CGFloat = 400
    static let textWidth: CGFloat = 680

    static func paneWidth(available: CGFloat) -> CGFloat? {
        let room = available - minimumConversation - 1
        return room < minimumWidth ? nil : min(width, room)
    }
}

extension ChatStore {
    var shownWorkDocument: WorkDocument? { shownWorkDocument(in: nil) }

    func shownWorkDocument(in window: UUID?) -> WorkDocument? {
        guard let open = openWorkDocument, open.conversationID == selectedID, open.belongs(to: window) else { return nil }
        let reference = WorkDocument.reference(open, in: nativeTaskReferences)
        let key = (reference?.remoteTaskID ?? open.artifact?.id).map(Self.taskArtifactSourceKey)
        let record = key.flatMap { taskPieceIDs[$0] }.flatMap { id in artifactRecords.first { $0.id == id } }
        if let cached = workDocumentCache, cached.open == open, cached.reference == reference, cached.saved == record { return cached.document }
        let document = WorkDocument.make(open, reference: reference, saved: record.flatMap { savedWorkDocument($0, key: key) })
        workDocumentCache = WorkDocumentCache(open: open, reference: reference, saved: record, document: document)
        return document
    }

    func savedWorkDocument(_ record: ArtifactRecord, key: String?) -> WorkDocument.Saved? {
        guard let current = artifactVersions(record.id).last, let text = artifactText(current) else { return nil }
        return WorkDocument.Saved(title: record.title, text: text, sources: current.details.sources, own: current.sourceKey == key)
    }

    func openWorkDocument(card value: String, in window: UUID? = nil) {
        guard let id = UUID(uuidString: value), let conversationID = selectedID else { return }
        if showCanvas { closeCanvas() }
        openWorkDocument = OpenWorkDocument(referenceID: id, artifact: nil, conversationID: conversationID, pane: open(window))
    }

    var windowInUse: UUID? { activeWindow.flatMap { closedWindows.contains($0) ? nil : $0 } }

    private func open(_ window: UUID?) -> UUID? {
        guard let window, closedWindows.contains(window) else { return window }
        return windowInUse
    }

    func openWorkDocument(_ artifact: NativeResearchArtifact, in window: UUID? = nil) {
        guard let conversationID = selectedID else { return }
        if showCanvas { closeCanvas() }
        let reference = nativeTaskReferences.first { $0.remoteTaskID == artifact.id }
        openWorkDocument = OpenWorkDocument(referenceID: reference?.id, artifact: artifact, conversationID: conversationID, pane: open(window))
    }

    func hasWrittenDocument(card value: String) -> Bool {
        guard let id = UUID(uuidString: value), let reference = nativeTaskReferences.first(where: { $0.id == id }),
              let checkpoint = reference.snapshot?.checkpoint else { return false }
        return checkpoint.outline.indices.contains { WorkDocument.body($0, in: checkpoint) != nil }
    }

    func closeWorkDocument() { openWorkDocument = nil }

    func releaseWorkDocument(from window: UUID) {
        closedWindows.insert(window)
        if activeWindow == window { activeWindow = nil }
        if openWorkDocument?.pane == window { openWorkDocument = nil }
    }

    func openStartedDocument(known: Set<UUID>) {
        guard section == .chat || section == .vera, let conversationID = selectedID,
              let window = windowInUse,
              openWorkDocument?.conversationID != conversationID,
              let started = WorkDocument.started(known: known, references: nativeTaskReferences, conversationID: conversationID) else { return }
        if showCanvas { closeCanvas() }
        openWorkDocument = OpenWorkDocument(referenceID: started.id, artifact: nil, conversationID: conversationID, pane: window)
    }
}

struct WorkDocumentPane: View {
    let document: WorkDocument
    var fills = false
    var opened: OpenWorkDocument? = nil
    var downloadsShown = false
    let onClose: () -> Void
    var downloads = DocumentDownloadFlow(choose: DocumentDownloadFlow.chooseDestination)
    @Environment(\.renderSafe) private var renderSafe
    @Environment(\.documentDownloadsShown) private var shotDownloads
    var notices: DocumentDownloadNotices? = nil
    @StateObject private var ownNotices = DocumentDownloadNotices()
    private var activeNotices: DocumentDownloadNotices { notices ?? ownNotices }
    @State private var showingDownloads = false

    static let downloadTitle = "Download"

    static func drawsDownloads(asked: Bool, renderSafe: Bool, text: String) -> Bool {
        asked && renderSafe && !text.isEmpty
    }

    var downloadKey: String {
        guard let opened else { return document.id }
        return [opened.conversationID, opened.referenceID?.uuidString ?? "", opened.artifact?.id ?? "", opened.pane?.uuidString ?? ""]
            .joined(separator: "|")
    }

    var download: DocumentDownloadContent {
        DocumentDownloadContent(title: document.title, text: document.text, sources: document.sources)
    }

    private var resolved: ResolvedCitations {
        CitationResolver.resolve(text: document.text,
                                 sources: document.sources.isEmpty ? [] : NativeResearchReportSafety.sources(document.sources),
                                 allowRecovery: false)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.hairline).frame(height: 1)
            DocumentDownloadStrip(notices: activeNotices, renderSafe: renderSafe, chooseAnother: { chooseAnother() })
            scrolled {
                VStack(alignment: .leading, spacing: 18) {
                    if !document.status.isEmpty {
                        Text(document.status).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !document.text.isEmpty {
                        let resolved = self.resolved
                        CitedText(resolved: resolved, style: .document)
                        if !resolved.sources.isEmpty {
                            SourcesRow(sources: resolved.sources, numbered: false)
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: WorkDocumentMetrics.textWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: fills ? .center : .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
        .safeReportContent()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(document.title)
        .overlay(alignment: .topTrailing) {
            if Self.drawsDownloads(asked: downloadsShown || shotDownloads, renderSafe: renderSafe, text: document.text) {
                DocumentDownloadList { _ in }
                    .compositingGroup()
                    .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
                    .padding(.top, 60)
                    .padding(.trailing, 10)
            }
        }
        .onAppear { activeNotices.show(document: downloadKey) }
        .onChange(of: downloadKey) { activeNotices.show(document: downloadKey) }
    }

    private var downloadMenu: some View {
        Button { showingDownloads.toggle() } label: {
            DownloadGlyph()
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(Self.downloadTitle)
        .accessibilityLabel(Self.downloadTitle)
        .popover(isPresented: $showingDownloads, arrowEdge: .bottom) {
            DocumentDownloadList { format in
                showingDownloads = false
                begin(format)
            }
            .presentationBackground(.clear)
        }
    }

    private func begin(_ format: DocumentDownloadFormat) {
        let content = download
        let downloads = downloads
        let announce = !renderSafe
        let notices = activeNotices
        notices.show(document: downloadKey)
        Task { await notices.begin(format, content, flow: downloads, announce: announce) }
    }

    private func chooseAnother() {
        let content = download
        let downloads = downloads
        let announce = !renderSafe
        let notices = activeNotices
        Task { await notices.chooseAnother(content, flow: downloads, announce: announce) }
    }

    @ViewBuilder
    private func scrolled<Body: View>(@ViewBuilder _ content: () -> Body) -> some View {
        if renderSafe {
            Color.clear.overlay(alignment: .topLeading) { content().fixedSize(horizontal: false, vertical: true) }.clipped()
        } else {
            ScrollView(.vertical, showsIndicators: false) { content() }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if fills {
                Button(action: onClose) {
                    Label { Text(WorkDocument.backTitle) } icon: { InterfaceIconView(icon: .back, size: InterfaceIconSize.regular) }
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
            Text(document.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if !document.text.isEmpty { downloadMenu }
            if !fills {
                Button(action: onClose) { InterfaceIconView(icon: .close, size: InterfaceIconSize.regular) }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .help(WorkDocument.closeTitle).accessibilityLabel(WorkDocument.closeTitle)
            }
        }
        .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 14).padding(.top, 36).padding(.bottom, 10)
    }
}

struct DocumentDownloadStrip: View {
    @ObservedObject var notices: DocumentDownloadNotices
    let renderSafe: Bool
    let chooseAnother: () -> Void

    var body: some View {
        if let notice = notices.notice {
            ArtifactExportStrip(notice: notice, renderSafe: renderSafe, chooseAnother: chooseAnother, dismiss: { notices.dismiss() })
        }
    }
}

@MainActor
final class DocumentDownloadNotices: ObservableObject {
    @Published private(set) var notice: ArtifactExportNotice?
    private(set) var documentID: String?
    private var dismissal: Task<Void, Never>?

    func show(document id: String) {
        guard id != documentID else { return }
        documentID = id
        dismiss()
    }

    func begin(_ format: DocumentDownloadFormat, _ content: DocumentDownloadContent, flow: DocumentDownloadFlow,
               announce: Bool) async {
        let id = documentID
        guard let found = await flow.begin(format, content), id == documentID else { return }
        present(found, announce: announce)
    }

    func chooseAnother(_ content: DocumentDownloadContent, flow: DocumentDownloadFlow, announce: Bool) async {
        guard let attempt = notice?.attempt else { return }
        let id = documentID
        guard let found = await flow.chooseAnother(attempt, content), id == documentID else { return }
        present(found, announce: announce)
    }

    func dismiss() {
        dismissal?.cancel()
        dismissal = nil
        notice = nil
    }

    private func present(_ found: ArtifactExportNotice, announce: Bool) {
        dismissal?.cancel()
        dismissal = nil
        notice = found
        guard announce else { return }
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: found.message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        guard found.isSaved else { return }
        dismissal = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, !Task.isCancelled, self.notice == found else { return }
            self.notice = nil
            self.dismissal = nil
        }
    }
}

enum DocumentDownloadListMetrics {
    static let referenceTitle: CGFloat = 24
    static let title: CGFloat = 14
    static let scale = title / referenceTitle
    static let rowHeight = 80 * scale
    static let rowWidth = 883 * scale
    static let rowRadius = 14 * scale
    static let panelInset = 29 * scale
    static let panelPadding = 14 * scale
    static let panelRadius = 20 * scale
    static let panelWidth = rowWidth + 2 * panelInset
    static let tile = 57 * scale
    static let tileRadius = 10 * scale
    static let tileStroke = 2 * scale
    static let tileInset = 14 * scale
    static let titleGap = 16 * scale
    static let wordIcon = 36 * scale
    static let wordApp = 70 * scale
    static let wordIdentifier = "com.microsoft.Word"
    static let titleFont = Font.system(size: title, weight: .light)
    static let pdfSide = 30 * scale
    static let pdfRadius = 7 * scale
    static let pdfLettering = 17 * scale
    static let pdfRed = Color(red: 229 / 255, green: 37 / 255, blue: 42 / 255)
    static let markdownWidth = 37 * scale
    static let markdownHeight = 24 * scale
    static let glyphWidth = 24 * scale
    static let glyphHeight = 23 * scale
    static let glyphStroke = 2.5 * scale
    static let glyphInset = 20 * scale
    static let label = 20 * scale
    static let labelBaseline = 16.5 * scale
}

struct PDFMark: View {
    private typealias Metrics = DocumentDownloadListMetrics

    var body: some View {
        RoundedRectangle(cornerRadius: Metrics.pdfRadius)
            .fill(Metrics.pdfRed)
            .frame(width: Metrics.pdfSide, height: Metrics.pdfSide)
            .overlay {
                Text("PDF")
                    .font(.system(size: Metrics.pdfLettering, weight: .bold).width(.compressed))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, Metrics.pdfSide * 4 / 30)
            }
    }
}

struct MarkdownMarkShape: Shape {
    static let box = CGSize(width: 37, height: 24)

    func path(in rect: CGRect) -> Path {
        let sx = rect.width / Self.box.width
        let sy = rect.height / Self.box.height
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy) }
        let unit = min(sx, sy)
        var outline = Path(roundedRect: CGRect(x: rect.minX + sx, y: rect.minY + sy, width: 35 * sx, height: 22 * sy), cornerRadius: 3 * unit)
        outline = outline.strokedPath(StrokeStyle(lineWidth: 2 * unit))
        var letter = Path()
        letter.move(to: point(6.5, 17.5))
        letter.addLine(to: point(6.5, 5.5))
        letter.addLine(to: point(11.5, 12.5))
        letter.addLine(to: point(16.5, 5.5))
        letter.addLine(to: point(16.5, 17.5))
        let stroked = letter.strokedPath(StrokeStyle(lineWidth: 3.5 * unit, lineCap: .butt, lineJoin: .miter))
        var arrow = Path(CGRect(x: rect.minX + 24.75 * sx, y: rect.minY + 5 * sy, width: 3.5 * sx, height: 6.5 * sy))
        arrow.move(to: point(21.5, 11.5))
        arrow.addLine(to: point(31.5, 11.5))
        arrow.addLine(to: point(26.5, 17.5))
        arrow.closeSubpath()
        var mark = outline
        mark.addPath(stroked)
        mark.addPath(arrow)
        return mark
    }
}

struct DownloadGlyphShape: Shape {
    static let box = CGSize(width: 24, height: 23)

    func path(in rect: CGRect) -> Path {
        let sx = rect.width / Self.box.width
        let sy = rect.height / Self.box.height
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy) }
        var path = Path()
        path.move(to: point(12, 0))
        path.addLine(to: point(12, 17.5))
        path.move(to: point(5, 10))
        path.addLine(to: point(12, 17.5))
        path.addLine(to: point(19, 10))
        path.move(to: point(0, 23))
        path.addLine(to: point(24, 23))
        return path
    }
}

struct DownloadGlyph: View {
    private typealias Metrics = DocumentDownloadListMetrics

    var body: some View {
        DownloadGlyphShape()
            .stroke(style: StrokeStyle(lineWidth: Metrics.glyphStroke, lineCap: .round, lineJoin: .round))
            .frame(width: Metrics.glyphWidth, height: Metrics.glyphHeight)
            .padding(Metrics.glyphStroke / 2)
    }
}

struct DocumentDownloadList: View {
    static let heading = "Download as"
    let choose: (DocumentDownloadFormat) -> Void

    private typealias Metrics = DocumentDownloadListMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(Self.heading)
                .font(.system(size: Metrics.label))
                .foregroundStyle(Theme.textSecondary)
                .padding(.leading, Metrics.tileInset)
                .padding(.bottom, Metrics.labelBaseline + NSFont.systemFont(ofSize: Metrics.label).descender)
                .accessibilityAddTraits(.isHeader)
            ForEach(DocumentDownloadFormat.allCases, id: \.self) { format in
                DocumentDownloadRow(format: format) { choose(format) }
            }
        }
        .padding(.vertical, DocumentDownloadListMetrics.panelPadding)
        .padding(.horizontal, DocumentDownloadListMetrics.panelInset)
        .background(RoundedRectangle(cornerRadius: DocumentDownloadListMetrics.panelRadius).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: DocumentDownloadListMetrics.panelRadius).stroke(Theme.hairline, lineWidth: 1))
    }
}

struct DocumentDownloadRow: View {
    let format: DocumentDownloadFormat
    let action: () -> Void
    @State private var hovering = false

    private typealias Metrics = DocumentDownloadListMetrics

    static func flattened(_ image: NSImage, side: CGFloat) -> NSImage {
        let pixels = Int((side * 3).rounded())
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return image }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        let flat = NSImage(size: NSSize(width: side, height: side))
        flat.addRepresentation(bitmap)
        return flat
    }

    @MainActor static let wordAppIcon: NSImage? = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Metrics.wordIdentifier).map {
        flattened(NSWorkspace.shared.icon(forFile: $0.path), side: Metrics.wordApp)
    }
    @MainActor static let wordFileIcon = NSWorkspace.shared.icon(for: DocumentDownloadPanel.type(.word))

    private var tile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Metrics.tileRadius).fill(Theme.surface)
            switch format {
            case .word:
                if let icon = Self.wordAppIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: Metrics.wordApp, height: Metrics.wordApp)
                } else {
                    Image(nsImage: Self.wordFileIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: Metrics.wordIcon, height: Metrics.wordIcon)
                }
            case .pdf:
                PDFMark()
            case .markdown:
                MarkdownMarkShape()
                    .fill(Theme.textPrimary)
                    .frame(width: Metrics.markdownWidth, height: Metrics.markdownHeight)
            }
            RoundedRectangle(cornerRadius: Metrics.tileRadius).strokeBorder(Theme.hairline, lineWidth: Metrics.tileStroke)
        }
        .frame(width: Metrics.tile, height: Metrics.tile)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.tileRadius))
        .accessibilityHidden(true)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: Metrics.titleGap) {
                tile
                Text(format.title).font(Metrics.titleFont).foregroundStyle(Theme.textPrimary)
                Spacer(minLength: Metrics.titleGap)
                DownloadGlyph()
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityHidden(true)
            }
            .padding(.leading, Metrics.tileInset)
            .padding(.trailing, Metrics.glyphInset)
            .frame(width: Metrics.rowWidth, height: Metrics.rowHeight)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: Metrics.rowRadius).fill(hovering ? Theme.surfaceHover : Color.clear))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(format.title)
    }
}

private struct DocumentDownloadsShownKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var documentDownloadsShown: Bool {
        get { self[DocumentDownloadsShownKey.self] }
        set { self[DocumentDownloadsShownKey.self] = newValue }
    }
}
