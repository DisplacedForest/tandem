import AppKit
import SwiftUI

@MainActor
enum CompanionSummaryShot {
    static let views: Set<String> = ["companion-summary-none", "companion-summary-held", "chat-summary-held"]

    static func messages() -> [Message] {
        [
            Message(role: .user, text: "Morning. What's on for the greenhouse today?"),
            Message(role: .assistant, text: "Two things: the tomato bed needs water before noon, and the seed trays on the top shelf are due a turn."),
            Message(role: .user, text: "Did the vent get fixed?"),
            Message(role: .assistant, text: "It stuck halfway open twice last week. I noted it and it hasn't been looked at yet."),
            Message(role: .user, text: "Remind me which trays went in on Monday."),
            Message(role: .assistant, text: "Peas and the early lettuce went in on Monday. The beans went in on Wednesday."),
        ]
    }

    static func render(view: String, to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let size = CGSize(width: 1180, height: 760)
        let store = ChatStore()
        store.adoptAssistantName(NativeDotShotFixture.name)
        store.ensureVeraThread()
        let transcript = messages()
        let companion = view != "chat-summary-held"
        let id: String
        if companion, let thread = store.veraThreadID, let index = store.conversations.firstIndex(where: { $0.id == thread }) {
            store.conversations[index].messages = transcript
            id = thread
        } else {
            id = "garden"
            store.conversations.append(Conversation(id: id, title: "Greenhouse", messages: transcript, updatedAt: Date()))
        }
        store.selectedID = id
        if view != "companion-summary-none" {
            store.chatCheckpoints[id] = NativeChatCheckpoint(conversationID: id, lastMessageID: transcript[3].id,
                                                             summary: "The tomato bed needs water before noon and the vent still sticks.", createdAt: Date())
        }
        let settings: [String: String] = ["assistant_name": NativeDotShotFixture.name]
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { settings }, writeConfiguration: { _ in })
        let hosting = NSHostingView(rootView: ShotView(store: store, section: .chat, transcript: transcript, width: size.width)
            .environment(\.renderSafe, true)
            .environment(\.companionAppearance, CompanionAppearance(shape: .fold, color: .periwinkle))
            .environment(\.companionName, NativeDotShotFixture.name)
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
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { exit(1) }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
        do { try png.write(to: AppLocations.checkedOutput(path)); print("wrote \(path)"); exit(0) }
        catch { exit(1) }
    }
}
