import AppKit
import SwiftUI

@MainActor
enum SpokenAskShot {
    static let views: Set<String> = ["spoken-ask-card", "spoken-ask-rule", "spoken-ask-stop"]
    static let folder = "/Volumes/Notes/Greenhouse"
    static let said = "Ask me before you run commands."

    static func render(view: String, to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let store = ChatStore()
        store.adoptAssistantName("")
        store.prepareRuleRecords()
        store.dotProfile = NativeDotProfile(state: .active, setupCompleted: true)
        store.openVeraThread()
        let threadID = store.veraThreadID ?? "spoken-thread"
        store.selectedID = threadID
        store.section = .chat
        if let records = store.nativeRuleRecordStore {
            _ = try? NativeSpokenAsk.save([.commands], conversationID: threadID, messageID: UUID().uuidString.lowercased(), quote: said, store: records)
            store.reloadRuleRecords()
        }
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
        var size = CGSize(width: 1180, height: 760)
        let content: AnyView
        switch view {
        case "spoken-ask-card":
            content = AnyView(ShotView(store: store, section: .chat, cardChat: commandChat(store, threadID: threadID), width: size.width))
        case "spoken-ask-stop":
            content = AnyView(ShotView(store: store, section: .chat, cardChat: stopChat(threadID: threadID), width: size.width))
        case "spoken-ask-rule":
            size = CGSize(width: 900, height: 620)
            content = AnyView(RulesSettingsTab(showing: RulesAdvancedState()).frame(width: 860)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        default:
            FileHandle.standardError.write(Data("Unknown spoken ask view\n".utf8))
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
            FileHandle.standardError.write(Data("Spoken ask render failed\n".utf8))
            exit(1)
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("Spoken ask render failed\n".utf8))
            exit(1)
        }
        do {
            try png.write(to: AppLocations.checkedOutput(path))
            print("wrote \(path)")
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("Spoken ask image couldn't be saved\n".utf8))
            exit(1)
        }
    }

    static func commandChat(_ store: ChatStore, threadID: String) -> CardShotChat {
        let grant = FolderGrant(id: "greenhouse", path: folder, name: "Greenhouse", bookmark: nil)
        let definitions = NativeCommandTools.definitions(grants: { [grant] }, decision: .ask, reason: { _ in nil }, record: { _ in })
        let definition = definitions.first { $0.name == NativeCommandTools.runName }
        let activity = NativeToolActivity(id: "spoken-command", toolID: NativeCommandTools.toolID, name: NativeCommandTools.runName,
                                          title: definition?.title ?? "", round: 1,
                                          request: "{\"command\":\"make pdf\",\"directory\":\"\(folder)\"}", result: nil, state: .pending,
                                          confirmationRequired: true)
        var request = NativeToolConfirmationRequest(activity: activity)
        if let subject = ChatStore.cardSubject(for: activity, definitions: definitions,
                                               spoken: store.ruleResolver(for: threadID, requestText: "")) {
            request.subject = subject
            request.choices = NativeCardChoices.offered(subject, place: .chat(conversationID: threadID))
            request.covers = NativeCardChoices.covers(subject)
        }
        return CardShotChat(messages: [
            Message(role: .user, text: said),
            Message(role: .assistant, text: "Got it. I'll ask before running any command."),
            Message(role: .user, text: "Now rebuild the greenhouse PDF."),
            Message(role: .assistant, text: "", toolActivities: [activity]),
        ], confirmation: request, grants: [grant])
    }

    static func stopChat(threadID: String) -> CardShotChat {
        let activity = NativeToolActivity(id: "spoken-stop", toolID: NativeCompanionProfileTools.toolID, name: NativeCompanionProfileTools.name,
                                          title: "", round: 1,
                                          request: "{\"action\":\"rule\",\"value\":\"\(NativeRuleChoice.act.rawValue)\",\"category\":\"\(NativeActionClass.commands.rawValue)\"}",
                                          result: nil, state: .pending, confirmationRequired: true)
        var request = NativeToolConfirmationRequest(activity: activity)
        request.stopsAsking = .commands
        return CardShotChat(messages: [
            Message(role: .user, text: "You can stop asking me before you run commands."),
            Message(role: .assistant, text: "", toolActivities: [activity]),
        ], confirmation: request, grants: [])
    }
}
