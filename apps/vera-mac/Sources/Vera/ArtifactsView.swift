import SwiftUI
import AppKit
import MarkdownUI

extension ArtifactKind {
    var label: String {
        switch self {
        case .document: return "Document"
        case .image: return "Image"
        case .fileChange: return "File change"
        case .canvas: return "Canvas"
        }
    }

    var symbol: String {
        switch self {
        case .document: return "doc.text"
        case .image: return "photo"
        case .fileChange: return "doc.badge.ellipsis"
        case .canvas: return "rectangle.and.pencil.and.ellipsis"
        }
    }
}

enum ArtifactKindFilter: CaseIterable, Identifiable, Hashable {
    case all, document, image, fileChange, canvas

    var id: Self { self }

    var title: String {
        switch self {
        case .all: return "All"
        case .document: return "Documents"
        case .image: return "Images"
        case .fileChange: return "File changes"
        case .canvas: return "Canvas"
        }
    }

    func matches(_ kind: ArtifactKind) -> Bool {
        switch self {
        case .all: return true
        case .document: return kind == .document
        case .image: return kind == .image
        case .fileChange: return kind == .fileChange
        case .canvas: return kind == .canvas
        }
    }
}

enum ArtifactDateLabel {
    static func text(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let style = Date.FormatStyle(date: .omitted, time: .omitted).month(.abbreviated).day()
        return sameYear ? date.formatted(style) : date.formatted(style.year())
    }

    static func origin(_ record: ArtifactRecord, companionName: String?) -> String {
        if record.originTitle == CompanionSavedText.marker {
            return ArtifactLibrarySelection.companionOriginLabel(name: CompanionSentence.savedName(companionName))
        }
        let title = record.originTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title
    }
}

struct ArtifactLibrarySelection: Equatable {
    static func contentKept(kind: ArtifactKind, details: ArtifactDetails) -> Bool {
        kind != .fileChange || details.contentAvailable
    }

    static let openTitle = "Open in conversation"
    static let reviseTitle = "Revise"
    static let saveTitle = "Save as…"
    static let revealTitle = "Reveal in Finder"
    static let copyTitle = "Copy"

    static func actionTitles(conversationExists: Bool, contentKept: Bool, canReveal: Bool) -> [String] {
        var titles: [String] = []
        if conversationExists { titles.append(openTitle) }
        if conversationExists, contentKept { titles.append(reviseTitle) }
        if contentKept { titles.append(saveTitle) }
        if canReveal { titles.append(revealTitle) }
        if contentKept { titles.append(copyTitle) }
        return titles
    }

    var selectedID: String?
    var search = ""
    var filter: ArtifactKindFilter = .all
    var conversationFilter: String? {
        didSet { if conversationFilter == nil { holdsCompanionFilter = false } }
    }
    var holdsCompanionFilter = false

    func companionID(_ current: String?) -> String? {
        holdsCompanionFilter ? conversationFilter : current
    }

    mutating func companionThreadChanged(from old: String?, to new: String?) {
        if let old, conversationFilter == old {
            if let new {
                conversationFilter = new
                holdsCompanionFilter = false
            } else {
                holdsCompanionFilter = true
            }
        } else if holdsCompanionFilter, let new {
            conversationFilter = new
            holdsCompanionFilter = false
        }
    }

    func visible(_ records: [ArtifactRecord], companionName: String? = nil, companionThreadID: String? = nil) -> [ArtifactRecord] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return records.filter { record in
            guard filter.matches(record.kind) else { return false }
            if let conversationFilter, !Self.matches(record, conversation: conversationFilter, companionThreadID: companionID(companionThreadID)) { return false }
            guard !query.isEmpty else { return true }
            return record.title.localizedCaseInsensitiveContains(query)
                || (Self.searchableOrigin(record, companionName: companionName)?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    static func matches(_ record: ArtifactRecord, conversation: String, companionThreadID: String?) -> Bool {
        if record.conversationID == conversation { return true }
        return conversation == companionThreadID && record.originTitle == CompanionSavedText.marker
    }

    static func searchableOrigin(_ record: ArtifactRecord, companionName: String?) -> String? {
        guard record.originTitle == CompanionSavedText.marker else { return record.originTitle }
        return companionOriginLabel(name: CompanionSentence.savedName(companionName))
    }

    func selected(in records: [ArtifactRecord], companionName: String? = nil, companionThreadID: String? = nil) -> ArtifactRecord? {
        guard let selectedID else { return nil }
        return visible(records, companionName: companionName, companionThreadID: companionThreadID).first { $0.id == selectedID }
    }

    func resolved(in records: [ArtifactRecord], companionName: String? = nil, companionThreadID: String? = nil) -> ArtifactRecord? {
        var settled = self
        settled.reconcile(records, companionName: companionName, companionThreadID: companionThreadID)
        return settled.selected(in: records, companionName: companionName, companionThreadID: companionThreadID)
    }

    mutating func reconcile(_ records: [ArtifactRecord], companionName: String? = nil, companionThreadID: String? = nil) {
        let shown = visible(records, companionName: companionName, companionThreadID: companionThreadID)
        if let selectedID, shown.contains(where: { $0.id == selectedID }) { return }
        selectedID = shown.first?.id
    }

    mutating func open(_ id: String, in records: [ArtifactRecord], companionName: String? = nil, companionThreadID: String? = nil) -> Bool {
        guard let record = records.first(where: { $0.id == id }) else {
            reconcile(records, companionName: companionName, companionThreadID: companionThreadID)
            return false
        }
        search = ""
        if !filter.matches(record.kind) { filter = .all }
        if let conversationFilter, !Self.matches(record, conversation: conversationFilter, companionThreadID: companionID(companionThreadID)) {
            self.conversationFilter = nil
        }
        selectedID = record.id
        return true
    }

    mutating func adoptConversation(_ id: String, in records: [ArtifactRecord], companionName: String? = nil, companionThreadID: String? = nil) {
        conversationFilter = id
        search = ""
        filter = .all
        reconcile(records, companionName: companionName, companionThreadID: companionThreadID)
    }

    mutating func apply(conversation: String?, open id: String?, in records: [ArtifactRecord], companionName: String? = nil,
                        companionThreadID: String? = nil) {
        if let conversation { adoptConversation(conversation, in: records, companionName: companionName, companionThreadID: companionThreadID) }
        if let id { _ = open(id, in: records, companionName: companionName, companionThreadID: companionThreadID) }
    }

    static let companionFilterTitle = "From {name}"

    static func companionOriginLabel(name: String?) -> String {
        name ?? "Your companion"
    }
}

extension ChatStore {
    func librarySaveData(_ version: ArtifactVersion) -> Result<Data, ArtifactExportProblem> {
        let result = artifactSource(version)
        guard case .success(let data) = result, !version.details.sources.isEmpty,
              let kind = (artifactRecords.first(where: { $0.id == version.artifactID })
                ?? (try? artifactRepository?.artifact(version.artifactID)))?.kind,
              kind == .document || (kind == .canvas && (version.details.canvasType ?? .markdown) == .markdown),
              let text = String(data: data, encoding: .utf8) else { return result }
        let exported = CitationResolver.exportText(text, sources: version.details.sources)
        return exported == text ? result : .success(Data(exported.utf8))
    }

    static let originSeparator = " · "

    func artifactOriginLine(_ record: ArtifactRecord, lead: String = "", tail: String = "") -> CompanionLine {
        let companion = isVeraThread(record.conversationID) || record.originTitle == CompanionSavedText.marker
        guard companion, companionName != nil else {
            let label = artifactOriginLabel(record)
            if label.isEmpty { return .literal(lead + (tail.hasPrefix(Self.originSeparator) ? String(tail.dropFirst(Self.originSeparator.count)) : tail)) }
            return .literal(lead + label + tail)
        }
        var parts: [CompanionLinePart] = []
        if !lead.isEmpty { parts.append(.text(lead)) }
        parts.append(.name)
        if !tail.isEmpty { parts.append(.text(tail)) }
        return .parts(parts)
    }

    func artifactOriginLabel(_ record: ArtifactRecord) -> String {
        if let id = record.conversationID, isVeraThread(id) {
            return ArtifactLibrarySelection.companionOriginLabel(name: companionName)
        }
        return ArtifactDateLabel.origin(record, companionName: companionName)
    }
}

struct ArtifactsView: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.renderSafe) private var renderSafe
    @State private var state: ArtifactLibrarySelection
    @State private var exportNotice: ArtifactExportNotice?
    @State private var noticeDismissal: Task<Void, Never>?

    init(initialSelection: String? = nil, conversationFilter: String? = nil,
         initialFilter: ArtifactKindFilter = .all, initialSearch: String = "",
         initialExportNotice: ArtifactExportNotice? = nil) {
        _state = State(initialValue: ArtifactLibrarySelection(
            selectedID: initialSelection, search: initialSearch, filter: initialFilter,
            conversationFilter: conversationFilter))
        _exportNotice = State(initialValue: initialExportNotice)
    }

    private var conversationFilterTitle: CompanionLine? {
        guard let conversationFilter = state.conversationFilter else { return nil }
        if store.isVeraThread(conversationFilter) || state.holdsCompanionFilter {
            return .named(ArtifactLibrarySelection.companionFilterTitle)
        }
        return store.conversations.first { $0.id == conversationFilter }.map { (conversation: Conversation) -> CompanionLine in .literal("From \(conversation.title)") }
    }

    private var filtered: [ArtifactRecord] {
        state.visible(store.artifactRecords, companionName: store.companionName, companionThreadID: store.veraThreadID)
    }

    private var selected: ArtifactRecord? {
        state.resolved(in: store.artifactRecords, companionName: store.companionName, companionThreadID: store.veraThreadID)
    }

    var body: some View {
        Group {
            if store.artifactRecords.isEmpty {
                DestinationPlaceholder(section: .artifacts)
            } else {
                HStack(spacing: 0) {
                    listColumn.frame(width: 300)
                    Rectangle().fill(Theme.hairline).frame(width: 1)
                    detailColumn.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
        .onAppear {
            if !renderSafe { store.reloadArtifacts() }
            consumeRequests()
            state.reconcile(store.artifactRecords, companionName: store.companionName, companionThreadID: store.veraThreadID)
        }
        .onChange(of: store.requestedArtifactID) { _, _ in consumeRequests() }
        .onChange(of: store.pendingLibraryConversationID) { _, _ in consumeRequests() }
        .onChange(of: state.search) { _, _ in state.reconcile(store.artifactRecords, companionName: store.companionName, companionThreadID: store.veraThreadID) }
        .onChange(of: state.filter) { _, _ in state.reconcile(store.artifactRecords, companionName: store.companionName, companionThreadID: store.veraThreadID) }
        .onChange(of: state.conversationFilter) { _, _ in state.reconcile(store.artifactRecords, companionName: store.companionName, companionThreadID: store.veraThreadID) }
        .onChange(of: store.artifactRecords) { _, records in state.reconcile(records, companionName: store.companionName, companionThreadID: store.veraThreadID) }
        .onChange(of: store.veraThreadID) { old, new in
            state.companionThreadChanged(from: old, to: new)
            state.reconcile(store.artifactRecords, companionName: store.companionName, companionThreadID: new)
        }
        .onChange(of: store.companionName) { _, name in state.reconcile(store.artifactRecords, companionName: name, companionThreadID: store.veraThreadID) }
    }

    private func consumeRequests() {
        let conversation = store.pendingLibraryConversationID
        let id = store.requestedArtifactID
        guard conversation != nil || id != nil else { return }
        store.pendingLibraryConversationID = nil
        store.requestedArtifactID = nil
        state.apply(conversation: conversation, open: id, in: store.artifactRecords, companionName: store.companionName,
                    companionThreadID: store.veraThreadID)
    }

    private var listColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            searchField
            WrappingLayout(spacing: 6) {
                ForEach(ArtifactKindFilter.allCases) { option in
                    ArtifactFilterPill(title: option.title, selected: option == state.filter) { state.filter = option }
                }
            }
            if let title = conversationFilterTitle {
                Button {
                    state.conversationFilter = nil
                } label: {
                    HStack(spacing: 6) {
                        CompanionLineText(line: title).font(.system(size: 12, weight: .medium))
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(Theme.surfaceSelected))
                }
                .buttonStyle(.plain)
                .help("Showing only results from this conversation")
                .accessibilityLabel("\(title.plain(name: store.companionName)). Clear filter")
            }
            if filtered.isEmpty {
                Spacer(minLength: 0)
            } else {
                ShotSafeScroll(renderSafe: renderSafe) {
                    VStack(spacing: 2) {
                        ForEach(filtered) { record in
                            ArtifactRow(record: record, origin: store.artifactOriginLine(record, tail: " · \(ArtifactDateLabel.text(record.updatedAt))"),
                                        selected: record.id == selected?.id)
                                .contentShape(Rectangle())
                                .onTapGesture { state.selectedID = record.id }
                                .accessibilityAddTraits(.isButton)
                                .accessibilityAction { state.selectedID = record.id }
                        }
                    }
                    .padding(.bottom, 12)
                }
            }
        }
        .padding(.horizontal, 12).padding(.top, 20)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            if renderSafe {
                Text(state.search.isEmpty ? "Search your Library" : state.search).font(.system(size: 13))
                    .foregroundStyle(state.search.isEmpty ? Theme.textSecondary : Theme.textPrimary)
                Spacer(minLength: 0)
            } else {
                TextField("Search your Library", text: $state.search).textFieldStyle(.plain).font(.system(size: 13))
                    .accessibilityLabel("Search your Library")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairline, lineWidth: 1))
    }

    private var detailColumn: some View {
        VStack(spacing: 0) {
            if let exportNotice {
                ArtifactExportStrip(
                    notice: exportNotice, renderSafe: renderSafe,
                    chooseAnother: { chooseAnotherLocation() }, dismiss: { dismissNotice() })
            }
            if let selected {
                ArtifactDetail(record: selected, onSaveAs: beginExport).id(selected.id)
            } else {
                Text("Nothing matches your search or filters.").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var exportFlow: ArtifactExportFlow {
        let store = store
        return ArtifactExportFlow(
            exporter: ArtifactExporter(read: { store.librarySaveData($0) }),
            choose: { fileName, directory in Self.chooseDestination(fileName: fileName, directory: directory) })
    }

    private static func chooseDestination(fileName: String, directory: URL?) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName
        panel.canCreateDirectories = true
        if let directory { panel.directoryURL = directory }
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    private func beginExport(_ record: ArtifactRecord, _ version: ArtifactVersion, _ fileName: String) {
        guard let notice = exportFlow.begin(record, version: version, fileName: fileName) else { return }
        show(notice)
    }

    private func chooseAnotherLocation() {
        guard let attempt = exportNotice?.attempt,
              let notice = exportFlow.chooseAnother(attempt) else { return }
        show(notice)
    }

    private func dismissNotice() {
        noticeDismissal?.cancel()
        noticeDismissal = nil
        exportNotice = nil
    }

    private func show(_ notice: ArtifactExportNotice) {
        noticeDismissal?.cancel()
        noticeDismissal = nil
        exportNotice = notice
        guard !renderSafe else { return }
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: notice.message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        guard notice.isSaved else { return }
        noticeDismissal = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, exportNotice == notice else { return }
            exportNotice = nil
            noticeDismissal = nil
        }
    }
}

struct ArtifactExportStrip: View {
    let notice: ArtifactExportNotice
    let renderSafe: Bool
    let chooseAnother: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: notice.isSaved ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(notice.isSaved ? Theme.accent : Color.orange)
                    .accessibilityHidden(true)
                Text(notice.message).font(.system(size: 12)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !notice.isSaved { controls.fixedSize() }
            }
            .padding(.horizontal, 24).padding(.vertical, 9)
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
        .background(Theme.surface)
        .accessibilityElement(children: .contain)
    }

    private var controls: some View {
        HStack(spacing: 14) {
            if notice.canChooseLocation { control("Save somewhere else…", action: chooseAnother) }
            if renderSafe {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            } else {
                Button(action: dismiss) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Theme.textSecondary)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
        }
    }

    @ViewBuilder
    private func control(_ title: String, action: @escaping () -> Void) -> some View {
        if renderSafe {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.accent)
        } else {
            Button(title, action: action)
                .buttonStyle(.borderless).font(.system(size: 12))
                .accessibilityLabel(title)
        }
    }
}

private struct ArtifactFilterPill: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .medium))
                .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(selected ? Theme.surfaceSelected : Theme.surface)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Theme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show \(title.lowercased())")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

private struct ArtifactRow: View {
    let record: ArtifactRecord
    let origin: CompanionLine
    let selected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: record.kind.symbol).font(.system(size: 13)).foregroundStyle(Theme.accent)
                .frame(width: 18).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(record.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                CompanionLineText(line: origin)
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(selected ? Theme.surfaceSelected : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(record.kind.label), \(record.title)")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

private struct ArtifactDetail: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.renderSafe) private var renderSafe
    let record: ArtifactRecord
    let onSaveAs: (ArtifactRecord, ArtifactVersion, String) -> Void
    @State private var chosenVersionID: String?
    @State private var revising = false
    @State private var copies = CopyFeedback()

    var body: some View {
        let versions = store.artifactVersions(record.id)
        let version = versions.first { $0.id == chosenVersionID } ?? versions.last
        VStack(alignment: .leading, spacing: 0) {
            header(versions: versions, version: version)
                .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 14)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            if let version {
                ShotSafeScroll(renderSafe: renderSafe) {
                    ArtifactContent(record: record, version: version)
                        .padding(24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text("This item has no saved versions.").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(isPresented: $revising) {
            ArtifactReviseSheet { change in store.reviseArtifact(record, change: change) }
        }
        .onChange(of: version?.id) { _, shown in
            if let shown { copies.clear(except: shown) } else { copies.clear() }
        }
        .onDisappear { copies.clear() }
    }

    private func header(versions: [ArtifactVersion], version: ArtifactVersion?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(record.title).font(.system(size: 17, weight: .semibold)).lineLimit(2)
                        .textSelection(.enabled)
                    CompanionLineText(line: store.artifactOriginLine(record, lead: "\(record.kind.label) · ",
                                                                     tail: " · \(ArtifactDateLabel.text(version?.createdAt ?? record.updatedAt))"))
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if versions.count > 1, let version {
                    versionPicker(versions: versions, current: version)
                }
            }
            if let version { actions(version: version) }
        }
    }

    @ViewBuilder
    private func versionPicker(versions: [ArtifactVersion], current: ArtifactVersion) -> some View {
        let label = "Version \(current.ordinal) of \(versions.count)"
        if renderSafe {
            HStack(spacing: 4) {
                Text(label).font(.system(size: 12))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9))
            }
            .foregroundStyle(Theme.textSecondary)
        } else {
            Menu {
                ForEach(versions.reversed()) { item in
                    Button {
                        chosenVersionID = item.id
                    } label: {
                        if item.id == current.id {
                            Label("Version \(item.ordinal)", systemImage: "checkmark")
                        } else {
                            Text("Version \(item.ordinal)")
                        }
                    }
                }
            } label: {
                Text(label).font(.system(size: 12))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Version")
            .accessibilityValue(label)
        }
    }

    private struct ActionItem: Identifiable {
        let id: String
        let symbol: String
        let run: () -> Void
    }

    private func actionItems(version: ArtifactVersion) -> [ActionItem] {
        let reveal = revealURL(version)
        let titles = ArtifactLibrarySelection.actionTitles(
            conversationExists: store.artifactConversationExists(record),
            contentKept: ArtifactLibrarySelection.contentKept(kind: record.kind, details: version.details),
            canReveal: reveal != nil)
        return titles.map { title in
            switch title {
            case ArtifactLibrarySelection.openTitle:
                ActionItem(id: title, symbol: "bubble.left.and.text.bubble.right") { store.openArtifactConversation(record) }
            case ArtifactLibrarySelection.reviseTitle:
                ActionItem(id: title, symbol: "pencil") { revising = true }
            case ArtifactLibrarySelection.saveTitle:
                ActionItem(id: title, symbol: "square.and.arrow.down") { onSaveAs(record, version, suggestedName(version)) }
            case ArtifactLibrarySelection.revealTitle:
                ActionItem(id: title, symbol: "folder") {
                    if let reveal { NSWorkspace.shared.activateFileViewerSelecting([reveal]) }
                }
            default:
                ActionItem(id: title, symbol: "doc.on.doc") { copy(version) }
            }
        }
    }

    private func actions(version: ArtifactVersion) -> some View {
        let items = actionItems(version: version)
        return HStack(spacing: 14) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if renderSafe {
                    if index == 0 {
                        Text(item.id).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Theme.accent).clipShape(RoundedRectangle(cornerRadius: 6))
                    } else {
                        Label(item.id, systemImage: item.symbol).font(.system(size: 12)).foregroundStyle(Theme.accent)
                    }
                } else if index == 0 {
                    Button(item.id, action: item.run)
                        .buttonStyle(.borderedProminent).controlSize(.small).font(.system(size: 12))
                        .accessibilityLabel(item.id)
                        .modifier(ArtifactCopyMark(feedback: copies, id: version.id, shows: item.id == ArtifactLibrarySelection.copyTitle))
                } else {
                    Button(action: item.run) { Label(item.id, systemImage: item.symbol) }
                        .buttonStyle(.borderless).font(.system(size: 12))
                        .accessibilityLabel(item.id)
                        .modifier(ArtifactCopyMark(feedback: copies, id: version.id, shows: item.id == ArtifactLibrarySelection.copyTitle))
                }
            }
        }
    }

    private func revealURL(_ version: ArtifactVersion) -> URL? {
        switch record.kind {
        case .image:
            return store.artifactFileURL(version)
        case .fileChange:
            let details = version.details
            let candidates = details.changeKind == .trashed
                ? [details.movedFrom, details.filePath] : [details.filePath, details.movedFrom]
            guard let path = candidates.compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0) }) else {
                return nil
            }
            return URL(fileURLWithPath: path)
        case .document, .canvas:
            return nil
        }
    }

    private func suggestedName(_ version: ArtifactVersion) -> String {
        if record.kind == .fileChange, let path = version.details.filePath {
            let name = URL(fileURLWithPath: path).lastPathComponent
            if !name.isEmpty { return name }
        }
        return ArtifactExporter.fileName(title: record.title, fallback: record.kind.label,
                                         extension: URL(fileURLWithPath: version.fileName).pathExtension)
    }

    private func copy(_ version: ArtifactVersion) {
        let store = store
        let kind = record.kind
        copies.copy(version.id) {
            ArtifactCopy.source(kind: kind, version: version, data: { store.artifactData($0) }, text: { store.artifactText($0) })
        }
    }
}

enum ArtifactCopy {
    static func source(kind: ArtifactKind, version: ArtifactVersion,
                       data: (ArtifactVersion) -> Data?, text: (ArtifactVersion) -> String?) -> CopySource {
        switch kind {
        case .image:
            guard let bytes = data(version) else { return .unavailable(CopyOutcome.unreadableFile) }
            guard let image = NSImage(data: bytes) else { return .unavailable(CopyOutcome.unreadableImage) }
            return .image(image)
        case .document, .canvas:
            guard let body = text(version) else { return .unavailable(CopyOutcome.unreadableFile) }
            return .text(CitationResolver.exportText(body, sources: version.details.sources))
        case .fileChange:
            guard let body = text(version) else { return .unavailable(CopyOutcome.unreadableFile) }
            return .text(body)
        }
    }
}

private struct ArtifactCopyMark: ViewModifier {
    let feedback: CopyFeedback
    let id: String
    let shows: Bool

    func body(content: Content) -> some View {
        if shows {
            content.copyFeedback(feedback, id: id, placement: .after)
        } else {
            content
        }
    }
}

private struct ArtifactContent: View {
    @EnvironmentObject var store: ChatStore
    let record: ArtifactRecord
    let version: ArtifactVersion

    var body: some View {
        switch record.kind {
        case .document: document
        case .canvas where (version.details.canvasType ?? .markdown) == .markdown && !version.details.sources.isEmpty: document
        case .canvas: canvas
        case .image: image
        case .fileChange: ArtifactFileChangeContent(version: version, text: store.artifactText(version) ?? "")
        }
    }

    private var missing: some View {
        Text("This item is no longer on disk.").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
    }

    @ViewBuilder
    private var document: some View {
        if let text = store.artifactText(version) {
            let sources = version.details.sources.isEmpty ? [] : NativeResearchReportSafety.sources(version.details.sources)
            let resolved = CitationResolver.resolve(text: text, sources: sources, allowRecovery: true)
            VStack(alignment: .leading, spacing: 18) {
                CitedText(resolved: resolved, style: .document)
                if !resolved.sources.isEmpty {
                    SourcesRow(sources: resolved.sources, numbered: false)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .markdownImageProvider(NativeResearchImageProvider())
            .markdownInlineImageProvider(NativeResearchInlineImageProvider())
            .environment(\.openURL, OpenURLAction { url in
                NativeResearchReportSafety.destination(url.absoluteString) == nil ? .discarded : .systemAction
            })
        } else {
            missing
        }
    }

    @ViewBuilder
    private var canvas: some View {
        if let text = store.artifactText(version) {
            let artifact = Artifact(id: version.id, title: record.title, type: version.details.canvasType ?? .markdown,
                                    language: version.details.language ?? "", content: text)
            ArtifactPreview(artifact: artifact)
                .frame(minHeight: 460)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
        } else {
            missing
        }
    }

    @ViewBuilder
    private var image: some View {
        if let data = store.artifactData(version), let picture = NSImage(data: data) {
            Image(nsImage: picture)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: min(picture.size.width, 640), alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
                .accessibilityLabel(version.details.prompt ?? record.title)
        } else {
            Text("This image is no longer on disk.").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
        }
    }
}

private struct ArtifactDiffCell: Hashable {
    enum Tone { case same, removed, added }
    let text: String
    let tone: Tone
}

private struct ArtifactDiffRow: Identifiable {
    let id: Int
    let left: ArtifactDiffCell?
    let right: ArtifactDiffCell?
    let gap: Bool
}

private struct ArtifactFileChangeContent: View {
    let version: ArtifactVersion
    let text: String

    private var details: ArtifactDetails { version.details }
    private var kind: NativeFileChangeKind { details.changeKind ?? .edited }

    private var change: NativeFileChange {
        NativeFileChange(path: details.filePath ?? version.fileName, kind: kind, movedFrom: details.movedFrom)
    }

    private var sides: (before: String, after: String) {
        switch kind {
        case .created: return ("", text)
        case .trashed: return (details.beforeText ?? text, "")
        case .edited: return (details.beforeText ?? "", text)
        case .moved, .directory: return ("", "")
        }
    }

    private var rows: [ArtifactDiffRow] {
        let (before, after) = sides
        guard before != after else { return [] }
        var rows: [ArtifactDiffRow] = []
        for hunk in NativeLineDiff.hunks(before: before, after: after) {
            if hunk.id > 0 { rows.append(ArtifactDiffRow(id: rows.count, left: nil, right: nil, gap: true)) }
            var removed: [String] = []
            var added: [String] = []
            func flush() {
                for index in 0..<max(removed.count, added.count) {
                    rows.append(ArtifactDiffRow(
                        id: rows.count,
                        left: index < removed.count ? ArtifactDiffCell(text: removed[index], tone: .removed) : nil,
                        right: index < added.count ? ArtifactDiffCell(text: added[index], tone: .added) : nil,
                        gap: false))
                }
                removed.removeAll()
                added.removeAll()
            }
            for line in hunk.lines {
                switch line {
                case .same(let value):
                    flush()
                    let cell = ArtifactDiffCell(text: value, tone: .same)
                    rows.append(ArtifactDiffRow(id: rows.count, left: cell, right: cell, gap: false))
                case .removed(let value): removed.append(value)
                case .added(let value): added.append(value)
                }
            }
            flush()
        }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(change.title).font(.system(size: 14, weight: .medium))
                if let path = details.filePath {
                    Text(path).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).textSelection(.enabled)
                }
                if let movedFrom = details.movedFrom, kind == .moved {
                    Text("from \(movedFrom)").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
            }
            if !details.contentAvailable {
                Text("The file's contents weren't kept.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            } else {
                if details.truncated {
                    Text("This change was too large to keep in full.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
                let rows = rows
                if !rows.isEmpty { diff(rows) }
            }
        }
    }

    private func diff(_ rows: [ArtifactDiffRow]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                columnTitle("Before")
                Rectangle().fill(Theme.hairline).frame(width: 1)
                columnTitle("After")
            }
            .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            ForEach(rows) { row in
                HStack(spacing: 0) {
                    cell(row.left, gap: row.gap)
                    Rectangle().fill(Theme.hairline).frame(width: 1)
                    cell(row.right, gap: row.gap)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 4)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Changes to \(change.name)")
    }

    private func columnTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 7)
    }

    private func cell(_ cell: ArtifactDiffCell?, gap: Bool) -> some View {
        let tone = cell?.tone ?? .same
        let color: Color = tone == .removed ? .red : (tone == .added ? .green : Theme.textSecondary)
        let fill: Color = tone == .removed ? Color.red.opacity(0.08) : (tone == .added ? Color.green.opacity(0.08) : .clear)
        return Text(gap ? "…" : (cell?.text ?? ""))
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(gap ? Theme.textSecondary : color)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 12).padding(.vertical, 1)
            .background(cell == nil ? Color.clear : fill)
            .textSelection(.enabled)
    }
}

private struct ArtifactReviseSheet: View {
    let onSend: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var change = ""

    private var trimmed: String { change.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What should change?").font(.system(size: 15, weight: .semibold))
            TextField("Describe the change", text: $change, axis: .vertical)
                .lineLimit(4...10)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("What should change")
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Send") {
                    onSend(trimmed)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
