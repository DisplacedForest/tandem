import Foundation

@MainActor
enum ChatContextSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Context panel: " + message) }
    }

    static func run() throws {
        try numbers()
        try thresholds()
        try unknown()
        try choices()
        try chats()
        try setting()
    }

    static func numbers() throws {
        let made = ChatContextShot.budget("context-panel-half")
        let reading = ChatContextReading(made.budget, chosen: nil)
        let used = made.budget.used / 3
        try require(reading.usedTokens == used && reading.totalTokens == 32_768 && reading.percent == Int((Double(used) / 32_768 * 100).rounded()),
                    "used and total come straight from the budget of the request the chat would send")
        let own: Set<ChatContextReading.Kind> = [.messages, .results, .tools, .instructions, .rules]
        let parts = reading.rows.filter { own.contains($0.kind) }.reduce(0) { $0 + $1.tokens }
        try require(abs(parts - used) <= own.count, "the rows for what's in the request add up to the used figure: \(parts) of \(used)")
        let all = reading.rows.reduce(0) { $0 + $1.tokens }
        try require(abs(all - 32_768) <= reading.rows.count, "with what's kept for the reply and what's free, the rows fill the window: \(all)")
        try require(reading.rows.map(\.kind).prefix(5).map(\.name) == reading.rows.prefix(5).sorted { $0.tokens > $1.tokens }.map(\.kind.name)
                    && reading.rows.suffix(2).map(\.kind) == [.reply, .free], "largest first, then what's kept for the reply and what's free")
        let shown = reading.rows.filter { own.contains($0.kind) }.reduce(0) { $0 + $1.shown }
        try require(reading.shownUsed == shown && reading.usedLine.contains("About \(shown.formatted(.number.grouping(.automatic))) of"),
                    "the amounts shown on the rows add up exactly to the used amount shown in the header")
        let uneven = NativeChatBudget.measure([NativeChatMessage(role: "system", content: String(repeating: "a", count: 3_147)),
                                               NativeChatMessage(role: "user", content: String(repeating: "a", count: 18_147))], window: .reported(32_768), outputTokens: nil)
        let odd = ChatContextReading(uneven, chosen: nil)
        try require(odd.rows.prefix(2).map(\.shown) == [6_000, 1_000] && odd.usedLine.hasPrefix("About 7,000 of"), "rounding never makes the header disagree with its rows: \(odd.usedLine)")
        try require(reading.usedLine.hasPrefix("About ") && reading.usedLine.hasSuffix("of 32,768 tokens") && reading.percentLine?.hasSuffix("% used") == true,
                    "the header says about how much of the window is used: \(reading.usedLine)")
        let bare = NativeChatBudget.measure([NativeChatMessage(role: "user", content: String(repeating: "a", count: 3_000))], window: .reported(32_768), outputTokens: nil)
        try require(ChatContextReading(bare, chosen: nil).rows.map(\.kind) == [.messages, .reply, .free], "a row with nothing in it isn't shown")
        try require(ChatContextReading.amount(24_437) == "24,400" && ChatContextReading.amount(42) == "42" && ChatContextReading.share(0.004) == "Under 1%"
                    && ChatContextReading.share(0.417) == "42%", "amounts are rounded to the hundred and shares to the percent")
    }

    static func thresholds() throws {
        func reading(_ bytes: Int) -> ChatContextReading {
            ChatContextReading(NativeChatBudget.measure([NativeChatMessage(role: "user", content: String(repeating: "a", count: bytes))],
                                                        window: .reported(32_768), outputTokens: nil), chosen: nil)
        }
        try require(!reading(18_000).showsRing && reading(18_432).showsRing && reading(18_500).showsRing, "the ring appears once the chat is half way to its compaction point, not before")
        try require(!reading(33_000).soon && reading(33_178).soon && reading(36_000).soon, "Compacts soon appears within a tenth of the point, not before")
        try require(reading(80_000).fill == 1 && reading(18_432).ringLabel == "Conversation is 50 percent of the way to compacting", "the ring never overfills, and says where it is")
    }

    static func unknown() throws {
        let made = ChatContextShot.budget("context-panel-unknown")
        let reading = ChatContextReading(made.budget, chosen: nil)
        try require(reading.totalTokens == nil && reading.percent == nil && reading.percentLine == nil && reading.rows.allSatisfy { $0.share == nil }
                    && !reading.rows.contains { $0.kind == .free || $0.kind == .reply } && !reading.soon,
                    "with no window known there's no percent, no shares, nothing free and no reply reserve to show")
        try require(reading.usedLine.hasPrefix("About ") && reading.usedLine.hasSuffix("tokens used") && reading.showsRing, "what's used is still shown, and the panel can still be reached")
        let picked = ChatContextReading(made.budget.choosing(16_000), chosen: 16_000)
        try require(picked.soon && picked.chosen == 16_000 && picked.chosenLabel == "16,000", "a chosen point still applies with no window known")
    }

    static func choices() throws {
        let small = ChatContextReading(NativeChatBudget.measure([NativeChatMessage(role: "user", content: "Hi")], window: .reported(32_768), outputTokens: nil), chosen: nil)
        try require(small.choices.map(\.tokens) == [nil, 8_000, 16_000, 32_000] && small.choices[0].label == "Automatic (12,300)" && small.chosenLabel == "Automatic (12,300)",
                    "the choices never go past the window, and Automatic shows the number it resolves to: \(small.choices.map(\.label))")
        let large = NativeChatBudget.measure([NativeChatMessage(role: "user", content: "Hi")], window: .reported(131_072), outputTokens: nil)
        try require(ChatContextReading(large, chosen: nil).choices.map(\.tokens) == [nil, 8_000, 16_000, 32_000, 64_000, 128_000]
                    && ChatContextReading(large, chosen: nil).choices[0].label == "Automatic (24,000)", "a larger window offers more steps")
        try require(large.choosing(8_000).compactTokens == 8_000 && large.choosing(nil).compactTokens == 24_000 && large.choosing(500_000).compactTokens == 131_072
                    && ChatContextReading(large.choosing(8_000), chosen: 8_000).chosenLabel == "8,000", "choosing a point moves the budget's point, held to the window")
        let odd = ChatContextReading(large.choosing(24_000), chosen: 24_000)
        try require(odd.choices.map(\.tokens) == [nil, 8_000, 16_000, 24_000, 32_000, 64_000, 128_000], "a saved point that isn't one of the steps is still shown as chosen")
        let narrow = NativeChatBudget.measure([NativeChatMessage(role: "user", content: "Hi")], window: .reported(32_768), outputTokens: nil, compactAt: 64_000)
        let held = ChatContextReading(narrow, chosen: 64_000)
        try require(narrow.compactRoom == 73_728 && held.chosenLabel == "64,000 (24,576 with this model)" && held.fill == Double(narrow.used) / 73_728 && held.choices.map(\.tokens) == [nil, 8_000, 16_000, 32_000, 64_000],
                    "a saved point larger than this model's window is kept, and shown with the point that applies here: \(held.chosenLabel)")
        let tight = ChatContextReading(NativeChatBudget.measure([NativeChatMessage(role: "user", content: "Hi")], window: .reported(32_768), outputTokens: nil, compactAt: 32_000), chosen: 32_000)
        try require(tight.chosenLabel == "32,000 (24,576 with this model)" && ChatContextReading(large.choosing(16_000), chosen: 16_000).chosenLabel == "16,000",
                    "the point shown as applying is the one the ring fills to, and a choice that applies as it is shows no second number")
        let shown = [ChatContextReading.title, ChatContextReading.pickerTitle, ChatContextReading.pickerLine, ChatContextReading.soonLine, ChatContextReading.unknownLine]
            + ChatContextReading.Kind.allCases.map(\.name) + small.choices.map(\.label)
        try require(shown.allSatisfy { !$0.localizedCaseInsensitiveContains("vera") && !$0.contains("\u{2014}") && !$0.contains("_") }, "the panel's words are plain")
    }

    static func chats() throws {
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: nil)
        store.ensureVeraThread()
        let first = Conversation(id: "first", title: "First", messages: [], updatedAt: Date())
        let second = Conversation(id: "second", title: "Second", messages: [], updatedAt: Date())
        store.conversations += [first, second]
        let made = ChatContextShot.budget("context-panel-soon").budget
        store.noteChatBudget(made, conversationID: "first")
        store.selectedID = "first"
        try require(store.contextReading?.usedTokens == made.used / 3 && store.contextReading?.soon == true, "a chat shows its own latest measurement")
        store.selectedID = "second"
        try require(store.contextReading == nil, "switching chats never shows another chat's numbers")
        if let thread = store.veraThreadID {
            store.noteChatBudget(made, conversationID: thread)
            store.selectedID = thread
            try require(store.contextReading == nil && store.chatBudgets[thread] == nil, "the companion conversation gets no ring and no panel")
        }
        store.selectedID = "first"
        try require(made.earlier == made.history + made.results && made.results > 0 && made.used - made.earlier == made.system + made.rules + made.tools + made.latest,
                    "what a summary could still free counts tool results along with messages")
        let outputs = (0..<5).map { index -> Message in
            var reply = Message(role: .assistant, text: "Looked.")
            reply.toolActivities = [NativeToolActivity(id: "call-\(index)", toolID: "shelf", name: "shelf_lookup", title: "Look up a shelf", round: 1, request: "{}",
                                                       result: "Shelf \(index).", state: .succeeded, confirmationRequired: false)]
            return reply
        }
        try require(store.clearOldToolResults(outputs, conversationID: "first") && store.contextReading == nil,
                    "once old tool outputs are cleared the old measurement is no longer shown, with or without a summary after")
        store.noteChatBudget(made, conversationID: "first")
        store.chatCheckpoints["first"] = NativeChatCheckpoint(conversationID: "first", lastMessageID: UUID(), summary: "Earlier talk.", createdAt: Date().addingTimeInterval(5))
        try require(store.contextReading == nil, "once older messages are summarized the old measurement is no longer shown")
        store.chatCheckpoints["first"] = nil
        store.noteChatBudget(ChatContextShot.budget("context-panel-half").budget, conversationID: "first")
        store.compactAt = 64_000
        try require(store.contextReading?.chosen == 64_000, "a choice is carried into the reading")
        try require(store.contextReading?.soon == false && store.contextReading?.showsRing == false, "raising the point takes effect on the chat's reading at once")
        try require(store.chatBudgets["first"]?.compactTokens == 32_768 && store.lastChatBudgets["first"]?.compactTokens == 32_768,
                    "and on the measurement the idle check reads, so a chat never compacts against a point that was changed")
        store.noteChatBudget(made.choosing(8_000), conversationID: "first")
        try require(store.chatBudgets["first"]?.compactTokens == 32_768 && store.lastChatBudgets["first"]?.compactTokens == 32_768 && store.compactPoint.value == 64_000,
                    "a request already running when the point was changed can't put the old point back")
        let policy = NativeChatCompactionPolicy.standard
        try require(policy.decide(.init(used: 30_000, compactRoom: 24_000, room: nil)) != nil && policy.decide(.init(used: 20_000, compactRoom: 24_000, room: nil)) == nil
                    && policy.decide(.init(used: 30_000, compactRoom: nil, room: nil)) == nil,
                    "with no window known, a chosen point still triggers compaction, and nothing does without one")
    }

    static func setting() throws {
        var settings = NativeChatSettings.fresh
        try require(settings.compactAt == nil, "Compact at starts on Automatic")
        settings.compactAt = 16_000
        let raw = settings.merging(into: [:])
        try require(NativeChatSettings.load(from: raw).compactAt == 16_000, "a chosen point survives a restart")
        var object = raw["native_chat"] as? [String: Any] ?? [:]
        object["compactAt"] = -5
        try require(NativeChatSettings.load(from: ["native_chat": object]).compactAt == nil, "a saved point that makes no sense is Automatic")
        object.removeValue(forKey: "compactAt")
        try require(NativeChatSettings.load(from: ["native_chat": object]).compactAt == nil, "settings saved before this existed load as Automatic")
        let saved = ChatContextSavedBox()
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { saved.set($0) })
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: nil)
        config.setCompactAt(8_000, store: store)
        try require(store.compactAt == 8_000 && config.nativeSettings.compactAt == 8_000, "choosing a point applies to every chat at once")
        config.setCompactAt(nil, store: store)
        try require(store.compactAt == nil && config.nativeSettings.compactAt == nil, "and choosing Automatic clears it")
    }
}

final class ChatContextSavedBox: @unchecked Sendable {
    private let lock = NSLock()
    private var written = 0
    func set(_ value: Any) { lock.lock(); written += 1; lock.unlock() }
}
