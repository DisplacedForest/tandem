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
    let onClose: () -> Void
    var downloads = DocumentDownloadFlow(choose: DocumentDownloadFlow.chooseDestination)
    @Environment(\.renderSafe) private var renderSafe
    @State private var notice: ArtifactExportNotice?
    @State private var noticeDismissal: Task<Void, Never>?

    static let downloadTitle = "Download"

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
            if let notice {
                ArtifactExportStrip(notice: notice, renderSafe: renderSafe,
                                    chooseAnother: { chooseAnother() }, dismiss: { dismissNotice() })
            }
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
        .onChange(of: document.id) { dismissNotice() }
    }

    private var downloadMenu: some View {
        Menu {
            ForEach(DocumentDownloadFormat.allCases, id: \.self) { format in
                Button(format.title) { begin(format) }
            }
        } label: {
            Image(systemName: "square.and.arrow.down").font(.system(size: 13))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Self.downloadTitle)
        .accessibilityLabel(Self.downloadTitle)
    }

    private func begin(_ format: DocumentDownloadFormat) {
        let content = download
        let downloads = downloads
        Task { @MainActor in
            guard let found = await downloads.begin(format, content) else { return }
            show(found)
        }
    }

    private func chooseAnother() {
        guard let attempt = notice?.attempt else { return }
        let content = download
        let downloads = downloads
        Task { @MainActor in
            guard let found = await downloads.chooseAnother(attempt, content) else { return }
            show(found)
        }
    }

    private func dismissNotice() {
        noticeDismissal?.cancel()
        noticeDismissal = nil
        notice = nil
    }

    private func show(_ found: ArtifactExportNotice) {
        noticeDismissal?.cancel()
        noticeDismissal = nil
        notice = found
        guard !renderSafe else { return }
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: found.message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        guard found.isSaved else { return }
        noticeDismissal = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, notice == found else { return }
            notice = nil
            noticeDismissal = nil
        }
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
