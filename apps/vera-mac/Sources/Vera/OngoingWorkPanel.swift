import SwiftUI

struct OngoingWorkItem: Identifiable, Equatable {
    enum Glyph: Equatable, Sendable { case done, replied, partly, needsYou, running, waiting, problem, held }

    let id: String
    let conversationID: String
    let title: String
    let state: String
    let glyph: Glyph
    let artifact: NativeResearchArtifact?
    let reference: NativeTaskReference?
    let stopTitle: String?

    init(id: String, conversationID: String, title: String, state: String, glyph: Glyph,
         artifact: NativeResearchArtifact?, reference: NativeTaskReference?, stopTitle: String? = nil) {
        self.id = id
        self.conversationID = conversationID
        self.title = title
        self.state = state
        self.glyph = glyph
        self.artifact = artifact
        self.reference = reference
        self.stopTitle = stopTitle
    }

    init(reference: NativeTaskReference, title: String, state: String, glyph: Glyph, artifact: NativeResearchArtifact?,
         stopTitle: String? = nil) {
        self.init(id: reference.id.uuidString, conversationID: reference.origin.conversationID, title: title, state: state,
                  glyph: glyph, artifact: artifact, reference: reference, stopTitle: stopTitle)
    }

    var isActive: Bool { glyph == .running || glyph == .waiting }
    var isOngoing: Bool { isActive || glyph == .held }
}

struct OngoingWorkGroup: Identifiable, Equatable {
    let conversationID: String?
    let title: String
    let items: [OngoingWorkItem]

    var id: String { conversationID ?? "" }
}

enum OngoingWorkMetrics {
    static let panelWidth: CGFloat = 380
    static let minimumWindowWidth: CGFloat = 1120
    static let glyphSize: CGFloat = 28
}

enum OngoingWork {
    static let otherTitle = "Other"
    static let readyToOpen = "Ready to open"
    static let ongoingTitle = "Ongoing work"
    static let finishedTitle = "Finished or stopped"
    static let allFinishedTitle = "Finished work"
    static let nothingOngoing = "Nothing running right now."
    static let waitingRetry = "Waiting for you to retry"

    static func allFinished(_ items: [OngoingWorkItem]) -> Bool {
        !items.isEmpty && !items.contains(where: \.isOngoing)
    }

    static func panelTitle(_ items: [OngoingWorkItem]) -> String {
        allFinished(items) ? allFinishedTitle : ongoingTitle
    }

    static func split(_ items: [OngoingWorkItem]) -> (ongoing: [OngoingWorkItem], finished: [OngoingWorkItem]) {
        (items.filter(\.isOngoing), items.filter { !$0.isOngoing })
    }

    static func presentation(status: NativeTaskCardPresentation.Status, document: Bool,
                             hasArtifact: Bool, title: String? = nil) -> (glyph: OngoingWorkItem.Glyph, state: String) {
        let label = title ?? status.title(document: document)
        switch status {
        case .completed: return (.done, hasArtifact ? readyToOpen : label)
        case .preparing, .queued, .working, .stopping: return (.running, label)
        case .needsInput: return (.waiting, label)
        case .setAside: return (.held, label)
        case .newer: return (.problem, label)
        case .failed, .stopped: return (.problem, label)
        }
    }

    static func item(_ reference: NativeTaskReference, newFlow: Set<UUID> = [], connected: Set<String>? = nil) -> OngoingWorkItem {
        let document = reference.createRequest.workerType == "document"
        let display = try? NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot)
        let status = display?.card.status ?? .preparing
        let artifact = newFlow.contains(reference.id) ? nil : display?.artifact
        let shown = presentation(status: status, document: document, hasArtifact: artifact != nil, title: display?.card.statusTitle)
        let offered = display.map { NativeDisplayBlocksView.displayed($0.card, connected: connected?.contains(reference.id.uuidString) ?? true).card }
        let line = display.map { $0.card.asksRetry ? waitingRetry : $0.card.listState(shown.state) } ?? shown.state
        return OngoingWorkItem(reference: reference, title: NativeTaskDelivery.workTitle(reference, snapshot: reference.snapshot),
                               state: line, glyph: display?.card.listGlyph ?? shown.glyph, artifact: artifact,
                               stopTitle: offered.flatMap { $0.canCancel && [.preparing, .queued, .working].contains($0.status) ? $0.stopTitle : nil })
    }

    static func items(_ references: [NativeTaskReference], conversationID: String?, newFlow: Set<UUID> = [],
                      connected: Set<String>? = nil) -> [OngoingWorkItem] {
        guard let conversationID else { return [] }
        return references.reversed().filter { $0.origin.conversationID == conversationID }.map { item($0, newFlow: newFlow, connected: connected) }
    }

    static func activeCount(_ references: [NativeTaskReference], conversationID: String?) -> Int {
        items(references, conversationID: conversationID).filter(\.isActive).count
    }

    static func groups(_ references: [NativeTaskReference], conversations: [Conversation], newFlow: Set<UUID> = [],
                       connected: Set<String>? = nil) -> [OngoingWorkGroup] {
        let titles = Dictionary(conversations.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        var order: [String] = []
        var known: [String: [OngoingWorkItem]] = [:]
        var other: [OngoingWorkItem] = []
        for reference in references.reversed() {
            let entry = item(reference, newFlow: newFlow, connected: connected)
            guard titles[entry.conversationID] != nil else { other.append(entry); continue }
            if known[entry.conversationID] == nil { order.append(entry.conversationID) }
            known[entry.conversationID, default: []].append(entry)
        }
        var result = order.map { id in
            OngoingWorkGroup(conversationID: id, title: titles[id] ?? otherTitle, items: known[id] ?? [])
        }
        if !other.isEmpty { result.append(OngoingWorkGroup(conversationID: nil, title: otherTitle, items: other)) }
        return result
    }

    static func revealApplies(origin: String, selectedConversationID: String?, generation: Int,
                              latestGeneration: Int, cancelled: Bool = false) -> Bool {
        !cancelled && generation == latestGeneration && selectedConversationID == origin
    }

    static func owningMessageID(taskID: String, fallback: UUID?, in messages: [Message]) -> UUID? {
        let block = "task:" + taskID
        if let owner = messages.first(where: { $0.displayBlocks.contains { $0.id == block } }) { return owner.id }
        guard let fallback, messages.contains(where: { $0.id == fallback }) else { return nil }
        return fallback
    }
}

extension ChatStore {
    func revealOngoingWork(_ reference: NativeTaskReference, from pane: UUID? = nil) {
        let target = reference.origin.conversationID
        guard conversations.contains(where: { $0.id == target }) else { return }
        taskRevealGeneration &+= 1
        pendingTaskReveal = nil
        pendingHighlightMessageID = nil
        highlightedTaskID = nil
        if revealDeliveredResult(reference.id, conversationID: target) {
            if let messageID = deliveredMessageID(for: reference.id) { openDocumentWhenShown(messageID) }
            ownReveal(pane)
            return
        }
        if selectedID != target || !(section == .chat || section == .vera) { select(target) }
        pendingTaskReveal = reference.id.uuidString
        ownReveal(pane)
    }

    func stopOngoingWork(_ item: OngoingWorkItem) {
        guard item.stopTitle != nil else { return }
        cancelNativeTask(item.id)
    }
}

struct RevealPaneKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}

extension EnvironmentValues {
    var revealPane: UUID? {
        get { self[RevealPaneKey.self] }
        set { self[RevealPaneKey.self] = newValue }
    }
}

struct OpenedWorkDocumentKey: PreferenceKey {
    static let defaultValue: NativeResearchArtifact? = nil
    static func reduce(value: inout NativeResearchArtifact?, nextValue: () -> NativeResearchArtifact?) { value = value ?? nextValue() }
}

struct WorkDocumentSheet: ViewModifier {
    @Binding var document: NativeResearchArtifact?
    var inPane: NativeResearchArtifact? = nil

    func body(content: Content) -> some View {
        content
            .sheet(item: $document) { NativeResearchReportView(artifact: $0) }
            .preference(key: OpenedWorkDocumentKey.self, value: document ?? inPane)
    }
}

struct TranscriptHighlight: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.accent.opacity(active ? 0.14 : 0)).padding(-8))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.accent.opacity(active ? 0.9 : 0), lineWidth: 2).padding(-8))
    }
}

struct OngoingWorkGlyph: View {
    let glyph: OngoingWorkItem.Glyph

    static func icon(for glyph: OngoingWorkItem.Glyph) -> InterfaceIcon? {
        switch glyph {
        case .done: .tick
        case .partly: .stopped
        case .replied: .chat
        case .needsYou: .needsYou
        case .running: nil
        case .waiting: .question
        case .held: .pauseMark
        case .problem: .failed
        }
    }

    var body: some View {
        ZStack {
            switch glyph {
            case .done:
                Circle().fill(Theme.sage.opacity(0.18))
                InterfaceIconView(icon: Self.icon(for: glyph) ?? .tick, size: InterfaceIconSize.regular).foregroundStyle(Theme.sage)
            case .partly, .needsYou, .replied:
                Circle().fill(Theme.warmTextSecondary.opacity(0.16))
                InterfaceIconView(icon: Self.icon(for: glyph) ?? .stopped, size: InterfaceIconSize.regular).foregroundStyle(Theme.warmTextPrimary)
            case .running:
                Circle().stroke(Theme.cardStroke, lineWidth: 2).padding(4)
                Circle().trim(from: 0, to: 0.3).stroke(Theme.sage, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90)).padding(4)
            case .waiting:
                Circle().fill(Theme.warmTextSecondary.opacity(0.16))
                InterfaceIconView(icon: Self.icon(for: glyph) ?? .question, size: InterfaceIconSize.regular).foregroundStyle(Theme.warmTextPrimary)
            case .held:
                Circle().fill(Theme.warmTextSecondary.opacity(0.16))
                InterfaceIconView(icon: Self.icon(for: glyph) ?? .pauseMark, size: InterfaceIconSize.regular).foregroundStyle(Theme.warmTextPrimary)
            case .problem:
                Circle().fill(Theme.accent.opacity(0.18))
                InterfaceIconView(icon: Self.icon(for: glyph) ?? .failed, size: InterfaceIconSize.regular).foregroundStyle(Theme.accent)
            }
        }
        .frame(width: OngoingWorkMetrics.glyphSize, height: OngoingWorkMetrics.glyphSize)
        .accessibilityHidden(true)
    }
}

struct OngoingWorkCard: View {
    let item: OngoingWorkItem
    var onStop: (() -> Void)? = nil
    var stopFailed = false
    let action: () -> Void

    private var stopTitle: String? { onStop == nil ? nil : item.stopTitle }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 12) {
                    OngoingWorkGlyph(glyph: item.glyph)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.warmTextPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(stopFailed ? ChatStore.workLine(item.state, id: item.id, failed: [item.id]) : item.state)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.warmTextSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if stopTitle == nil {
                        InterfaceIconView(icon: .next, size: InterfaceIconSize.regular)
                            .foregroundStyle(Theme.warmTextSecondary)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.leading, 14).padding(.trailing, stopTitle == nil ? 14 : 4).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(item.title), \(item.state)")
            if let stopTitle, let onStop {
                Button(stopTitle, action: onStop)
                    .buttonStyle(ConversationButtonStyle(kind: .secondary))
                    .fixedSize()
                    .accessibilityLabel("\(stopTitle), \(item.title)")
                    .padding(.trailing, 14)
            }
        }
        .background(RoundedRectangle(cornerRadius: ConversationMetrics.cardRadius, style: .continuous).fill(Theme.cardFill))
        .overlay(RoundedRectangle(cornerRadius: ConversationMetrics.cardRadius, style: .continuous).stroke(Theme.cardStroke, lineWidth: 1))
    }
}

struct OngoingWorkPanel: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.renderSafe) private var renderSafe
    let conversationID: String?
    let onSelect: (NativeTaskReference) -> Void
    var onClose: (() -> Void)? = nil
    @State private var showingAll = false
    @State private var goingTo: NativeTaskReference?

    var body: some View {
        let items = OngoingWork.items(store.nativeTaskReferences, conversationID: conversationID, newFlow: store.nativeTaskNewFlowIDs,
                                      connected: store.connectedNativeTaskIDs)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(OngoingWork.panelTitle(items))
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.warmTextPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let onClose {
                    Button("Done", action: onClose)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityLabel("Close ongoing work")
                }
            }
            .frame(height: ConversationMetrics.avatarSize)
            .padding(.horizontal, 24).padding(.top, onClose == nil ? 36 : 24).padding(.bottom, 16)
            if renderSafe {
                sections(items)
                Spacer(minLength: 0)
            } else {
                ScrollView { sections(items) }
            }
            if !store.nativeTaskReferences.isEmpty {
                Button { showingAll = true } label: {
                    Text("View all work")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.sage)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.conversationBackground)
        .sheet(isPresented: $showingAll, onDismiss: {
            if let reference = goingTo { onSelect(reference) }
            goingTo = nil
        }) {
            OngoingWorkAllSheet(onGo: { reference in
                goingTo = reference
                showingAll = false
            })
            .environmentObject(store)
        }
    }

    private func sections(_ items: [OngoingWorkItem]) -> some View {
        let parts = OngoingWork.split(items)
        let allFinished = OngoingWork.allFinished(items)
        return VStack(alignment: .leading, spacing: 0) {
            if allFinished {
                EmptyView()
            } else if parts.ongoing.isEmpty {
                Text(OngoingWork.nothingOngoing)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.warmTextSecondary)
                    .padding(.horizontal, 24).padding(.bottom, 8)
            } else {
                list(parts.ongoing)
            }
            if allFinished {
                list(parts.finished)
            } else if !parts.finished.isEmpty {
                Text(OngoingWork.finishedTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.warmTextSecondary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 8)
                list(parts.finished)
            }
        }
    }

    private func list(_ items: [OngoingWorkItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(items) { item in
                OngoingWorkCard(item: item, onStop: { store.stopOngoingWork(item) },
                                stopFailed: store.nativeTaskStopFailures.contains(item.id)) { if let reference = item.reference { onSelect(reference) } }
            }
        }
        .padding(.horizontal, 24).padding(.bottom, 8)
    }
}

struct OngoingWorkAllSheet: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    let onGo: (NativeTaskReference) -> Void

    var body: some View {
        let groups = OngoingWork.groups(store.nativeTaskReferences, conversations: store.conversations, newFlow: store.nativeTaskNewFlowIDs,
                                        connected: store.connectedNativeTaskIDs)
        VStack(spacing: 0) {
            HStack {
                Text("All work")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.warmTextPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Close all work")
            }
            .padding(20)
            Rectangle().fill(Theme.cardStroke).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.warmTextSecondary)
                                .lineLimit(1)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(group.items) { item in
                                row(item, canGo: group.conversationID != nil)
                            }
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 480, idealWidth: 560, minHeight: 360, idealHeight: 520)
        .background(Theme.conversationBackground)
    }

    private func row(_ item: OngoingWorkItem, canGo: Bool) -> some View {
        HStack(spacing: 12) {
            OngoingWorkGlyph(glyph: item.glyph)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.warmTextPrimary)
                    .lineLimit(2)
                Text(ChatStore.workLine(item.state, id: item.id, failed: store.nativeTaskStopFailures))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.warmTextSecondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if let stopTitle = item.stopTitle {
                Button(stopTitle) { store.stopOngoingWork(item) }
                    .accessibilityLabel("\(stopTitle), \(item.title)")
            }
            if canGo, let reference = item.reference {
                Button("Go") { onGo(reference) }
                    .accessibilityLabel("Go to \(item.title)")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: ConversationMetrics.cardRadius, style: .continuous).fill(Theme.cardFill))
        .overlay(RoundedRectangle(cornerRadius: ConversationMetrics.cardRadius, style: .continuous).stroke(Theme.cardStroke, lineWidth: 1))
    }
}

struct OngoingWorkFooter: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.sage)
        }
        .buttonStyle(.plain)
    }
}
