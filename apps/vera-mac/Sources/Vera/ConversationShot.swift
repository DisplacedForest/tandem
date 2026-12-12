import AppKit
import SwiftUI

@MainActor
enum ConversationShot {
    static func render(view: String, to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        let size = NSSize(width: view.hasSuffix("narrow") ? 380 : view.hasSuffix("large") ? 1800 : 1000, height: 1000)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("conversation-shot-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let real = view.hasSuffix("written-out-call-document") ? startedDocument() : nil
        if view.hasSuffix("written-out-call-document") && real == nil { exit(1) }
        let store = real ?? ChatStore(nativeConfig: nil, nativeTransport: nil, repository: nil,
                                      attachmentStore: NativeAttachmentStore(directory: directory))
        if real == nil { store.newConversation() }
        let companion = view.contains("companion")
        var messages = [
            Message(role: .user, text: "Compare the two plans and explain the tradeoffs."),
            Message(role: .assistant, text: """
            The first plan is the best fit if you want to start this week.

            ## What changes

            Both plans cover the same work. The difference is how much preparation happens before the first session, and how much time you need afterward.

            | Plan | Preparation | Follow-up |
            | --- | --- | --- |
            | Start this week | Review the materials | Adjust after the first session |
            | Prepare first | Finish the full outline | Follow the agreed schedule |

            **Start with one session**, then review what worked before committing to the rest. Keep a short list of questions so the next session builds on what you learned.

            You can change the schedule without losing the notes or decisions from earlier sessions.
            """),
            Message(role: .user, text: "What should I prepare first?"),
            Message(role: .assistant, text: view.contains("streaming") ? "Gather the materials you already have, then" : "Gather the materials you already have and write down the main question you want to answer.", state: view.contains("streaming") ? .streaming : .complete)
        ]
        var confirmation: NativeToolConfirmationRequest?
        var confirmationMessageID: UUID?
        if view.contains("tools") {
            let activity = NativeToolActivity(id: "fixture-read", toolID: "mcp_fixture", name: "catalog__find_items",
                title: "Garden service: catalog__find_items", round: 1, request: "{\"area\":\"greenhouse\"}",
                result: "{\"level\":50}", state: .succeeded, confirmationRequired: false)
            var failed = activity
            failed.state = .failed
            failed.result = "{\"error\":\"The service isn't responding. Try again later.\"}"
            messages = [
                Message(role: .user, text: "Set the greenhouse lights to 50%."),
                Message(role: .assistant, text: "The greenhouse lights are at 50%.", toolActivities: [activity]),
                Message(role: .assistant, text: "", toolActivities: [activity]),
                Message(role: .user, text: "Return them to their earlier brightness."),
            ]
            var pending = activity
            pending.state = .pending
            pending.request = #"{"name":"garden__read_history","arguments":"{\"item_ids\":[\"greenhouse-lights\"],\"start_time\":\"2026-11-28T08:00:00\"}"}"#
            let message = Message(role: .assistant, text: "", toolActivities: [view.hasSuffix("failure") ? failed : pending])
            messages.append(message)
            if !view.hasSuffix("failure") && !view.hasSuffix("progress") {
                var request = NativeToolConfirmationRequest(activity: pending)
                request.subject = NativeCardSubject(action: .serviceChanges, toolID: pending.toolID, toolTitle: pending.title,
                    service: NativeServiceTool(tool: "Dispatch", service: "Garden service", detail: "Runs the requested operation."))
                confirmation = request
                confirmationMessageID = message.id
            }
        }
        if let real { messages = real.selected?.messages ?? [] }
        if view.contains("written-out"), real == nil {
            let fixture = NativeCallTranscriptSelftest.self
            let activity = NativeToolActivity(id: "notes-call", toolID: fixture.notesID, name: fixture.notesName, title: "Read the garden notes", round: 1,
                request: fixture.notesArguments, result: fixture.notesResult, state: .succeeded, confirmationRequired: false)
            let left = NativeCallTranscript.removed(fixture.written, turn: NativeCallTranscript.Turn(offered: [activity.name], activities: [activity]))
            messages = [
                Message(role: .user, text: "What do the garden notes say about the north bed?"),
                Message(role: .assistant, text: left.isEmpty ? fixture.plainAnswer : left, toolActivities: [activity]),
            ]
        }
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let hosting = NSHostingView(rootView: VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    ForEach(messages) { message in
                        MessageRow(message: message, pendingConfirmation: message.id == confirmationMessageID ? confirmation : nil,
                                   onToolDecision: { _, _ in }, companionThread: companion)
                    }
                }
                .padding(28)
                .frame(maxWidth: ConversationMetrics.columnWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            ComposerField().padding(24).frame(maxWidth: ConversationMetrics.columnWidth)
        }
            .environmentObject(store).environmentObject(config)
            .frame(width: size.width, height: size.height)
            .background(Theme.conversationBackground).environment(\.colorScheme, scheme))
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSApplication.shared.appearance
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { exit(1) }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
        do { try data.write(to: AppLocations.checkedOutput(path)); print("Rendered conversation") }
        catch { exit(1) }
    }

    static func startedDocument() -> ChatStore? {
        let made = CompanionTalkBox<ChatStore?>(nil)
        let finished = CompanionTalkBox(false)
        Task {
            do { made.value = try await documentTurn() } catch { print("The document turn didn't finish: \(error)") }
            finished.value = true
        }
        let limit = Date().addingTimeInterval(30)
        while !finished.value && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return made.value
    }

    static func documentTurn() async throws -> ChatStore {
        let fixture = NativeCallTranscriptSelftest.self
        let repository = try LocalChatRepository(inMemory: true)
        let engine = NativeTaskLocalEngine(database: repository.database, pollSeconds: 0.05, workers: { _ in
            ["document": NativeTaskWorker(timeoutSeconds: 60) { task in NativeTaskStepResult(checkpoint: task.checkpoint) }]
        })
        let call = NativeChatToolCall(id: "start-call", name: fixture.name, arguments: fixture.arguments)
        let transport = ScriptedNativeToolTransport(rounds: [[NativeChatStreamSnapshot(content: "", toolCalls: [call], finishReason: "tool_calls")],
                                                             fixture.pieces(fixture.observed),
                                                             [NativeChatStreamSnapshot(content: "I've started the reading list. I'll let you know when it's ready.", toolCalls: [], finishReason: "stop")]])
        let config = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        let store = ChatStore(veraAPI: VeraAPIClient(base: NativeTaskLocalEngine.identity.base), nativeConfig: config, nativeTransport: transport,
                              repository: repository, nativeEnabledToolIDs: [NativeWebTools.researchToolID], nativeTaskClient: engine.client,
                              nativeSearchAvailable: { false }, artifactPersistenceEnabled: false)
        guard let projection = store.repository as? any NativeTaskProjectionRepository, let handoff = store.nativeTaskService else {
            throw NativeTaskFixture.Failure.assertion("Work can be saved")
        }
        store.nativeTaskTracker = NativeTaskTracker(repository: projection, client: engine.client, service: handoff, transport: engine.transport,
            configuredBase: { NativeTaskLocalEngine.identity.base }, onUpdate: { [weak store] updates in store?.applyNativeTaskUpdates(updates) })
        store.startNativeTaskRecovery()
        defer { store.stopNativeTaskRecovery() }
        await store.connect()
        store.newConversation()
        try NativeTaskFixture.require(store.sendText("Write a document listing ten classic novels suitable for a library reading circle, with a concise line on why each one suits a group discussion.",
                                                     fromComposer: true), "The message sends")
        let reply = try await fixture.settled(store, replies: 1)
        try? await NativeSessionFixture.eventually("The work's card arrives") {
            store.selected?.messages.contains { message in message.displayBlocks.contains { if case .taskCard = $0 { true } else { false } } } == true
        }
        let saved = try repository.messages(conversationID: store.selectedID ?? "").last(where: { $0.role == .assistant })?.text ?? ""
        print("Card: \(store.selected?.messages.flatMap(\.displayBlocks).compactMap { if case .taskCard(let card) = $0 { card.title } else { nil } } ?? [])")
        print("Saved reply clean: \(!["Tool Call", "Tool Result", fixture.name, fixture.sentence].contains(where: saved.contains))")
        print("Model requests: \(transport.histories.count). Reply text: \"\(reply.text)\". Steps: \(reply.toolActivities.map { "\($0.name) \($0.state)" })")
        return store
    }
}
