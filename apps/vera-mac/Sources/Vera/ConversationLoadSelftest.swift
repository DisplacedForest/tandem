import AppKit
import SwiftUI

final class ConversationLoadFlakyRepository: ChatRepository, @unchecked Sendable {
    private let base: LocalChatRepository
    private let lock = NSLock()
    private var failures: Int

    init(_ base: LocalChatRepository, failures: Int) {
        self.base = base
        self.failures = failures
    }

    func listConversations() throws -> [Conversation] { try base.listConversations() }
    func messages(conversationID: String) throws -> [Message] {
        let failing = lock.withLock { () -> Bool in
            guard failures > 0 else { return false }
            failures -= 1
            return true
        }
        if failing { throw NativeToolError.failed("Synthetic load failure") }
        return try base.messages(conversationID: conversationID)
    }
    func recentMessages(conversationID: String, limit: Int) throws -> [Message] { try base.recentMessages(conversationID: conversationID, limit: limit) }
    func saveConversation(_ conversation: Conversation) throws { try base.saveConversation(conversation) }
    func saveMessage(_ message: Message, conversationID: String, ordinal: Int) throws { try base.saveMessage(message, conversationID: conversationID, ordinal: ordinal) }
    func deleteConversation(_ id: String) throws { try base.deleteConversation(id) }
    func conversation(originType: String, originID: String) throws -> Conversation? { try base.conversation(originType: originType, originID: originID) }
    func createOriginConversation(_ conversation: Conversation, seed: Message) throws { try base.createOriginConversation(conversation, seed: seed) }
    func referencedAttachmentFileNames() throws -> Set<String> { try base.referencedAttachmentFileNames() }
}

@MainActor
enum ConversationLoadSelftest {
    static let require = NativeTaskFixture.require

    static func run() async throws {
        try await deliveryIntoEmptySelection()
        try await revealFromUnloaded()
        try await documentEntryOpensIt()
        try await staleAndLateReveals()
        try await goLandsOnItsResult(companion: false)
        try await goLandsOnItsResult(companion: true)
        try await goLandsOnItsResult(companion: false, fromCompanion: true)
        try highlightShows()
        try await failedLoadShowsNextTime()
        try await returnSendsAfterTheKeyPress()
        print("  conversation load OK (a delivery into a selected empty conversation loads every stored message, the finished entry reveals its result, pressing a finished document entry through accessibility presents the document its card opens, pressing one with no document outlines its result, the document opens in the window that was pressed, Go in All work lands on a far-back result and outlines it in an ordinary chat, in the companion's conversation and coming from it, an earlier reveal is cancelled either way round, a conversation that loads late still opens it, leaving drops it, the highlight shows over a result card, a failed load shows next time, Return sends after the key press)")
    }

    static func store(_ repository: any ChatRepository) async -> ChatStore {
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: NativePreferenceStubTransport(classifierReply: "{}"),
                              repository: repository, nativeTaskClient: .live, nativeSearchAvailable: { false }, artifactPersistenceEnabled: false)
        await store.connect()
        store.stopNativeTaskRecovery()
        return store
    }

    static func deliveryIntoEmptySelection() async throws {
        let repository = try NativeTaskDeliverySelftest.memoryRepository()
        let work = try NativeTaskDeliverySelftest.work(repository)
        _ = try NativeTaskDeliverySelftest.save(repository, work, try NativeTaskDeliverySelftest.research(work))
        let store = await store(repository)
        let id = work.conversationID
        func shown() -> [Message] { store.conversations.first { $0.id == id }?.messages ?? [] }
        try require(shown().isEmpty, "The conversation starts unloaded")
        store.selectedID = id
        _ = try repository.deliverTaskMessages(id: work.reference.id)
        _ = store.reconcileDeliveredMessages()
        let stored = try repository.messages(conversationID: id)
        try require(stored.count >= 2 && shown().map(\.id) == stored.map(\.id),
                    "A delivery into a selected conversation with an empty list shows every stored message: \(shown().count) of \(stored.count)")
        store.select(id)
        try require(shown().map(\.id) == stored.map(\.id), "Selecting it again keeps every stored message")
    }

    static func revealFromUnloaded() async throws {
        let repository = try NativeTaskDeliverySelftest.memoryRepository()
        let work = try NativeTaskDeliverySelftest.work(repository)
        _ = try NativeTaskDeliverySelftest.save(repository, work, try NativeTaskDeliverySelftest.research(work))
        _ = try repository.deliverTaskMessages(id: work.reference.id)
        let store = await store(repository)
        let id = work.conversationID
        func shown() -> [Message] { store.conversations.first { $0.id == id }?.messages ?? [] }
        store.selectedID = nil
        store.refreshNativeTaskDeliveries()
        try require(shown().isEmpty, "The conversation with the finished result starts unloaded")
        guard let delivered = store.deliveredMessageID(for: work.reference.id) else { throw NativeTaskFixture.Failure.assertion("The result was delivered") }
        store.revealOngoingWork(work.reference)
        let stored = try repository.messages(conversationID: id)
        try require(store.selectedID == id && store.pendingHighlightMessageID == delivered && shown().contains { $0.id == delivered }
                    && shown().map(\.id) == stored.map(\.id),
                    "Clicking the finished entry loads the whole transcript and points at its result: \(shown().count) of \(stored.count)")
    }

    static func artifact(_ message: Message?) -> NativeResearchArtifact? {
        message?.displayBlocks.lazy.compactMap { block -> NativeResearchArtifact? in
            if case .artifact(let artifact) = block { return artifact }
            return nil
        }.first
    }

    static func children(_ node: AnyObject) -> [AnyObject] {
        ((node.accessibilityChildren?() ?? []) as [Any]).map { $0 as AnyObject }
    }

    static func element(in root: AnyObject, depth: Int = 0, where matches: (AnyObject) -> Bool) -> AnyObject? {
        guard depth < 80 else { return nil }
        if matches(root) { return root }
        for child in children(root) {
            if let found = element(in: child, depth: depth + 1, where: matches) { return found }
        }
        return nil
    }

    static func texts(in root: AnyObject, depth: Int = 0) -> [String] {
        guard depth < 80 else { return [] }
        var found: [String] = []
        if let label = root.accessibilityLabel?(), !label.isEmpty { found.append(label) }
        if let object = root as? NSObject, object.responds(to: NSSelectorFromString("accessibilityValue")),
           let value = object.perform(NSSelectorFromString("accessibilityValue"))?.takeUnretainedValue() as? String, !value.isEmpty {
            found.append(value)
        }
        for child in children(root) { found += texts(in: child, depth: depth + 1) }
        return found
    }

    static func labels(in root: AnyObject, depth: Int = 0) -> [String] {
        guard depth < 80 else { return [] }
        var found: [String] = []
        if let label = root.accessibilityLabel?(), !label.isEmpty { found.append(label) }
        for child in children(root) { found += labels(in: child, depth: depth + 1) }
        return found
    }

    @MainActor
    final class OpenedDocument {
        var value: NativeResearchArtifact?
    }

    static func picture(_ view: NSView) throws -> NSBitmapImageRep {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw NativeTaskFixture.Failure.assertion("The window draws") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    static func outlined(_ before: NSBitmapImageRep, _ after: NSBitmapImageRep, width: Int) -> Int {
        guard let accent = NSColor(Theme.accent).usingColorSpace(.deviceRGB) else { return 0 }
        var count = 0
        for x in 0..<min(width, after.pixelsWide) {
            for y in 0..<after.pixelsHigh {
                guard let was = before.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), let now = after.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let moved = max(abs(was.redComponent - now.redComponent), abs(was.greenComponent - now.greenComponent), abs(was.blueComponent - now.blueComponent))
                let near = max(abs(accent.redComponent - now.redComponent), abs(accent.greenComponent - now.greenComponent), abs(accent.blueComponent - now.blueComponent))
                if moved > 0.15 && near < 0.2 { count += 1 }
            }
        }
        return count
    }

    static func documentEntryOpensIt() async throws {
        let repository = try NativeTaskDeliverySelftest.memoryRepository()
        let work = try NativeTaskDeliverySelftest.work(repository, workerType: "document", title: "Winter reading plan")
        let finished = try NativeTaskDeliverySelftest.snapshot(work.reference, remote: work.remote, state: "completed",
            result: ["kind": "document_report", "query": work.reference.request.objective, "report": "# Winter reading plan\n\nWeek one.", "sources": []])
        _ = try NativeTaskDeliverySelftest.save(repository, work, finished)
        _ = try repository.deliverTaskMessages(id: work.reference.id)
        let id = work.conversationID
        let research = try NativeTaskDeliverySelftest.work(repository, conversationID: id)
        _ = try NativeTaskDeliverySelftest.save(repository, research, try NativeTaskDeliverySelftest.research(research))
        _ = try repository.deliverTaskMessages(id: research.reference.id)
        let store = await store(repository)
        store.select(id)
        store.refreshNativeTaskDeliveries()
        guard let delivered = store.deliveredMessageID(for: work.reference.id), let plain = store.deliveredMessageID(for: research.reference.id),
              let card = artifact(try repository.messages(conversationID: id).first(where: { $0.id == delivered })) else {
            throw NativeTaskFixture.Failure.assertion("The document was delivered with its Open document row")
        }
        let config = ConfigStore(writeConfiguration: { _ in })
        _ = NSApplication.shared.perform(Selector(("accessibilitySetValue:forAttribute:")), with: NSNumber(value: true), with: "AXManualAccessibility")
        _ = NSApplication.shared.perform(Selector(("accessibilitySetValue:forAttribute:")), with: NSNumber(value: true), with: "AXEnhancedUserInterface")
        func pane() -> (NSHostingView<AnyView>, NSWindow, OpenedDocument) {
            let opened = OpenedDocument()
            let token = UUID()
            let root = HStack(spacing: 0) {
                ChatPane().frame(width: 640)
                OngoingWorkPanel(conversationID: store.selectedID, onSelect: { store.revealOngoingWork($0, from: token) }).frame(width: OngoingWorkMetrics.panelWidth)
            }
            .environment(\.revealPane, token)
            .onPreferenceChange(OpenedWorkDocumentKey.self) { value in MainActor.assumeIsolated { opened.value = value } }
            .environmentObject(store).environmentObject(config)
            let hosting = NSHostingView(rootView: AnyView(root))
            hosting.frame = NSRect(x: 0, y: 0, width: 640 + OngoingWorkMetrics.panelWidth, height: 700)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            return (hosting, window, opened)
        }
        let (otherHosting, otherWindow, otherOpened) = pane()
        let (hosting, window, opened) = pane()
        try await Task.sleep(for: .milliseconds(600))
        func entry(_ prefix: String, in hosting: NSHostingView<AnyView>) throws -> AnyObject {
            guard let found = element(in: hosting, where: { $0.accessibilityLabel?()?.hasPrefix(prefix) == true && $0.accessibilityRole?() == .button
                && $0.accessibilityLabel?()?.hasSuffix(card.openTitle) != true }) else {
                throw NativeTaskFixture.Failure.assertion("The finished entry is a button accessibility can reach: \(prefix) in \(labels(in: hosting))")
            }
            return found
        }
        try require(opened.value == nil && !window.isVisible, "Nothing is open before a press, and no window is shown")

        let usual = (delay: TranscriptRevealTiming.delay, hold: TranscriptRevealTiming.hold)
        TranscriptRevealTiming.delay = .seconds(4)
        TranscriptRevealTiming.hold = .seconds(12)
        defer { (TranscriptRevealTiming.delay, TranscriptRevealTiming.hold) = usual }
        func pressBoth(_ prefix: String) async throws {
            let started = ContinuousClock.now
            try require(try entry(prefix, in: otherHosting).accessibilityPerformPress?() == true, "The other window's entry accepts a press: \(prefix)")
            try await Task.sleep(for: .milliseconds(30))
            try require(try entry(prefix, in: hosting).accessibilityPerformPress?() == true, "The finished entry accepts an accessibility press: \(prefix)")
            try require(started.duration(to: .now) < TranscriptRevealTiming.delay, "The second press lands before the first one is due: \(started.duration(to: .now))")
        }
        let before = try picture(hosting)
        let otherBefore = try picture(otherHosting)
        try await pressBoth("Quiet reading spaces, ")
        for _ in 0..<600 where store.pendingHighlightMessageID != nil { try await Task.sleep(for: .milliseconds(20)) }
        var lit = 0
        for _ in 0..<10 where lit <= 200 {
            try await Task.sleep(for: .milliseconds(50))
            lit = outlined(before, try picture(hosting), width: 640)
        }
        try require(lit > 200, "Pressing a finished entry with no document outlines its result in the transcript: \(lit) outline pixels")
        let elsewhere = outlined(otherBefore, try picture(otherHosting), width: 640)
        try require(elsewhere == 0, "When the same entry is pressed in two windows one straight after the other, only the last one pressed is outlined: \(elsewhere)")
        try require(opened.value == nil && store.pendingHighlightMessageID == nil && store.selectedID == id, "It opens no document and stays in its conversation")
        _ = plain

        try await pressBoth("Winter reading plan, ")
        for _ in 0..<600 where opened.value == nil { try await Task.sleep(for: .milliseconds(20)) }
        try require(opened.value == card, "Pressing the finished document entry presents exactly the document its Open document row opens: \(String(describing: opened.value?.title))")
        try await Task.sleep(for: .milliseconds(300))
        try require(store.openWorkDocument?.artifact == card, "The finished entry opens its document beside the chat")
        let owner = store.openWorkDocument?.pane
        try require(owner != nil && store.shownWorkDocument(in: owner)?.finished == true && store.shownWorkDocument(in: UUID()) == nil,
                    "The document shows in the window that was pressed and in no other")
        try require(otherOpened.value == nil, "Pressed in two windows one straight after the other, the document opens only in the last one pressed")
        try require(try entry("Winter reading plan, ", in: otherHosting).accessibilityPerformPress?() == true, "The other window's entry accepts a press")
        for _ in 0..<600 where otherOpened.value == nil { try await Task.sleep(for: .milliseconds(20)) }
        try require(otherOpened.value == card, "A press in the other window opens the document there")
        try require(!window.isVisible && !otherWindow.isVisible, "The test never shows a window")
    }

    static let goReport = "Paint pens last longest on plastic trays [1]. Wooden stakes fade within a season [2]. Printed tape peels when wet [3]."

    struct GoHost: View {
        @EnvironmentObject var store: ChatStore
        let token: UUID

        var body: some View {
            HStack(spacing: 0) {
                Group {
                    if store.section == .vera {
                        CompanionProfileLayout(state: .constant(CompanionProfileState(launchedAt: Date()))) { ChatPane(companion: true) }
                    } else {
                        VStack(spacing: 0) {
                            ConversationTopBar(conversation: store.selected)
                            ChatPane(companion: false)
                        }
                    }
                }
                .frame(width: 640)
                OngoingWorkAllSheet(onGo: { store.revealOngoingWork($0, from: token) }).frame(width: 480)
            }
            .environment(\.revealPane, token)
        }
    }

    static func goLandsOnItsResult(companion: Bool, fromCompanion: Bool = false) async throws {
        let repository = try NativeTaskDeliverySelftest.memoryRepository()
        let target = UUID().uuidString
        if fromCompanion {
            try repository.saveConversation(Conversation(id: UUID().uuidString, title: "Companion", messages: [], updatedAt: Date(),
                                                         originType: ChatStore.veraThreadOriginType, originID: ChatStore.veraThreadOriginID))
        }
        if companion {
            try repository.saveConversation(Conversation(id: target, title: "Companion", messages: [], updatedAt: Date(),
                                                         originType: ChatStore.veraThreadOriginType, originID: ChatStore.veraThreadOriginID))
        }
        for turn in 0..<40 {
            _ = try NativeTaskDeliverySelftest.origin(repository, request: "Earlier question number \(turn) about the library and the weather.",
                                                      conversationID: target)
        }
        let work = try NativeTaskDeliverySelftest.work(repository, title: "Seed tray labels", conversationID: target)
        _ = try NativeTaskDeliverySelftest.save(repository, work, try NativeTaskDeliverySelftest.research(work, report: goReport))
        _ = try repository.deliverTaskMessages(id: work.reference.id)
        for turn in 0..<12 {
            _ = try NativeTaskDeliverySelftest.origin(repository, request: "Later question number \(turn).", conversationID: target)
        }
        let elsewhere = try NativeTaskDeliverySelftest.origin(repository, request: "Write the garden walkthrough checklist.").conversationID
        let store = await store(repository)
        store.ensureVeraThread()
        store.reloadNativeTaskReferences()
        store.refreshNativeTaskDeliveries()
        if fromCompanion {
            store.openVeraThread()
            store.section = .vera
        } else {
            store.select(elsewhere)
            store.section = .chat
        }
        let kind = (companion ? "the companion's conversation" : "an ordinary chat") + (fromCompanion ? ", from the companion's conversation" : "")
        try require((fromCompanion ? store.selectedID == store.veraThreadID : store.selectedID == elsewhere) && (store.conversations.first { $0.id == target }?.messages.isEmpty ?? true),
                    "Go starts from another chat, with \(kind) not loaded")
        let config = ConfigStore(writeConfiguration: { _ in })
        _ = NSApplication.shared.perform(Selector(("accessibilitySetValue:forAttribute:")), with: NSNumber(value: true), with: "AXManualAccessibility")
        _ = NSApplication.shared.perform(Selector(("accessibilitySetValue:forAttribute:")), with: NSNumber(value: true), with: "AXEnhancedUserInterface")
        let hosting = NSHostingView(rootView: AnyView(GoHost(token: UUID()).environmentObject(store).environmentObject(config)))
        hosting.frame = NSRect(x: 0, y: 0, width: 1120, height: 700)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(600))
        guard let go = element(in: hosting, where: { $0.accessibilityLabel?() == "Go to Seed tray labels" && $0.accessibilityRole?() == .button }) else {
            throw NativeTaskFixture.Failure.assertion("All work offers Go for the finished result in \(kind): \(labels(in: hosting).suffix(12))")
        }
        let outlineHold = Duration.seconds(12)
        let previousHold = TranscriptRevealTiming.hold
        TranscriptRevealTiming.hold = outlineHold
        defer { TranscriptRevealTiming.hold = previousHold }
        let pressed = ContinuousClock.now
        try require(go.accessibilityPerformPress?() == true && !window.isVisible, "Go accepts a press through accessibility, and no window is shown")
        var landed = false
        for _ in 0..<150 where !landed {
            try await Task.sleep(for: .milliseconds(20))
            landed = store.pendingHighlightMessageID == nil && texts(in: hosting).contains { $0.contains("Paint pens last longest") }
        }
        try require(store.selectedID == target && (companion ? store.section == .vera : store.section == .chat),
                    "Go switches to \(kind)")
        try require(landed, "Go in \(kind) scrolls to the result, however far back it is: \(texts(in: hosting).filter { $0.contains("question number") }.prefix(3))")
        let fadeDeadline = ContinuousClock.now + outlineHold + .milliseconds(2800)
        let place = { () -> NSRect? in
            element(in: hosting, where: { node in texts(in: node, depth: 79).contains { $0.contains("Paint pens last longest") } })?.accessibilityFrame?()
        }
        var rested: NSRect?
        var last = place()
        for _ in 0..<40 where rested == nil {
            try await Task.sleep(for: .milliseconds(50))
            let now = place()
            if let now, now == last { rested = now }
            last = now
        }
        guard let rested else { throw NativeTaskFixture.Failure.assertion("Go in \(kind) comes to rest on the result") }
        let lit = try picture(hosting)
        try require(pressed.duration(to: .now) < outlineHold,
                    "The first picture of Go in \(kind) is taken while the outline is still held: \(pressed.duration(to: .now))")
        try await Task.sleep(until: fadeDeadline, clock: .continuous)
        var faded = try picture(hosting)
        var outlinePixels = outlined(faded, lit, width: 640)
        for _ in 0..<10 where outlinePixels <= 200 {
            try await Task.sleep(for: .milliseconds(500))
            faded = try picture(hosting)
            outlinePixels = outlined(faded, lit, width: 640)
        }
        let after = place()
        let stayed = after.map { abs($0.minX - rested.minX) <= 1 && abs($0.minY - rested.minY) <= 1 && abs($0.width - rested.width) <= 1 && abs($0.height - rested.height) <= 1 } ?? false
        try require(stayed, "Go in \(kind) leaves the result where it landed: \(String(describing: after)) \(rested)")
        try require(outlinePixels > 200, "Go in \(kind) outlines the result it landed on, and the outline fades: \(outlinePixels)")
        window.contentView = nil
    }

    static func staleAndLateReveals() async throws {
        let base = try NativeTaskDeliverySelftest.memoryRepository()
        let work = try NativeTaskDeliverySelftest.work(base, workerType: "document", title: "Winter reading plan")
        let finished = try NativeTaskDeliverySelftest.snapshot(work.reference, remote: work.remote, state: "completed",
            result: ["kind": "document_report", "query": work.reference.request.objective, "report": "# Winter reading plan\n\nWeek one.", "sources": []])
        _ = try NativeTaskDeliverySelftest.save(base, work, finished)
        _ = try base.deliverTaskMessages(id: work.reference.id)
        let other = try NativeTaskDeliverySelftest.work(base)
        let store = await store(base)
        let id = work.conversationID
        func shown() -> [Message] { store.conversations.first { $0.id == id }?.messages ?? [] }
        store.selectedID = id
        store.section = .chat
        store.refreshNativeTaskDeliveries()
        guard let delivered = store.deliveredMessageID(for: work.reference.id) else { throw NativeTaskFixture.Failure.assertion("The document was delivered") }

        store.pendingTaskReveal = other.reference.id.uuidString
        let earlier = store.taskRevealGeneration
        store.revealOngoingWork(work.reference)
        try require(store.pendingTaskReveal == nil && store.taskRevealGeneration != earlier, "Choosing a finished entry cancels an earlier reveal that hasn't opened yet")
        try require(shown().isEmpty && store.pendingHighlightMessageID == delivered && store.takePendingDocument(delivered, in: shown()) == nil,
                    "While the selected conversation hasn't loaded its messages, the result is still wanted")
        store.showUnloadedConversation(id)
        try require(shown().contains { $0.id == delivered } && store.takePendingDocument(delivered, in: shown()) == artifact(shown().first { $0.id == delivered }),
                    "Once the conversation loads, the document the entry asked for is opened")
        try require(store.takePendingDocument(delivered, in: shown()) == nil, "It opens once")

        store.revealOngoingWork(work.reference)
        store.select(other.conversationID)
        store.select(id)
        try require(store.takePendingDocument(delivered, in: shown()) == nil, "Leaving the conversation before the document opens drops the request")
        store.revealOngoingWork(work.reference)
        store.highlightedTaskID = "earlier"
        store.revealOngoingWork(other.reference)
        try require(store.pendingHighlightMessageID == nil && store.selectedID == other.conversationID && store.pendingTaskReveal == other.reference.id.uuidString,
                    "Choosing work that has no result yet drops the document an earlier press asked for")
        store.select(id)
        try require(store.takePendingDocument(delivered, in: shown()) == nil, "That earlier document never opens")
        store.highlightedTaskID = "earlier"
        let pane = UUID()
        store.revealOngoingWork(work.reference, from: pane)
        try require(store.highlightedTaskID == nil, "Choosing a result clears the outline left by an earlier reveal")
        try require(store.revealBelongs(to: pane) && !store.revealBelongs(to: UUID()) && !store.revealBelongs(to: nil), "A reveal belongs to the window it was asked from")
        let asked = store.revealRequest
        store.releaseReveal(from: UUID())
        try require(!store.revealBelongs(to: nil) && store.revealRequest == asked, "A different window going away leaves the reveal with its owner")
        store.releaseReveal(from: pane)
        try require(store.revealBelongs(to: UUID()) && store.revealRequest != asked && store.pendingHighlightMessageID == delivered,
                    "When the window that asked goes away, the reveal is handed to whichever window can show it")
        store.revealOngoingWork(work.reference, from: pane)
        let again = store.revealRequest
        store.revealOngoingWork(work.reference, from: UUID())
        try require(store.revealRequest != again && !store.revealBelongs(to: pane), "Asking again for the same result from another window is a new request owned by that window")
        store.clearPendingHighlight(delivered)
        try require(store.revealBelongs(to: UUID()), "Once it's shown, nothing is owned")
        store.revealOngoingWork(work.reference)
        store.pendingHighlightMessageID = UUID()
        store.pendingHighlightMessageID = delivered
        try require(store.takePendingDocument(delivered, in: shown()) == nil, "A highlight asked for by something else never opens a document")
    }

    static func highlightShows() throws {
        func pixels(_ active: Bool) throws -> NSBitmapImageRep {
            let view = ConversationResultRow(title: "Winter reading plan", action: "Open document")
                .modifier(TranscriptHighlight(active: active)).padding(16).frame(width: 420).background(Theme.conversationBackground)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            guard let image = renderer.cgImage else { throw NativeTaskFixture.Failure.assertion("The highlighted row draws") }
            return NSBitmapImageRep(cgImage: image)
        }
        let off = try pixels(false)
        let on = try pixels(true)
        try require(off.pixelsWide == on.pixelsWide && off.pixelsHigh == on.pixelsHigh, "Both renders are the same size")
        var strongest: CGFloat = 0
        var changed = 0
        for x in 0..<on.pixelsWide {
            for y in 0..<on.pixelsHigh {
                guard let a = off.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), let b = on.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let delta = max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent), abs(a.blueComponent - b.blueComponent))
                strongest = max(strongest, delta)
                if delta > 0.2 { changed += 1 }
            }
        }
        try require(strongest > 0.3 && changed > on.pixelsWide * 2,
                    "The highlight on a result card is plainly visible: strongest change \(strongest), \(changed) strongly changed pixels")
    }

    static func failedLoadShowsNextTime() async throws {
        let base = try NativeTaskDeliverySelftest.memoryRepository()
        let work = try NativeTaskDeliverySelftest.work(base)
        _ = try NativeTaskDeliverySelftest.save(base, work, try NativeTaskDeliverySelftest.research(work))
        let repository = ConversationLoadFlakyRepository(base, failures: 1)
        let store = await store(repository)
        let id = work.conversationID
        func shown() -> Int { store.conversations.first { $0.id == id }?.messages.count ?? -1 }
        store.select(id)
        try require(shown() == 0, "The first load fails and leaves the list empty")
        store.showUnloadedConversation("not-this-one")
        try require(shown() == 0, "Showing another conversation leaves this one alone")
        store.showUnloadedConversation(id)
        try require(shown() == (try base.messages(conversationID: id).count) && shown() > 0, "The empty view that's showing loads its messages again")
    }

    static func returnSendsAfterTheKeyPress() async throws {
        var sent = 0
        ComposerReturn.send { sent += 1 }
        try require(sent == 0, "Return sends nothing during the key press itself")
        for _ in 0..<50 where sent == 0 { await Task.yield(); try await Task.sleep(for: .milliseconds(5)) }
        try require(sent == 1, "Return sends once, right after the key press")
        var selected: String? = "first"
        var held = 0
        ComposerReturn.send(to: "first", current: { selected }) { held += 1 }
        selected = "second"
        for _ in 0..<20 { await Task.yield(); try await Task.sleep(for: .milliseconds(5)) }
        try require(held == 0, "A send for a conversation that's no longer selected doesn't go into another one")
        ComposerReturn.send(to: "second", current: { selected }) { held += 1 }
        for _ in 0..<50 where held == 0 { await Task.yield(); try await Task.sleep(for: .milliseconds(5)) }
        try require(held == 1, "A send for the selected conversation goes through")
    }
}
