import SwiftUI

@MainActor
extension ChatStore {
    func loadChatCheckpoints() {
        guard let local = repository as? LocalChatRepository else { return }
        chatCheckpoints = (try? local.chatCheckpoints()) ?? [:]
        chatClearedResults = (try? local.chatClearedResults()) ?? [:]
    }

    func chatCheckpoint(_ conversationID: String) -> NativeChatCheckpoint? {
        isVeraThread(conversationID) ? nil : chatCheckpoints[conversationID]
    }

    func dropChatCheckpoint(_ conversationID: String) {
        chatCheckpoints[conversationID] = nil
        try? (repository as? LocalChatRepository)?.deleteChatCheckpoint(conversationID: conversationID)
    }

    func summaryAnchor(in conversation: Conversation, visible: [Message]) -> UUID? {
        guard let checkpoint = chatCheckpoint(conversation.id),
              let last = conversation.messages.firstIndex(where: { $0.id == checkpoint.lastMessageID }) else { return nil }
        let shown = Set(visible.map(\.id))
        return conversation.messages[...last].last { shown.contains($0.id) }?.id
    }

    func summarizedRequest(_ messages: [Message], conversationID: String) -> (messages: [Message], summary: String?) {
        guard !isVeraThread(conversationID) else { return (messages, nil) }
        let cleared = NativeChatCompactor.clearing(messages, through: chatClearedResults[conversationID])
        guard let checkpoint = chatCheckpoint(conversationID) else { return (cleared, nil) }
        guard let tail = NativeChatCompactor.tail(after: checkpoint, in: cleared) else {
            dropChatCheckpoint(conversationID)
            return (cleared, nil)
        }
        return (tail, checkpoint.summary)
    }

    @discardableResult
    func clearOldToolResults(_ messages: [Message], conversationID: String) -> Bool {
        guard !isVeraThread(conversationID), let through = NativeChatCompactor.clearThrough(messages),
              through != chatClearedResults[conversationID] else { return false }
        if let held = chatClearedResults[conversationID], let old = messages.firstIndex(where: { $0.id == held }),
           let new = messages.firstIndex(where: { $0.id == through }), new <= old { return false }
        chatClearedResults[conversationID] = through
        try? (repository as? LocalChatRepository)?.saveChatClearedResults(conversationID: conversationID, through: through)
        return true
    }

    func settledMessages(_ conversation: Conversation) -> [Message] {
        NativeTurnHistoryMessage.snapshot(conversation.messages, current: Message(role: .user, text: "")).dropLast().map(\.message)
    }

    func compactFromComposer(_ text: String) -> Bool {
        guard let id = selectedID, !isVeraThread(id), attachments.isEmpty,
              let keep = NativeChatCompactor.keepWords(text) else { return false }
        compactChat(id, keep: keep)
        return true
    }

    @discardableResult
    func compactChat(_ id: String, keep: String?) -> Task<Void, Never>? {
        guard !isVeraThread(id), !compactingChats.contains(id),
              let conversation = conversations.first(where: { $0.id == id }) else { return nil }
        compactionFailures.remove(id)
        let settled = settledMessages(conversation)
        let held = chatCheckpoint(id)
        guard let plan = NativeChatCompactor.plan(messages: settled, after: held, keepTurns: 0, keepBytes: nil) else { return nil }
        guard let local = repository as? LocalChatRepository, let model = compactionModel() else {
            compactionFailures.insert(id)
            return nil
        }
        let previous = NativeChatCompactor.tail(after: held, in: settled) == nil ? nil : held?.summary
        compactingChats.insert(id)
        return Task { [weak self] in
            let summary = try? await NativeChatCompactor.summarize(
                transport: model.transport, model: model.name, previous: previous, messages: plan.summarized, keep: keep)
            guard let self else { return }
            self.compactingChats.remove(id)
            guard self.conversations.contains(where: { $0.id == id }) else { return }
            guard let summary else {
                self.compactionFailures.insert(id)
                return
            }
            let checkpoint = NativeChatCheckpoint(conversationID: id, lastMessageID: plan.last, summary: summary, createdAt: Date())
            do {
                try local.saveChatCheckpoint(checkpoint)
                self.chatCheckpoints[id] = checkpoint
            } catch {
                self.compactionFailures.insert(id)
            }
        }
    }

    func summaryStatus(_ conversationID: String) -> (text: String, working: Bool)? {
        if compactingChats.contains(conversationID) { return (NativeChatCompactor.working, true) }
        if compactionFailures.contains(conversationID) { return (NativeChatCompactor.failed, false) }
        return nil
    }
}

struct ChatSummaryMarkerRow: View {
    let checkpoint: NativeChatCheckpoint
    @State private var open: Bool

    init(checkpoint: NativeChatCheckpoint, open: Bool = false) {
        self.checkpoint = checkpoint
        _open = State(initialValue: open)
    }

    var body: some View {
        VStack(spacing: 10) {
            Button { open.toggle() } label: {
                HStack(spacing: 5) {
                    Text(NativeChatCompactor.marker)
                    InterfaceIconView(icon: open ? .collapse : .expand, size: InterfaceIconSize.small)
                }
                .font(.system(size: ConversationMetrics.metaSize))
                .foregroundStyle(Theme.warmTextSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(NativeChatCompactor.marker)
            if open {
                ProseMarkdown(text: NativeChatCompactor.shown(checkpoint.summary))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: ConversationMetrics.cardRadius).fill(Theme.cardFill))
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

struct ChatSummaryStatusRow: View {
    let text: String
    let working: Bool

    var body: some View {
        HStack(spacing: 6) {
            if working {
                ProgressView().controlSize(.small)
            } else {
                InterfaceIconView(icon: .warning, size: InterfaceIconSize.small)
            }
            Text(text)
        }
        .font(.system(size: ConversationMetrics.metaSize))
        .foregroundStyle(Theme.warmTextSecondary)
        .frame(maxWidth: .infinity, alignment: .center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}
