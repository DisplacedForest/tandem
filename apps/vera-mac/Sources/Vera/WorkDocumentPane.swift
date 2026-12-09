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

    static func make(_ open: OpenWorkDocument, references: [NativeTaskReference]) -> WorkDocument? {
        make(open, reference: reference(open, in: references))
    }

    static func make(_ open: OpenWorkDocument, reference: NativeTaskReference?) -> WorkDocument? {
        let shown = reference.flatMap { try? NativeTaskProjection.display(reference: $0, snapshot: $0.snapshot) }
        if let artifact = shown?.artifact ?? open.artifact {
            return WorkDocument(id: artifact.id, title: artifact.title, text: artifact.report, sources: artifact.sources,
                                finished: true, status: "")
        }
        guard let reference, let shown else { return nil }
        let text = reference.snapshot.map { written(title: shown.card.title, checkpoint: $0.checkpoint) } ?? ""
        let ended = [.stopped, .failed].contains(shown.card.status)
        return WorkDocument(id: reference.remoteTaskID ?? reference.id.uuidString, title: shown.card.title, text: text, sources: [],
                            finished: false, status: text.isEmpty || ended ? shown.card.milestone : "")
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
        if let cached = workDocumentCache, cached.open == open, cached.reference == reference { return cached.document }
        let document = WorkDocument.make(open, reference: reference)
        workDocumentCache = WorkDocumentCache(open: open, reference: reference, document: document)
        return document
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
    static let referenceTitle: CGFloat = 22.7
    static let title: CGFloat = 14
    static let scale = title / referenceTitle
    static let detail = 20.3 * scale
    static let rowHeight = 80 * scale
    static let tile = 52 * scale
    static let tileRadius = 10 * scale
    static let tileIcon = 32 * scale
    static let tileGap = 15 * scale
    static let lineGap: CGFloat = 2.5
    static let inset = 39 * scale
    static let glyphWidth = 22 * scale
    static let glyphHeight = 23 * scale
    static let glyphStroke = 2 * scale
    static let trailingCenter = 54 * scale
    static let panelRadius = 20 * scale
    static let panelWidth = 705 * scale
    static let panelPadding = 12 * scale
}

struct DownloadGlyphShape: Shape {
    static let box = CGSize(width: 22, height: 23)

    func path(in rect: CGRect) -> Path {
        let sx = rect.width / Self.box.width
        let sy = rect.height / Self.box.height
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy) }
        var path = Path()
        path.move(to: point(11, 0))
        path.addLine(to: point(11, 15))
        path.move(to: point(5, 9.5))
        path.addLine(to: point(11, 15.5))
        path.addLine(to: point(17, 9.5))
        path.move(to: point(0, 16))
        path.addLine(to: point(0, 21.5))
        path.addQuadCurve(to: point(1.5, 23), control: point(0, 23))
        path.addLine(to: point(20.5, 23))
        path.addQuadCurve(to: point(22, 21.5), control: point(22, 23))
        path.addLine(to: point(22, 16))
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
    let choose: (DocumentDownloadFormat) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(DocumentDownloadFormat.allCases, id: \.self) { format in
                DocumentDownloadRow(format: format) { choose(format) }
            }
        }
        .padding(.vertical, DocumentDownloadListMetrics.panelPadding)
        .frame(width: DocumentDownloadListMetrics.panelWidth)
        .background(RoundedRectangle(cornerRadius: DocumentDownloadListMetrics.panelRadius).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: DocumentDownloadListMetrics.panelRadius).stroke(Theme.hairline, lineWidth: 1))
    }
}

struct DocumentDownloadRow: View {
    let format: DocumentDownloadFormat
    let action: () -> Void
    @State private var hovering = false

    static func label(_ format: DocumentDownloadFormat) -> String { "\(format.title), \(format.detail)" }

    private typealias Metrics = DocumentDownloadListMetrics

    private var tile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Metrics.tileRadius).fill(Theme.surface)
            RoundedRectangle(cornerRadius: Metrics.tileRadius).stroke(Theme.hairline, lineWidth: 1)
            Image(nsImage: NSWorkspace.shared.icon(for: DocumentDownloadPanel.type(format)))
                .resizable()
                .interpolation(.high)
                .frame(width: Metrics.tileIcon, height: Metrics.tileIcon)
        }
        .frame(width: Metrics.tile, height: Metrics.tile)
        .accessibilityHidden(true)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: Metrics.tileGap) {
                tile
                VStack(alignment: .leading, spacing: Metrics.lineGap) {
                    Text(format.title).font(.system(size: Metrics.title, weight: .medium)).foregroundStyle(Theme.textPrimary)
                    Text(format.detail).font(.system(size: Metrics.detail)).foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: Metrics.tileGap)
                DownloadGlyph()
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityHidden(true)
            }
            .padding(.leading, Metrics.inset)
            .padding(.trailing, Metrics.trailingCenter - (Metrics.glyphWidth + Metrics.glyphStroke) / 2)
            .frame(height: Metrics.rowHeight)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: Metrics.tileRadius)
                .fill(hovering ? Theme.surfaceHover : Color.clear)
                .padding(.horizontal, Metrics.inset / 3))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(Self.label(format))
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
