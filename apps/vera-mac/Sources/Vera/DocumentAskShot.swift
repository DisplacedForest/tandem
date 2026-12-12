import AppKit
import SwiftUI

@MainActor
enum DocumentAskShot {
    static let views: Set<String> = ["document-rule-settings", "document-ask-spoken", "document-ask-settings",
                                     "document-ask-settings-menus", "document-rule-saved", "document-ask-spoken-full"]
    static let said = "Ask me before you write documents."
    static let asked = "Write me a short guide to saving seeds."
    static let title = "Seed saving"

    static func render(view: String, to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let store = ChatStore()
        store.adoptAssistantName("")
        store.prepareRuleRecords()
        store.dotProfile = NativeDotProfile(state: .active, setupCompleted: true)
        store.openVeraThread()
        let threadID = store.veraThreadID ?? "document-thread"
        store.selectedID = threadID
        store.section = .chat
        if view.hasPrefix("document-ask-spoken") || view == "document-rule-saved", let records = store.nativeRuleRecordStore {
            _ = try? NativeSpokenAsk.save([.documents], conversationID: threadID, messageID: UUID().uuidString.lowercased(), quote: said, store: records)
            store.reloadRuleRecords()
        }
        if view.hasPrefix("document-ask-settings") {
            var rules = NativeRules.defaults
            rules.set(.ask, for: .documents)
            store.updateNativeRules(rules)
        }
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
        var size = CGSize(width: 1180, height: 760)
        let content: AnyView
        switch view {
        case "document-ask-spoken":
            content = AnyView(ShotView(store: store, section: .chat, cardChat: chat(store, threadID: threadID, spoken: true), width: size.width))
        case "document-ask-spoken-full":
            content = AnyView(ShotView(store: store, section: .chat, cardChat: chat(store, threadID: threadID, spoken: true, full: true), width: size.width))
        case "document-ask-settings":
            content = AnyView(ShotView(store: store, section: .chat, cardChat: chat(store, threadID: threadID, spoken: false), width: size.width))
        case "document-ask-settings-menus":
            size = CGSize(width: 640, height: 420)
            let request = chat(store, threadID: threadID, spoken: false).confirmation
            let answers = CardAnswers.chat(request)
            content = AnyView(VStack(alignment: .trailing, spacing: 14) {
                NativeToolConfirmationBar(request: request, actor: "Tandem", onDecision: { _ in }, onChoice: { _, _ in })
                HStack(alignment: .top, spacing: 12) {
                    CardMenuPreview(heading: "Opens from the caret on Decline", items: answers.declineMenu)
                    CardMenuPreview(heading: "Opens from the caret on Allow", items: answers.allowMenu)
                }
            }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
        case "document-rule-settings", "document-rule-saved":
            size = CGSize(width: 900, height: 1090)
            content = AnyView(RulesSettingsTab(showing: RulesAdvancedState()).frame(width: 860)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        default:
            FileHandle.standardError.write(Data("Unknown document ask view\n".utf8))
            exit(1)
        }
        let hosting = NSHostingView(rootView: content
            .environment(\.renderSafe, true)
            .environment(\.companionName, nil)
            .environmentObject(store)
            .environmentObject(config)
            .frame(width: size.width, height: size.height)
            .background(Theme.bg)
            .environment(\.colorScheme, scheme))
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSApplication.shared.appearance
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            FileHandle.standardError.write(Data("Document ask render failed\n".utf8))
            exit(1)
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("Document ask render failed\n".utf8))
            exit(1)
        }
        do {
            try png.write(to: AppLocations.checkedOutput(path))
            print("wrote \(path)")
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("Document ask image couldn't be saved\n".utf8))
            exit(1)
        }
    }

    static func definitions() -> [NativeToolDefinition] {
        guard let repository = try? LocalChatRepository(inMemory: true) else { return [] }
        let service = NativeTaskHandoffService(repository: repository, configuredBase: { nil })
        let origin = NativeTaskOrigin(conversationID: "document-shot", userMessageID: UUID(), assistantMessageID: UUID())
        return [NativeTaskTools.definition(service: service, origin: origin, profile: nil, searchAvailable: { false }, didSave: { _ in })]
    }

    static func chat(_ store: ChatStore, threadID: String, spoken: Bool, full: Bool = false) -> CardShotChat {
        let definitions = definitions()
        let message = full ? "Write me a one page guide to saving seeds. Only cover tomatoes, and include my drying notes." : asked
        let definition = definitions.first { $0.name == NativeTaskTools.toolName }
        var arguments: [String: Any] = ["worker_type": "document", "objective": "A short guide to saving seeds",
                                        "title": title, NativeTaskTools.placeKey: NativeTaskTools.asDocument]
        if full {
            arguments["length"] = "one page"
            arguments["deliverables"] = ["Only cover tomatoes", "Include my drying notes"]
        }
        let body = (try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let activity = NativeToolActivity(id: "document-start", toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName,
                                          title: definition?.title ?? "", round: 1, request: body, result: nil, state: .pending,
                                          confirmationRequired: true)
        var request = NativeToolConfirmationRequest(activity: activity)
        if let subject = ChatStore.cardSubject(for: activity, definitions: definitions,
                                               spoken: store.ruleResolver(for: threadID, requestText: message)) {
            request.subject = subject
            request.choices = NativeCardChoices.offered(subject, place: .chat(conversationID: threadID))
            request.covers = NativeCardChoices.covers(subject)
        }
        let start = Message(role: .assistant, text: "", toolActivities: [activity])
        let messages: [Message] = spoken
            ? [Message(role: .user, text: said), Message(role: .assistant, text: "Got it. I'll ask before writing any document."),
               Message(role: .user, text: message), start]
            : [Message(role: .user, text: message), start]
        return CardShotChat(messages: messages, confirmation: request, grants: [])
    }
}
