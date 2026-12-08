import SwiftUI

struct OpenWorkDocument: Equatable, Sendable {
    var referenceID: UUID?
    var artifact: NativeResearchArtifact?
    let conversationID: String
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

    static func written(title: String, checkpoint: NativeTaskCheckpoint) -> String {
        let sections = checkpoint.outline.enumerated().compactMap { index, section -> String? in
            let revised = index < checkpoint.revisions.count ? checkpoint.revisions[index] : ""
            let drafted = index < checkpoint.drafts.count ? checkpoint.drafts[index] : ""
            let body = revised.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? drafted : revised
            guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            if checkpoint.outline.count == 1, section.heading == title { return body }
            return "## \(section.heading)\n\n\(body)"
        }
        guard !sections.isEmpty else { return "" }
        return "# \(title)\n\n" + sections.joined(separator: "\n\n") + "\n"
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
        return WorkDocument(id: reference.remoteTaskID ?? reference.id.uuidString, title: shown.card.title, text: text, sources: [],
                            finished: false, status: text.isEmpty ? shown.card.milestone : "")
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
    var shownWorkDocument: WorkDocument? {
        guard let open = openWorkDocument, open.conversationID == selectedID else { return nil }
        let reference = WorkDocument.reference(open, in: nativeTaskReferences)
        if let cached = workDocumentCache, cached.open == open, cached.reference == reference { return cached.document }
        let document = WorkDocument.make(open, reference: reference)
        workDocumentCache = WorkDocumentCache(open: open, reference: reference, document: document)
        return document
    }

    func openWorkDocument(card value: String) {
        guard let id = UUID(uuidString: value), let conversationID = selectedID else { return }
        if showCanvas { closeCanvas() }
        openWorkDocument = OpenWorkDocument(referenceID: id, artifact: nil, conversationID: conversationID)
    }

    func openWorkDocument(_ artifact: NativeResearchArtifact) {
        guard let conversationID = selectedID else { return }
        if showCanvas { closeCanvas() }
        let reference = nativeTaskReferences.first { $0.remoteTaskID == artifact.id }
        openWorkDocument = OpenWorkDocument(referenceID: reference?.id, artifact: artifact, conversationID: conversationID)
    }

    func closeWorkDocument() { openWorkDocument = nil }
}

struct WorkDocumentPane: View {
    let document: WorkDocument
    var fills = false
    let onClose: () -> Void
    @Environment(\.renderSafe) private var renderSafe

    private var resolved: ResolvedCitations {
        CitationResolver.resolve(text: document.text,
                                 sources: document.sources.isEmpty ? [] : NativeResearchReportSafety.sources(document.sources),
                                 allowRecovery: false)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.hairline).frame(height: 1)
            ShotSafeScroll(renderSafe: renderSafe) {
                VStack(alignment: .leading, spacing: 18) {
                    if document.text.isEmpty {
                        if !document.status.isEmpty {
                            Text(document.status).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                        }
                    } else {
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
