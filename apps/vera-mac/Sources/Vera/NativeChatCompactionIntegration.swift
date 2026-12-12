import SwiftUI

struct NativeChatCompactionContext {
    let messages: [Message]
    let build: @MainActor ([Message]) -> [NativeChatMessage]
}

@MainActor
extension ChatStore {
    func loadChatCheckpoints() {
        guard let local = repository as? LocalChatRepository else { return }
        chatCheckpoints = (try? local.chatCheckpoints()) ?? [:]
        chatClearedResults = (try? local.chatClearedResults()) ?? [:]
    }

    func chatCheckpoint(_ conversationID: String) -> NativeChatCheckpoint? {
        chatCheckpoints[conversationID]
    }

    func dropChatCheckpoint(_ conversationID: String) {
        chatCheckpoints[conversationID] = nil
        try? (repository as? LocalChatRepository)?.deleteChatCheckpoint(conversationID: conversationID)
    }

    func summaryAnchor(in conversation: Conversation, visible: [Message]) -> UUID? {
        guard !isVeraThread(conversation.id), let checkpoint = chatCheckpoint(conversation.id),
              let last = conversation.messages.firstIndex(where: { $0.id == checkpoint.lastMessageID }) else { return nil }
        let shown = Set(visible.map(\.id))
        return conversation.messages[...last].last { shown.contains($0.id) }?.id
    }

    func summarizedRequest(_ messages: [Message], conversationID: String) -> (messages: [Message], summary: String?) {
        let cleared = NativeChatCompactor.clearing(messages, through: chatClearedResults[conversationID])
        guard let checkpoint = chatCheckpoint(conversationID) else { return (cleared, nil) }
        guard let tail = NativeChatCompactor.tail(after: checkpoint, in: cleared) else {
            dropChatCheckpoint(conversationID)
            return (cleared, nil)
        }
        return (tail, NativeChatKeptState.joined(summary: requestSummary(checkpoint), kept: keptChatState(through: checkpoint.lastMessageID, conversationID: conversationID)))
    }

    @discardableResult
    func clearOldToolResults(_ messages: [Message], conversationID: String, inFlight: Int = 0) -> Bool {
        let keep = max(0, NativeChatCompactionPolicy.keptToolResults - inFlight)
        let held = NativeChatCompactor.results(messages)
        guard let through = NativeChatCompactor.clearThrough(messages, keep: keep),
              let new = held.firstIndex(of: through) else { return false }
        if let before = chatClearedResults[conversationID], let old = held.firstIndex(of: before), new <= old { return false }
        chatClearedResults[conversationID] = through
        chatBudgets[conversationID] = nil
        try? (repository as? LocalChatRepository)?.saveChatClearedResults(conversationID: conversationID, through: through)
        return true
    }

    func settledMessages(_ conversation: Conversation) -> [Message] {
        let local = repository as? LocalChatRepository
        let beside = (try? local?.database.read { db in
            try LocalChatRepository.withoutOpenRunProgress(conversation.messages, in: conversation.id, db: db)
        }) ?? conversation.messages
        return NativeTurnHistoryMessage.snapshot(beside, current: Message(role: .user, text: "")).dropLast().map(\.message)
    }

    func compactFromComposer(_ text: String) -> Bool {
        guard let id = selectedID, !isVeraThread(id), attachments.isEmpty,
              let keep = NativeChatCompactor.keepWords(text) else { return false }
        compactChat(id, keep: keep)
        return true
    }

    @discardableResult
    func compactChat(_ id: String, keep: String?, decision: NativeChatCompactionPolicy.Decision? = nil) -> Task<Void, Never>? {
        guard !isVeraThread(id) || decision != nil, !compactingChats.contains(id),
              let conversation = conversations.first(where: { $0.id == id }) else { return nil }
        let asked = decision == nil
        if asked { compactionFailures.remove(id) }
        let settled = NativeChatCompactor.clearing(settledMessages(conversation), through: chatClearedResults[id])
        let held = chatCheckpoint(id)
        guard let plan = NativeChatCompactor.plan(messages: settled, after: held, keepTurns: decision?.keepTurns ?? 0,
                                                  keepBytes: decision?.keepBytes) else { return nil }
        guard let local = repository as? LocalChatRepository, let model = compactionModel() else {
            if asked { compactionFailures.insert(id) }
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
                if asked { self.compactionFailures.insert(id) }
                return
            }
            let checkpoint = NativeChatCheckpoint(conversationID: id, lastMessageID: plan.last, summary: summary, createdAt: Date())
            do {
                try local.saveChatCheckpoint(checkpoint)
                self.chatCheckpoints[id] = checkpoint
            } catch {
                if asked { self.compactionFailures.insert(id) }
            }
        }
    }

    func compactBeforeSend(turn: NativeConversationTurn, history: [NativeChatMessage],
                           measure: @Sendable ([NativeChatMessage]) -> NativeChatBudget) async throws -> [NativeChatMessage]? {
        let id = turn.conversationID
        let quiet = isVeraThread(id)
        guard let context = compactionContexts[turn.id],
              let asked = context.build(context.messages).last, asked.role == "user" || quiet,
              let current = history.lastIndex(where: { $0.role == asked.role && $0.content == asked.content }) else { return nil }
        let replying = current < history.count - 1
        func decision(_ messages: [NativeChatMessage]) -> NativeChatCompactionPolicy.Decision? {
            let budget = measure(messages)
            return compactionPolicy.decide(.init(used: budget.used, compactRoom: compactRoom(budget, conversationID: id), room: budget.room, replying: replying))
        }
        func rebuilt() -> [NativeChatMessage] {
            let request = summarizedRequest(context.messages, conversationID: id)
            var result = history.first.flatMap { $0.role == "system" ? [$0] : nil } ?? []
            if let summary = request.summary { result.append(NativeChatCompactor.summaryMessage(summary)) }
            return result + context.build(request.messages) + history[(current + 1)...]
        }
        let carried = summarizedRequest(context.messages, conversationID: id).summary.map { held in
            history.contains { $0.content == NativeChatCompactor.summaryMessage(held).content }
        } ?? true
        var changed: [NativeChatMessage]? = carried ? nil : rebuilt()
        guard decision(changed ?? history) != nil else { return changed }
        let inFlight = history[(current + 1)...].filter { $0.role == "tool" }.count
        if clearOldToolResults(context.messages, conversationID: id, inFlight: inFlight) { changed = rebuilt() }
        guard var wanted = decision(changed ?? history), let local = repository as? LocalChatRepository, let model = compactionModel() else { return changed }
        for pass in 0..<2 {
            let cleared = NativeChatCompactor.clearing(context.messages, through: chatClearedResults[id])
            let held = chatCheckpoint(id)
            guard let plan = NativeChatCompactor.plan(messages: cleared, after: held, keepTurns: wanted.keepTurns, keepBytes: wanted.keepBytes),
                  plan.summarized.reduce(0, { $0 + NativeChatCompactor.bytes($1) }) >= wanted.leastBytes else { return changed }
            let previous = NativeChatCompactor.tail(after: held, in: cleared) == nil ? nil : held?.summary
            if !quiet { setTurnStatus(NativeChatCompactor.working, turn: turn) }
            defer { if !quiet { setTurnStatus(nil, turn: turn) } }
            let summary: String
            do {
                summary = try await NativeChatCompactor.summarize(transport: model.transport, model: model.name, previous: previous,
                                                                  messages: plan.summarized, keep: nil)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return changed
            }
            try Task.checkCancellation()
            let checkpoint = NativeChatCheckpoint(conversationID: id, lastMessageID: plan.last, summary: summary, createdAt: Date())
            guard (try? local.saveChatCheckpoint(checkpoint)) != nil else { return changed }
            chatCheckpoints[id] = checkpoint
            let after = rebuilt()
            changed = after
            let budget = measure(after)
            guard pass == 0, wanted.keepTurns > 1, budget.over, let room = budget.room, budget.used - budget.earlier <= room else { break }
            wanted = NativeChatCompactionPolicy.Decision(keepTurns: 1, keepBytes: 0)
        }
        return changed
    }

    func settleChatWindow(_ config: NativeChatConfig, transport: (any NativeChatTransport)?) async {
        guard NativeModelContext.window(base: config.baseURL, model: config.model, ceiling: nil) == nil else { return }
        let lookup = Task { @MainActor in await NativeModelContext.shared.prepare(config, transport: transport) }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await lookup.value }
            group.addTask { try? await Task.sleep(for: .seconds(NativeResourcePolicy.contextLookupSeconds)) }
            await group.next()
            group.cancelAll()
        }
    }

    func noteChatBudget(_ budget: NativeChatBudget, conversationID: String) {
        guard !isVeraThread(conversationID) else {
            lastChatBudgets[conversationID] = budget.choosing(nil)
            return
        }
        let budget = budget.choosing(compactAt)
        lastChatBudgets[conversationID] = budget
        chatBudgets[conversationID] = budget
        chatBudgetTimes[conversationID] = Date()
    }

    func chatIsBusy(_ id: String) -> Bool {
        guard let conversation = conversations.first(where: { $0.id == id }) else { return true }
        if compactingChats.contains(id) { return true }
        if conversationTurns.contains(where: { $0.conversationID == id && ($0.state == .pending || $0.state == .running) }) { return true }
        if conversation.messages.contains(where: { $0.state == .streaming || turnConfirmations[$0.id] != nil }) { return true }
        return nativeTaskReferences.contains { $0.origin.conversationID == id && OngoingWork.item($0).isOngoing }
    }

    func compactIdleChats(now: Date = Date()) {
        for (id, budget) in lastChatBudgets {
            guard !chatIsBusy(id), let conversation = conversations.first(where: { $0.id == id }) else { continue }
            let point = compactRoom(budget, conversationID: id)
            let answer = conversation.messages.last.flatMap { $0.role == .assistant ? $0.text.utf8.count : nil } ?? 0
            guard let decision = compactionPolicy.decide(.init(used: budget.used + answer, compactRoom: point, room: budget.room,
                                                               idleSeconds: now.timeIntervalSince(conversation.updatedAt))) else { continue }
            lastChatBudgets[id] = nil
            let settled = settledMessages(conversation)
            func size() -> Int {
                NativeChatCompactor.clearing(settled, through: chatClearedResults[id]).reduce(0) { $0 + NativeChatCompactor.bytes($1) }
            }
            let before = size()
            guard clearOldToolResults(settled, conversationID: id) else {
                compactChat(id, keep: nil, decision: decision)
                continue
            }
            let freed = max(0, before - size())
            guard let still = compactionPolicy.decide(.init(used: budget.used + answer - freed, compactRoom: point, room: budget.room,
                                                            idleSeconds: now.timeIntervalSince(conversation.updatedAt))) else { continue }
            compactChat(id, keep: nil, decision: still)
        }
    }

    func startChatIdleLoop() {
        chatIdleLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self else { return }
                self.compactIdleChats()
            }
        }
    }

    func summaryStatus(_ conversationID: String) -> (text: String, working: Bool)? {
        guard !isVeraThread(conversationID) else { return nil }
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
